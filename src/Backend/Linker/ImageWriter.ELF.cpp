#include "pch.h"
#include "Backend/Linker/ImageWriter.ELF.h"
#include "Backend/Debug/SymbolTable.h"
#include "Backend/Encoder/Frame.DWARF.X64.h"
#include "Backend/Linker/Archive.h"
#include "Backend/Linker/IdenticalContentFold.h"
#include "Backend/Linker/LinkJob.h"
#include "Backend/Linker/ObjectWriter.ELF.h"
#include "Backend/Linker/Reader.ELF.h"
#include "Backend/Native/NativeNames.h"
#include "Backend/RuntimeName.h"
#include "Main/FileSystem.h"
#include "Support/Math/Hash.h"
#include "Support/Os/Os.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint64_t K_PAGE          = 4096;
    constexpr size_t   K_NO_TARGET     = SIZE_MAX;
    constexpr uint8_t  K_STT_FUNC      = 2;
    constexpr uint8_t  K_STT_TLS       = 6;
    constexpr uint8_t  K_STT_GNU_IFUNC = 10;

    struct OutputSection
    {
        std::string name;
        uint32_t    type      = ELF::SHT_PROGBITS;
        uint32_t    link      = 0;
        uint32_t    info      = 0;
        uint64_t    flags     = 0;
        uint64_t    align     = 1;
        uint64_t    entrySize = 0;
        uint64_t    size      = 0;
        uint64_t    offset    = 0;
        uint64_t    address   = 0;
        ByteArray   bytes;
        uint32_t    nameOffset = 0;
    };

    struct SymbolReference
    {
        ELF::File*         file  = nullptr;
        size_t             index = 0;
        const ELF::Symbol& symbol() const { return file->symbols[index]; }
    };

    struct GlobalSymbol
    {
        SymbolReference definition;
        size_t          target = K_NO_TARGET;
    };

    using GlobalSymbols = std::unordered_map<std::string_view, GlobalSymbol>;

    struct Target
    {
        std::string_view name;
        SymbolReference  reference;
        size_t           section          = 0;
        uint64_t         offset           = 0;
        uint64_t         size             = 0;
        uint32_t         dynamicIndex     = 0;
        uint32_t         nameOffset       = 0;
        uint32_t         staticNameOffset = 0;
        uint16_t         version          = 1;
        uint8_t          info = 0x10, visibility = 0;
        bool             absolute = false;
        bool             imported = false;
        bool             weak     = false;
        bool             copy     = false;
        bool             used     = false;
        bool             exported = false;
        size_t           got      = K_NO_TARGET;
        size_t           tlsGot   = K_NO_TARGET;
        size_t           plt      = K_NO_TARGET;
    };

    struct InputArchive
    {
        Archive                      archive;
        std::unordered_set<uint32_t> extracted;
    };

    struct DynamicRelocation
    {
        uint64_t address = 0;
        uint32_t symbol  = 0;
        uint32_t type    = 0;
        int64_t  addend  = 0;
    };

    struct NativeUnwindRecord
    {
        std::span<const std::byte> bytes;
        std::span<const std::byte> instructions;
        const ELF::Relocation*     address    = nullptr;
        size_t                     section    = 0;
        uint64_t                   codeOffset = UINT64_MAX;
        uint32_t                   codeSize   = 0;
        uint32_t                   lastPc     = 0;
    };

    struct ElfContentCandidate
    {
        ELF::File*                          file   = nullptr;
        const ELF::Symbol*                  symbol = nullptr;
        std::array<ELF::Section*, 2>        sections{};
        uint32_t                            sectionCount  = 1;
        bool                                normalizeSelf = false;
        std::vector<const ELF::Relocation*> relocations;
    };

    enum class ContentUnitKind : uint8_t
    {
        None,
        Constant,
        Function,
    };

    // An object that holds one compiler allocation under one name: a constant, or a function
    // with its unwind records.
    ContentUnitKind contentUnit(ELF::File& file, ELF::Section*& outSection, const ELF::Symbol*& outSymbol)
    {
        outSection             = nullptr;
        outSymbol              = nullptr;
        ContentUnitKind kind   = ContentUnitKind::None;
        bool            unwind = false;
        for (ELF::Section& input : file.sections)
        {
            if (!(input.flags & ELF::SHF_ALLOC) || !input.size)
                continue;
            if (input.name == ".eh_frame" && !unwind)
            {
                unwind = true;
                continue;
            }
            if (outSection)
                return ContentUnitKind::None;
            outSection = &input;
            if (input.name == ".text")
                kind = ContentUnitKind::Function;
            else if (input.name == ".rdata" || input.name == ".rbss" || input.name == ".data.rel.ro")
                kind = ContentUnitKind::Constant;
            else
                return ContentUnitKind::None;
        }
        if (!outSection || (unwind && kind != ContentUnitKind::Function))
            return ContentUnitKind::None;
        const std::string_view prefix = kind == ContentUnitKind::Function ? K_LOCAL_FUNCTION_SYMBOL_PREFIX : std::string_view{"__swc_rdata_"};
        for (const ELF::Symbol& symbol : file.symbols)
        {
            if (!symbol.section || !symbol.binding() || symbol.section >= file.sections.size() || !(file.sections[symbol.section].flags & ELF::SHF_ALLOC))
                continue;
            if (outSymbol || &file.sections[symbol.section] != outSection || symbol.value || !symbol.name.starts_with(prefix))
                return ContentUnitKind::None;
            outSymbol = &symbol;
        }
        return outSymbol ? kind : ContentUnitKind::None;
    }

    // The name whose content stands for a symbol once identical contents have folded.
    std::string_view survivingContentName(std::string_view name, const std::unordered_map<std::string_view, std::string_view>& aliases)
    {
        for (auto found = aliases.find(name); found != aliases.end(); found = aliases.find(name))
            name = found->second;
        return name;
    }

    std::pair<bool, std::string_view> contentRelocationTarget(const ElfContentCandidate& candidate, const ELF::Relocation& relocation, const std::unordered_map<std::string_view, std::string_view>& aliases)
    {
        const std::string_view name = candidate.file->symbols[relocation.symbol].name;
        if (candidate.normalizeSelf && name == candidate.symbol->name)
            return {true, {}};
        return {false, survivingContentName(name, aliases)};
    }

    template<typename TargetKey>
    uint32_t contentHash(const ElfContentCandidate& candidate, TargetKey targetKey)
    {
        uint32_t hash = 0;
        for (uint32_t index = 0; index < candidate.sectionCount; ++index)
        {
            const ELF::Section& input = *candidate.sections[index];
            hash                      = Math::hashCombine(hash, Math::hash(input.name));
            hash                      = Math::hashCombine(hash, input.flags);
            hash                      = Math::hashCombine(hash, input.type);
            hash                      = Math::hashCombine(hash, input.align);
            hash                      = Math::hashCombine(hash, input.size);
            if (input.type != ELF::SHT_NOBITS)
                hash = Math::hash(candidate.file->bytes.span().subspan(input.offset, input.size), hash);
        }
        for (const ELF::Relocation* relocation : candidate.relocations)
        {
            hash              = Math::hashCombine(hash, Math::hash(candidate.file->sections[relocation->section].name));
            hash              = Math::hashCombine(hash, relocation->offset);
            hash              = Math::hashCombine(hash, relocation->type);
            hash              = Math::hashCombine(hash, static_cast<uint64_t>(relocation->addend));
            const auto target = targetKey(candidate, *relocation);
            hash              = Math::hashCombine(hash, static_cast<uint64_t>(target.first));
            hash              = Math::hashCombine(hash, Math::hash(target.second));
        }
        return hash;
    }

    template<typename TargetKey>
    bool sameContent(const ElfContentCandidate& left, const ElfContentCandidate& right, TargetKey targetKey)
    {
        if (left.sectionCount != right.sectionCount || left.relocations.size() != right.relocations.size())
            return false;
        for (uint32_t index = 0; index < left.sectionCount; ++index)
        {
            const ELF::Section& lhs = *left.sections[index];
            const ELF::Section& rhs = *right.sections[index];
            if (lhs.name != rhs.name || lhs.flags != rhs.flags || lhs.type != rhs.type || lhs.align != rhs.align || lhs.size != rhs.size)
                return false;
            if (lhs.type != ELF::SHT_NOBITS && !std::ranges::equal(left.file->bytes.span().subspan(lhs.offset, lhs.size), right.file->bytes.span().subspan(rhs.offset, rhs.size)))
                return false;
        }
        for (size_t entry = 0; entry < left.relocations.size(); ++entry)
        {
            const ELF::Relocation& a = *left.relocations[entry];
            const ELF::Relocation& b = *right.relocations[entry];
            if (left.file->sections[a.section].name != right.file->sections[b.section].name || a.offset != b.offset || a.type != b.type || a.addend != b.addend ||
                targetKey(left, a) != targetKey(right, b))
                return false;
        }
        return true;
    }

    class ElfImageLink
    {
    public:
        ElfImageLink(Utf8& error, const LinkJob& job) :
            error_(&error),
            job_(&job),
            shared_(job.output == LinkJob::Output::SharedLibrary)
        {
        }
        bool run(ByteArray& bytes);

    private:
        bool fail(std::string_view reason)
        {
            *error_ = reason;
            return false;
        }
        bool     readObject(std::span<const std::byte> bytes, const Utf8& name);
        bool     loadLibrary(const fs::path& name, const fs::path& relative = {}, bool direct = true);
        bool     loadScript(const fs::path& path, std::span<const std::byte> bytes, bool direct);
        fs::path findLibrary(const fs::path& name, const fs::path& relative) const;
        bool     extractArchives();
        bool     emitNativeUnwind();
        void     foldReadOnlyData();
        void     foldFunctions();
        void     foldIdenticalContent();
        bool     unifyTypeDescriptors();
        void     discardUnreachableContent();
        bool     mergeObjects();
        bool     mergeSection(ELF::File& file, ELF::Section& input);
        bool     mergeUnwindSection(ELF::File& file, ELF::Section& input);
        bool     resolveTargets();
        bool     prepareDynamic();
        bool     layout();
        void     layoutTls(uint64_t& cursor);
        bool     relocate();
        bool     emit(ByteArray& bytes);
        bool     buildUnwindHeader();
        bool     finishDynamic();
        size_t   section(std::string_view name, uint32_t type, uint64_t flags, uint64_t align = 1);
        size_t   addTarget(std::string_view name, const SymbolReference& reference, bool imported);
        uint64_t address(const Target& target) const;
        uint64_t symbolValue(const Target& target) const;
        uint16_t programCount() const;
        uint32_t dynamicString(std::string_view name);
        void     dynamicEntry(uint64_t tag, uint64_t value);
        void     appendDynamicRelocation(uint64_t address, uint32_t type, const Target& target, int64_t addend = 0);
        bool     addBootstrap();

        Utf8*                                                   error_;
        const LinkJob*                                          job_;
        bool                                                    shared_;
        uint64_t                                                base_ = 0, page_ = K_PAGE, fileEnd_ = 0;
        std::vector<fs::path>                                   search_;
        std::set<fs::path>                                      loaded_;
        std::vector<std::unique_ptr<ELF::File>>                 objects_, libraries_;
        std::vector<std::unique_ptr<InputArchive>>              archives_;
        std::unordered_map<std::string_view, SymbolReference>   imports_;
        std::unordered_map<ELF::Section*, ELF::Section*>        foldedSections_;
        std::unordered_set<ELF::Section*>                       discardedSections_;
        std::unordered_set<const ELF::File*>                    archiveObjects_;
        std::unordered_map<std::string_view, std::string_view>  contentAliases_;
        std::vector<std::pair<size_t, uint64_t>>                frameOffsets_;
        std::unordered_map<size_t, uint64_t>                    sharedCieOffsets_;
        std::unordered_map<const ELF::Relocation*, uint64_t>    unwindRelocationOffsets_;
        std::vector<NativeUnwindRecord>                         nativeUnwind_;
        std::vector<std::pair<uint64_t, uint64_t>>              textPadding_;
        GlobalSymbols                                           globals_;
        std::vector<Target>                                     targets_;
        std::vector<OutputSection>                              sections_{1};
        std::vector<std::string>                                needed_;
        std::vector<uint32_t>                                   neededOffsets_;
        std::map<std::pair<std::string, std::string>, uint16_t> versions_;
        std::vector<DynamicRelocation>                          dynamicRelocations_;
        ByteArray                                               bootstrap_;
        size_t                                                  dynstr_ = 0, dynsym_ = 0, hash_ = 0, versym_ = 0, verneed_ = 0, rela_ = 0, got_ = 0, plt_ = 0, dynamic_ = 0, unwind_ = 0, interp_ = 0;
        size_t                                                  symtab_ = 0, strtab_ = 0, shstrtab_ = 0;
        size_t                                                  dynamicCount_ = 0, relocationCount_ = 0;
        uint32_t                                                sonameOffset_ = 0, runpathOffset_ = 0;
        size_t                                                  tdata_ = 0, tbss_ = 0, tlsModuleGot_ = K_NO_TARGET;
        uint64_t                                                tlsAlign_ = 1;
        struct Segment
        {
            uint64_t begin = 0, end = 0, memoryEnd = 0;
        } segments_[4], tls_;
    };

    uint64_t alignTo(const uint64_t value, const uint64_t alignment)
    {
        return (value + alignment - 1) & ~(alignment - 1);
    }

    // The image section an input joins. Compilers that give every function and object its own
    // section name it after the symbol ('.text._ZN...'): the suffix served the selection of
    // the input and would only add a section header and a name to the image. A section grouped
    // by its execution frequency ('.text.unlikely') stays apart from the rest of the code.
    std::string_view imageSectionName(const std::string_view name)
    {
        for (const std::string_view group : {".text.hot", ".text.unlikely", ".text.startup", ".text.exit", ".text", ".rodata", ".data.rel.ro", ".data", ".bss", ".gcc_except_table"})
        {
            if (name.starts_with(group) && (name.size() == group.size() || name[group.size()] == '.'))
                return group;
        }
        return name;
    }

    size_t ElfImageLink::section(const std::string_view name, const uint32_t type, const uint64_t flags, const uint64_t align)
    {
        for (size_t index = 1; index < sections_.size(); ++index)
        {
            OutputSection& existing = sections_[index];
            if (existing.name == name && existing.type == type && existing.flags == flags)
            {
                existing.align = std::max(existing.align, align);
                return index;
            }
        }
        OutputSection out;
        out.name  = name;
        out.type  = type;
        out.flags = flags;
        out.align = align;
        sections_.push_back(std::move(out));
        return sections_.size() - 1;
    }

    bool ElfImageLink::readObject(const std::span<const std::byte> bytes, const Utf8& name)
    {
        auto file  = std::make_unique<ELF::File>();
        file->name = name;
        if (!file->read(*error_, bytes))
            return false;
        if (file->shared)
            return fail(std::format("{}: an archive member needs a relocatable ELF object", name));
        for (size_t index = 1; index < file->symbols.size(); ++index)
        {
            const ELF::Symbol& symbol = file->symbols[index];
            if (symbol.section && symbol.type() == K_STT_GNU_IFUNC)
                return fail(std::format("{}: relocatable ELF inputs do not yet support IFUNC resolver '{}'", name, symbol.name));
            if (!symbol.binding() || !symbol.section || symbol.name.empty())
                continue;
            const SymbolReference reference{file.get(), index};
            const auto [found, inserted] = globals_.try_emplace(symbol.name, GlobalSymbol{reference});
            if (!inserted)
            {
                SymbolReference&   definition       = found->second.definition;
                const ELF::Symbol& previous         = definition.symbol();
                const uint8_t      previousStrength = previous.binding() == 2 ? 0 : previous.section == ELF::SHN_COMMON ? 1
                                                                                                                        : 2;
                const uint8_t      strength         = symbol.binding() == 2 ? 0 : symbol.section == ELF::SHN_COMMON ? 1
                                                                                                                    : 2;
                if (strength > previousStrength)
                    definition = reference;
                else if (strength == previousStrength && strength == 1)
                {
                    ELF::Symbol& common = definition.file->symbols[definition.index];
                    common.size         = std::max(common.size, symbol.size);
                    common.value        = std::max(common.value, symbol.value);
                }
                else if (strength == previousStrength && strength == 2 && (symbol.binding() != 10 || previous.binding() != 10))
                    return fail(std::format("symbol '{}' is defined by both '{}' and '{}'", symbol.name, definition.file->name, name));
            }
        }
        objects_.push_back(std::move(file));
        return true;
    }

    fs::path ElfImageLink::findLibrary(const fs::path& name, const fs::path& relative) const
    {
        std::error_code error;
        if (name.is_absolute())
            return fs::is_regular_file(name, error) ? name : fs::path{};
        std::vector<std::string> candidates;
        const std::string        text = name.string();
        if (name.has_extension() || name.has_parent_path())
            candidates.push_back(text);
        else
        {
            // The runtime sonames also work on installations without development packages.
            if (text == "c" || text == "m")
                candidates.push_back("lib" + text + ".so.6");
            else if (text == "dl" || text == "pthread" || text == "rt")
                candidates.push_back("lib" + text + ".so." + (text == "dl" ? "2" : text == "rt" ? "1"
                                                                                                : "0"));
            else if (text == "gcc_s")
                candidates.push_back("libgcc_s.so.1");
            candidates.push_back("lib" + text + ".so");
            candidates.push_back("lib" + text + ".a");
        }
        if (!relative.empty())
            for (const std::string& candidate : candidates)
                if (fs::is_regular_file(relative / candidate, error))
                    return relative / candidate;
        for (const fs::path& directory : search_)
            for (const std::string& candidate : candidates)
                if (fs::is_regular_file(directory / candidate, error))
                    return directory / candidate;
        return {};
    }

    bool ElfImageLink::loadScript(const fs::path& path, const std::span<const std::byte> bytes, const bool direct)
    {
        std::string_view         text(reinterpret_cast<const char*>(bytes.data()), bytes.size());
        std::vector<std::string> tokens;
        for (size_t cursor = 0; cursor < text.size();)
        {
            if (std::isspace(static_cast<unsigned char>(text[cursor])) || text[cursor] == ',')
            {
                ++cursor;
                continue;
            }
            if (text.substr(cursor, 2) == "/*")
            {
                const size_t end = text.find("*/", cursor + 2);
                if (end == std::string_view::npos)
                    return fail(std::format("{}: linker script comment has no terminator", Utf8(path)));
                cursor = end + 2;
                continue;
            }
            if (text[cursor] == '(' || text[cursor] == ')')
            {
                tokens.emplace_back(1, text[cursor++]);
                continue;
            }
            const char   quote = text[cursor] == '\'' || text[cursor] == '"' ? text[cursor++] : 0;
            const size_t start = cursor;
            while (cursor < text.size() && (quote ? text[cursor] != quote : !std::isspace(static_cast<unsigned char>(text[cursor])) && text[cursor] != '(' && text[cursor] != ')' && text[cursor] != ','))
                ++cursor;
            tokens.emplace_back(text.substr(start, cursor - start));
            if (quote && cursor < text.size())
                ++cursor;
        }
        size_t depth  = 0;
        bool   inputs = false, sawInput = false;
        for (const std::string& token : tokens)
        {
            if (!depth && (token == "GROUP" || token == "INPUT"))
            {
                inputs   = true;
                sawInput = true;
            }
            else if (token == "(")
                ++depth;
            else if (token == ")")
            {
                if (!depth)
                    return fail(std::format("{}: linker script has an unmatched closing parenthesis", Utf8(path)));
                if (!--depth)
                    inputs = false;
            }
            else if (inputs && depth && token != "AS_NEEDED")
            {
                const std::string_view name = token.starts_with("-l:") ? std::string_view(token).substr(3) : token.starts_with("-l") ? std::string_view(token).substr(2)
                                                                                                                                     : std::string_view(token);
                if (!loadLibrary(fs::path(name), path.parent_path(), direct))
                    return false;
            }
        }
        return sawInput && !depth ? true : fail(std::format("{}: link input needs ELF, an indexed archive, or an INPUT/GROUP linker script", Utf8(path)));
    }

    bool ElfImageLink::loadLibrary(const fs::path& name, const fs::path& relative, const bool direct)
    {
        const fs::path found = findLibrary(name, relative);
        if (found.empty())
            return fail(std::format("cannot find Linux link library '{}'", Utf8(name)));
        std::error_code ec;
        const fs::path  path = fs::weakly_canonical(found, ec);
        if (ec)
            return fail(std::format("cannot resolve Linux link library '{}': {}", Utf8(found), ec.message()));
        if (!loaded_.insert(path).second)
            return true;
        // Published archives can be large while only a few members are reachable.
        // Reuse the shared mapped reader instead of copying every member into memory.
        if (path.extension() == ".a")
        {
            auto       archive = std::make_unique<InputArchive>();
            Diagnostic diagnostic;
            if (!archive->archive.loadFile(diagnostic, path))
                return fail(std::format("cannot read indexed archive '{}'", Utf8(path)));
            archive->archive.setSourcePath(path);
            archives_.push_back(std::move(archive));
            return true;
        }
        ByteArray               bytes;
        FileSystem::IoErrorInfo io;
        if (FileSystem::readBinaryFile(path, bytes, io) != Result::Continue)
            return fail(std::format("cannot read '{}': {}", Utf8(path), FileSystem::describeIoFailure(io)));
        if (bytes.size() >= 8 && std::memcmp(bytes.data(), "!<arch>\n", 8) == 0)
        {
            auto       archive = std::make_unique<InputArchive>();
            Diagnostic diagnostic;
            if (!archive->archive.load(diagnostic, std::move(bytes)))
                return fail(std::format("{}: cannot decode the archive symbol directory", Utf8(path)));
            archive->archive.setSourcePath(path);
            archives_.push_back(std::move(archive));
            return true;
        }
        if (bytes.size() < 4 || bytes.readLe32(0) != 0x464c457f)
            return loadScript(path, bytes.span(), direct);
        auto file   = std::make_unique<ELF::File>();
        file->name  = Utf8(path);
        file->owned = std::move(bytes);
        if (!file->read(*error_, file->owned.span()))
            return false;
        if (!file->shared)
            return fail(std::format("{}: a library input needs a shared object or indexed archive", Utf8(path)));
        if (file->soname.empty())
            file->soname = found.filename().string();
        const bool defaultRuntime = name == "c" || name == "m" || name == "dl";
        if (direct && !defaultRuntime && std::ranges::find(needed_, file->soname) == needed_.end())
            needed_.push_back(file->soname);
        for (size_t index = 1; index < file->symbols.size(); ++index)
        {
            const ELF::Symbol& symbol = file->symbols[index];
            if (symbol.section && symbol.binding() && !symbol.hiddenVersion && symbol.visibility != 1 && symbol.visibility != 2)
                imports_.try_emplace(symbol.name, SymbolReference{file.get(), index});
        }
        const std::vector<std::string> dependencies = file->needed;
        libraries_.push_back(std::move(file));
        for (const std::string& dependency : dependencies)
            if (!loadLibrary(fs::path(dependency), found.parent_path(), false))
                return false;
        return true;
    }

    bool ElfImageLink::addBootstrap()
    {
        LinkImage   image;
        LinkSection text;
        text.name  = ".text";
        text.align = 16;
        text.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Read | LinkSectionFlagsE::Execute;
        // System V process entry: preserve the loader finalizer, recover argc/argv and
        // align the stack before entering glibc. SWC's ordinary 'main' owns its runtime.
        constexpr unsigned char code[] = {0x31, 0xed, 0x49, 0x89, 0xd1, 0x5e, 0x48, 0x89, 0xe2, 0x48, 0x83, 0xe4, 0xf0, 0x50, 0x54, 0x45, 0x31, 0xc0, 0x31, 0xc9, 0x48, 0x8d, 0x3d, 0, 0, 0, 0, 0xff, 0x15, 0, 0, 0, 0, 0xf4};
        text.bytes.append(std::as_bytes(std::span(code)));
        text.relocs.push_back({.offset = 23, .kind = LinkRelocKind::Rel32, .symbolName = "main"});
        text.relocs.push_back({.offset = 29, .kind = LinkRelocKind::GotRel32, .symbolName = "__libc_start_main"});
        image.sections.push_back(std::move(text));
        image.symbols.push_back({.name = "_start"});

        // The C++ ABI passes this executable's identity to __cxa_atexit.
        LinkSection dso;
        dso.name    = ".bss";
        dso.align   = 8;
        dso.flags   = LinkSectionFlagsE::Read | LinkSectionFlagsE::Write | LinkSectionFlagsE::Uninit;
        dso.bssSize = 8;
        image.symbols.push_back({.name = "__dso_handle", .sectionIndex = static_cast<uint32_t>(image.sections.size())});
        image.sections.push_back(std::move(dso));

        Diagnostic diagnostic;
        if (!buildElfObject(bootstrap_, diagnostic, image))
            return fail("cannot build the ELF process entry object");
        if (!readObject(bootstrap_.span(), "<SWC process entry>"))
            return false;
        const SymbolReference handle                  = globals_.at("__dso_handle").definition;
        handle.file->symbols[handle.index].visibility = 2;
        return true;
    }

    bool ElfImageLink::extractArchives()
    {
        if (archives_.empty())
            return true;
        std::set<std::string_view> pending;
        size_t                     scanned = 0;
        // Scan each loaded member once. COMMON declarations also search archives for
        // stronger definitions, including a later entry behind a weak indexed definition.
        while (scanned < objects_.size() || !pending.empty())
        {
            while (scanned < objects_.size())
            {
                const ELF::File& file = *objects_[scanned++];
                for (const ELF::Symbol& symbol : file.symbols)
                    if (symbol.section == ELF::SHN_COMMON && symbol.binding() != 2)
                        pending.insert(symbol.name);
                for (const ELF::Relocation& relocation : file.relocations)
                {
                    const ELF::Symbol& symbol = file.symbols[relocation.symbol];
                    if (!relocation.type || !symbol.binding() || symbol.binding() == 2)
                        continue;
                    const auto definition = globals_.find(symbol.name);
                    if (definition == globals_.end() || definition->second.definition.symbol().section == ELF::SHN_COMMON)
                        pending.insert(symbol.name);
                }
            }
            if (pending.empty())
                break;
            const std::string_view name = *pending.begin();
            pending.erase(pending.begin());
            const auto definition = globals_.find(name);
            const bool common     = definition != globals_.end() && definition->second.definition.symbol().section == ELF::SHN_COMMON;
            if (definition != globals_.end() && !common)
                continue;
            bool loaded = false;
            for (const auto& archive : archives_)
            {
                const std::array<uint32_t, 1> first = {archive->archive.memberOffsetForSymbol(name)};
                std::vector<uint32_t>         alternatives;
                std::span<const uint32_t>     candidates(first);
                if (common)
                {
                    alternatives = archive->archive.memberOffsetsForSymbol(name);
                    candidates   = alternatives;
                }
                for (const uint32_t offset : candidates)
                {
                    if (!offset || archive->extracted.contains(offset))
                        continue;
                    Diagnostic diagnostic;
                    const auto bytes = archive->archive.memberData(diagnostic, offset);
                    if (bytes.empty())
                        return fail(std::format("cannot load archive member defining '{}' from '{}'", name, Utf8(archive->archive.sourcePath())));
                    const Utf8 memberName = std::format("{}({})", Utf8(archive->archive.sourcePath()), offset);
                    if (common)
                    {
                        ELF::File probe;
                        probe.name = memberName;
                        if (!probe.read(*error_, bytes))
                            return false;
                        const bool stronger = std::ranges::any_of(probe.symbols, [&](const ELF::Symbol& symbol) { return symbol.name == name && symbol.section && symbol.section != ELF::SHN_COMMON && symbol.binding() && symbol.binding() != 2; });
                        if (!stronger)
                            continue;
                    }
                    archive->extracted.insert(offset);
                    if (!readObject(bytes, memberName))
                        return false;
                    archiveObjects_.insert(objects_.back().get());
                    loaded = true;
                    break;
                }
                if (loaded)
                    break;
            }
        }
        return true;
    }

    bool ElfImageLink::mergeSection(ELF::File& file, ELF::Section& input)
    {
        const bool array = input.type >= ELF::SHT_INIT_ARRAY && input.type <= ELF::SHT_PREINIT_ARRAY;
        if (!array && input.type != ELF::SHT_PROGBITS && input.type != ELF::SHT_NOBITS && input.type != 7)
            return true;
        if (input.name == ".note.GNU-stack" || input.name == ".comment")
            return true;
        if ((input.flags & (ELF::SHF_WRITE | ELF::SHF_EXEC)) == (ELF::SHF_WRITE | ELF::SHF_EXEC))
            return fail(std::format("{}: ELF input section '{}' requests both write and execute access", file.name, input.name));
        const bool tls = (input.flags & ELF::SHF_TLS) != 0;
        if (tls && ((input.type != ELF::SHT_PROGBITS && input.type != ELF::SHT_NOBITS) ||
                    (input.flags & (ELF::SHF_ALLOC | ELF::SHF_EXEC)) != ELF::SHF_ALLOC))
            return fail(std::format("{}: invalid ELF TLS section '{}'", file.name, input.name));
        if (input.size > UINT32_MAX || input.align > UINT32_MAX)
            return fail(std::format("{}: ELF section exceeds the image size limit", file.name));
        const char*            arrayName = input.type == ELF::SHT_INIT_ARRAY ? ".init_array" : input.type == ELF::SHT_FINI_ARRAY ? ".fini_array"
                                                                                                                                 : ".preinit_array";
        const uint64_t         flags     = tls     ? ELF::SHF_ALLOC | ELF::SHF_WRITE | ELF::SHF_TLS
                                           : array ? ELF::SHF_ALLOC | ELF::SHF_WRITE
                                                   : input.flags & (ELF::SHF_ALLOC | ELF::SHF_WRITE | ELF::SHF_EXEC);
        const uint64_t         alignment = array ? std::max<uint64_t>(8, input.align) : input.align;
        const std::string_view name      = array ? arrayName : tls ? (input.type == ELF::SHT_NOBITS ? ".tbss" : ".tdata")
                                                                   : imageSectionName(input.name);
        input.output                     = section(name, input.type, flags, alignment);
        if (tls)
        {
            size_t& tlsSection = input.type == ELF::SHT_NOBITS ? tbss_ : tdata_;
            tlsSection         = input.output;
            tlsAlign_          = std::max(tlsAlign_, alignment);
        }
        OutputSection& output = sections_[input.output];
        if (input.name == ".eh_frame")
            return mergeUnwindSection(file, input);
        if (array)
        {
            if (input.entrySize != 8 || input.size % 8 || !(input.flags & ELF::SHF_ALLOC))
                return fail(std::format("{}: ELF constructor arrays need allocated eight-byte entries", file.name));
            if (shared_ && input.type == ELF::SHT_PREINIT_ARRAY)
                return fail(std::format("{}: shared ELF inputs do not accept preinitialization arrays", file.name));
            output.entrySize = 8;
        }
        input.contribution = alignTo(output.size, alignment);
        if (name == ".text" && output.size < input.contribution)
            textPadding_.emplace_back(output.size, input.contribution);
        output.size = input.contribution + input.size;
        if (output.size > UINT32_MAX)
            return fail("ELF output section exceeds the image size limit");
        if (input.type != ELF::SHT_NOBITS)
        {
            output.bytes.resize(input.contribution);
            output.bytes.append(file.bytes.span().subspan(input.offset, input.size));
        }
        return true;
    }

    bool ElfImageLink::mergeUnwindSection(ELF::File& file, ELF::Section& input)
    {
        if (input.type != ELF::SHT_PROGBITS)
            return fail(std::format("{}: unwind records need file bytes", file.name));
        struct Record
        {
            uint64_t offset = 0;
            uint32_t size   = 0;
            bool     cie    = false;
        };
        std::vector<Record>                                  records;
        bool                                                 native = input.align == 8 && input.flags == ELF::SHF_ALLOC;
        std::unordered_map<uint64_t, const ELF::Relocation*> addresses;
        for (uint64_t offset = 0; offset + 4 <= input.size;)
        {
            const uint32_t length = file.bytes.readLe32(input.offset + offset);
            if (!length)
                break;
            if (length < 4 || length > input.size - offset - 4)
                return fail(std::format("{}: unwind record extends beyond its section", file.name));
            const bool cie = file.bytes.readLe32(input.offset + offset + 4) == 0;
            if (cie)
                native &= X64DwarfFrame::isObjectCie(file.bytes.span().subspan(input.offset + offset, length + 4));
            else
            {
                if (length < 12)
                    return fail("ELF unwind FDE has no complete code address");
                native &= !records.empty() && records.back().cie && records.back().offset + 24 == offset &&
                          file.bytes.readLe32(input.offset + offset + 4) == 28 && (length + 4) >= 24 && (length + 4) % 8 == 0;
                addresses.emplace(offset + 8, nullptr);
            }
            records.push_back({offset, length + 4, cie});
            offset += 4 + length;
        }
        for (const ELF::Symbol& symbol : file.symbols)
            if (symbol.section && symbol.section < file.sections.size() && &file.sections[symbol.section] == &input)
                native = false;
        for (const ELF::Relocation& relocation : file.relocations)
        {
            if (&file.sections[relocation.section] != &input)
                continue;
            const auto address = addresses.find(relocation.offset);
            if (relocation.type != ELF::R_PC32 || address == addresses.end() || address->second)
                native = false;
            else
                address->second = &relocation;
        }
        native &= !addresses.empty() && std::ranges::all_of(addresses, [](const auto& address) { return address.second != nullptr; });
        OutputSection& output = sections_[input.output];
        if (!native)
        {
            input.contribution = alignTo(output.size, input.align);
            output.size        = input.contribution + input.size;
            if (output.size > UINT32_MAX)
                return fail("ELF output section exceeds the image size limit");
            output.bytes.resize(input.contribution);
            output.bytes.append(file.bytes.span().subspan(input.offset, input.size));
            for (const Record& record : records)
                if (!record.cie)
                    frameOffsets_.emplace_back(input.output, input.contribution + record.offset);
            return true;
        }
        auto cie = sharedCieOffsets_.find(input.output);
        if (cie == sharedCieOffsets_.end())
        {
            output.bytes.align(8);
            cie = sharedCieOffsets_.emplace(input.output, output.bytes.size()).first;
            output.bytes.append(file.bytes.span().subspan(input.offset + records.front().offset, 24));
        }
        input.contribution = 0;
        for (const Record& record : records)
        {
            if (record.cie)
                continue;
            const auto             bytes   = file.bytes.span().subspan(input.offset + record.offset, record.size);
            const ELF::Relocation* address = addresses.at(record.offset + 8);
            NativeUnwindRecord     frame{.bytes = bytes, .instructions = bytes.subspan(17), .address = address, .section = input.output};
            frame.codeSize                = file.bytes.readLe32(input.offset + record.offset + 12);
            const ELF::Symbol& symbol     = file.symbols[address->symbol];
            bool               ownsSymbol = !symbol.binding();
            if (!ownsSymbol)
            {
                const auto selected = globals_.find(symbol.name);
                ownsSymbol          = selected != globals_.end() && selected->second.definition.file == &file && selected->second.definition.index == address->symbol;
            }
            if (ownsSymbol && !address->addend && symbol.section && symbol.section < file.sections.size() && frame.codeSize && bytes[16] == std::byte{0})
            {
                const ELF::Section& code = file.sections[symbol.section];
                if (code.output && code.name == ".text" && symbol.value <= code.size && frame.codeSize <= code.size - symbol.value &&
                    X64DwarfFrame::trimObjectInstructions(frame.instructions, frame.lastPc, frame.codeSize))
                    frame.codeOffset = code.contribution + symbol.value;
            }
            nativeUnwind_.push_back(frame);
        }
        output.size = output.bytes.size();
        return true;
    }

    bool ElfImageLink::emitNativeUnwind()
    {
        std::stable_sort(nativeUnwind_.begin(), nativeUnwind_.end(), [](const NativeUnwindRecord& left, const NativeUnwindRecord& right) {
            return std::tie(left.section, left.codeOffset) < std::tie(right.section, right.codeOffset);
        });
        // Bound the extra CFI a system unwinder may need to walk at a lookup site.
        constexpr size_t   maxFunctionsPerFde = 16;
        constexpr uint32_t maxCodeSpan        = 64 * 1024;
        for (size_t first = 0; first < nativeUnwind_.size();)
        {
            const NativeUnwindRecord& head = nativeUnwind_[first];
            size_t                    end  = first + 1;
            if (head.codeOffset != UINT64_MAX)
            {
                for (; end < nativeUnwind_.size() && end - first < maxFunctionsPerFde; ++end)
                {
                    const NativeUnwindRecord& previous    = nativeUnwind_[end - 1];
                    const NativeUnwindRecord& next        = nativeUnwind_[end];
                    const uint64_t            previousEnd = previous.codeOffset + previous.codeSize;
                    if (next.section != head.section || next.codeOffset == UINT64_MAX || next.codeOffset + next.codeSize - head.codeOffset > maxCodeSpan ||
                        (next.codeOffset != previousEnd && !std::ranges::binary_search(textPadding_, std::pair{previousEnd, next.codeOffset})))
                        break;
                }
            }

            OutputSection& output = sections_[head.section];
            output.bytes.align(8);
            const uint64_t offset = output.bytes.size();
            if (end == first + 1)
                output.bytes.append(head.bytes);
            else
            {
                output.bytes.append(head.bytes.first(17));
                uint64_t rulePc      = head.codeOffset;
                bool     restoreRule = false;
                for (size_t i = first; i < end; ++i)
                {
                    const NativeUnwindRecord& frame = nativeUnwind_[i];
                    if (i != first)
                        unwindRelocationOffsets_.emplace(frame.address, UINT64_MAX);

                    // The CIE's entry rules already cover leaf ranges with no instructions.
                    if (!restoreRule && frame.instructions.empty())
                        continue;

                    X64DwarfFrame::appendAdvance(output.bytes, static_cast<uint32_t>(frame.codeOffset - rulePc));
                    if (restoreRule)
                        output.bytes.pushBack(std::byte{0x0b}); // DW_CFA_restore_state
                    restoreRule = i + 1 < end && !frame.instructions.empty();
                    if (restoreRule)
                        output.bytes.pushBack(std::byte{0x0a}); // DW_CFA_remember_state
                    output.bytes.append(frame.instructions);
                    rulePc = frame.codeOffset + frame.lastPc;
                }
                const NativeUnwindRecord& tail = nativeUnwind_[end - 1];
                output.bytes.align(8);
                output.bytes.writeLe32(offset, static_cast<uint32_t>(output.bytes.size() - offset - 4));
                output.bytes.writeLe32(offset + 12, static_cast<uint32_t>(tail.codeOffset + tail.codeSize - head.codeOffset));
            }
            if (output.bytes.size() > UINT32_MAX)
                return fail("ELF unwind section exceeds the image size limit");
            const uint64_t cie = sharedCieOffsets_.at(head.section);
            output.bytes.writeLe32(offset + 4, static_cast<uint32_t>(offset + 4 - cie));
            unwindRelocationOffsets_.emplace(head.address, offset + 8);
            frameOffsets_.emplace_back(head.section, offset);
            output.size = output.bytes.size();
            first       = end;
        }
        return true;
    }

    void ElfImageLink::foldReadOnlyData()
    {
        // Shared objects retain independently interposable definitions. Executables
        // may pool compiler-owned immutable allocations after archive extraction.
        if (shared_)
            return;
        std::vector<ElfContentCandidate> candidates;
        for (const auto& file : objects_)
        {
            ElfContentCandidate candidate;
            candidate.file          = file.get();
            candidate.normalizeSelf = true;
            bool eligible           = true;
            for (ELF::Section& input : file->sections)
            {
                if (!(input.flags & ELF::SHF_ALLOC) || !input.size)
                    continue;
                if (foldedSections_.contains(&input))
                {
                    eligible = false;
                    break;
                }
                const bool readOnly = input.name == ".rdata" || input.name == ".rbss" || input.name == ".data.rel.ro";
                if (candidate.sections[0] || !readOnly || (input.flags & (ELF::SHF_EXEC | ELF::SHF_TLS)) ||
                    ((input.flags & ELF::SHF_WRITE) && input.name != ".data.rel.ro") ||
                    (input.type != ELF::SHT_PROGBITS && input.type != ELF::SHT_NOBITS))
                {
                    eligible = false;
                    break;
                }
                candidate.sections[0] = &input;
            }
            if (!eligible || !candidate.sections[0])
                continue;
            for (const ELF::Symbol& symbol : file->symbols)
            {
                if (!symbol.section || symbol.section >= file->sections.size() || !(file->sections[symbol.section].flags & ELF::SHF_ALLOC))
                    continue;
                if (candidate.symbol || &file->sections[symbol.section] != candidate.sections[0] || symbol.value ||
                    symbol.binding() != 1 || !symbol.name.starts_with("__swc_rdata_"))
                {
                    eligible = false;
                    break;
                }
                candidate.symbol = &symbol;
            }
            if (!eligible || !candidate.symbol)
                continue;
            for (const ELF::Relocation& relocation : file->relocations)
            {
                if (&file->sections[relocation.section] != candidate.sections[0])
                    continue;
                const ELF::Symbol& target = file->symbols[relocation.symbol];
                if (!target.binding() || target.name.empty() || candidate.sections[0]->type == ELF::SHT_NOBITS)
                {
                    eligible = false;
                    break;
                }
                candidate.relocations.push_back(&relocation);
            }
            if (eligible)
                candidates.push_back(std::move(candidate));
        }
        std::unordered_map<std::string_view, size_t> byName;
        std::vector<size_t>                          canonical(candidates.size());
        for (size_t index = 0; index < candidates.size(); ++index)
        {
            byName.emplace(candidates[index].symbol->name, index);
            canonical[index] = index;
        }
        std::vector<std::vector<size_t>> readers(candidates.size());
        for (size_t index = 0; index < candidates.size(); ++index)
            for (const ELF::Relocation* relocation : candidates[index].relocations)
            {
                const auto target = byName.find(candidates[index].file->symbols[relocation->symbol].name);
                if (target != byName.end())
                    readers[target->second].push_back(index);
            }
        const auto targetKey = [&](const ElfContentCandidate& candidate, const ELF::Relocation& relocation) {
            return contentRelocationTarget(candidate, relocation, contentAliases_);
        };
        const auto hash = [&](const size_t index, const auto& key) {
            return contentHash(candidates[index], key);
        };
        const auto equal = [&](const size_t index, const size_t other, const auto& key) {
            return sameContent(candidates[index], candidates[other], key);
        };
        const auto fold = [&](const size_t index, const size_t survivor) {
            canonical[index] = survivor;
            contentAliases_.emplace(candidates[index].symbol->name, candidates[survivor].symbol->name);
        };
        foldIdenticalContentGraph(readers, [&](const size_t index) { return hash(index, targetKey); }, [&](const size_t index, const size_t other) { return equal(index, other, targetKey); }, fold);

        const auto metadataName = [&](const size_t index) -> std::string_view {
            const std::string_view name = candidates[index].symbol->name;
            return canonical[index] == index && name.starts_with(K_TYPE_METADATA_SYMBOL_PREFIX) ? name : std::string_view{};
        };
        const auto metadataKey = [&](const auto& classify, const ElfContentCandidate& owner, const ELF::Relocation& relocation) {
            return classify(targetKey(owner, relocation), typeIdentityLayout(owner.symbol->name, relocation.offset));
        };
        const auto metadataHash = [&](const size_t index, const auto& classify) {
            return hash(index, [&](const ElfContentCandidate& owner, const ELF::Relocation& relocation) { return metadataKey(classify, owner, relocation); });
        };
        const auto metadataEqual = [&](const size_t index, const size_t other, const auto& classify) {
            return equal(index, other, [&](const ElfContentCandidate& owner, const ELF::Relocation& relocation) { return metadataKey(classify, owner, relocation); });
        };
        foldCyclicContentGraph(candidates.size(), metadataName, metadataHash, metadataEqual, fold);
        for (size_t index = 0; index < candidates.size(); ++index)
        {
            if (canonical[index] == index)
                continue;
            size_t survivor = canonical[index];
            while (canonical[survivor] != survivor)
                survivor = canonical[survivor];
            foldedSections_.emplace(candidates[index].sections[0], candidates[survivor].sections[0]);
        }
        // Apply relocations once per surviving allocation. Symbol definitions in a
        // folded input keep their names and resolve to the survivor's contribution.
        for (const auto& file : objects_)
            std::erase_if(file->relocations, [&](const ELF::Relocation& relocation) { return foldedSections_.contains(&file->sections[relocation.section]); });
    }

    void ElfImageLink::foldFunctions()
    {
        if (shared_)
            return;
        std::vector<ElfContentCandidate> candidates;
        for (const auto& file : objects_)
        {
            ElfContentCandidate candidate;
            candidate.file          = file.get();
            candidate.normalizeSelf = true;
            bool eligible           = true;
            for (ELF::Section& input : file->sections)
            {
                if (!(input.flags & ELF::SHF_ALLOC) || !input.size)
                    continue;
                if (foldedSections_.contains(&input) || discardedSections_.contains(&input))
                {
                    eligible = false;
                    break;
                }
                if (input.name == ".text" && !candidate.sections[0] && input.type == ELF::SHT_PROGBITS && !(input.flags & (ELF::SHF_WRITE | ELF::SHF_TLS)))
                    candidate.sections[0] = &input;
                else if (input.name == ".eh_frame" && !candidate.sections[1] && input.type == ELF::SHT_PROGBITS && !(input.flags & (ELF::SHF_WRITE | ELF::SHF_EXEC | ELF::SHF_TLS)))
                    candidate.sections[1] = &input;
                else
                {
                    eligible = false;
                    break;
                }
            }
            if (!eligible || !candidate.sections[0])
                continue;
            candidate.sectionCount = candidate.sections[1] ? 2 : 1;
            for (const ELF::Symbol& symbol : file->symbols)
            {
                if (!symbol.section || !symbol.binding())
                    continue;
                if (symbol.section >= file->sections.size() || &file->sections[symbol.section] != candidate.sections[0] || symbol.value || symbol.binding() != 1 ||
                    !symbol.name.starts_with("__swc_fn_") || candidate.symbol)
                {
                    eligible = false;
                    break;
                }
                candidate.symbol = &symbol;
            }
            if (!eligible || !candidate.symbol)
                continue;
            for (const ELF::Relocation& relocation : file->relocations)
            {
                const ELF::Section* source = &file->sections[relocation.section];
                if (source != candidate.sections[0] && source != candidate.sections[1])
                    continue;
                const ELF::Symbol& target = file->symbols[relocation.symbol];
                if (!target.binding() || target.name.empty())
                {
                    eligible = false;
                    break;
                }
                candidate.relocations.push_back(&relocation);
            }
            if (eligible)
                candidates.push_back(std::move(candidate));
        }
        std::unordered_map<std::string_view, size_t> byName;
        for (size_t index = 0; index < candidates.size(); ++index)
            byName.emplace(candidates[index].symbol->name, index);
        std::vector<bool> observed(candidates.size());
        for (const auto& file : objects_)
            for (const ELF::Relocation& relocation : file->relocations)
            {
                // A reference to a copy folded by an earlier pass observes the copy that stands for it.
                const auto target = byName.find(survivingContentName(file->symbols[relocation.symbol].name, contentAliases_));
                if (target == byName.end())
                    continue;
                const ELF::Section& source = file->sections[relocation.section];
                if (source.name == ".eh_frame" || source.name == SymbolTable::IMAGE_SECTION || source.name == SymbolTable::OBJECT_SECTION || source.name.starts_with(".debug"))
                    continue;
                // A call or a tail-call jump only transfers control: neither observes the address.
                const bool directBranch = source.name == ".text" && (relocation.type == ELF::R_PC32 || relocation.type == ELF::R_PLT32) &&
                                          relocation.offset > 0 && relocation.offset <= source.size;
                const std::byte opcode     = directBranch ? file->bytes.span()[source.offset + relocation.offset - 1] : std::byte{0};
                const bool      directCall = directBranch && (opcode == std::byte{0xe8} || opcode == std::byte{0xe9});
                if (!directCall)
                    observed[target->second] = true;
            }
        for (const auto& library : libraries_)
            for (const ELF::Symbol& symbol : library->symbols)
                if (!symbol.section && symbol.binding())
                    if (const auto target = byName.find(survivingContentName(symbol.name, contentAliases_)); target != byName.end())
                        observed[target->second] = true;
        std::vector<size_t> order;
        order.reserve(candidates.size());
        for (const bool addressObserved : {true, false})
            for (size_t index = 0; index < candidates.size(); ++index)
                if (observed[index] == addressObserved)
                    order.push_back(index);
        for (size_t index = 0; index < order.size(); ++index)
            byName[candidates[order[index]].symbol->name] = index;
        std::vector<std::vector<size_t>> readers(candidates.size());
        std::vector<size_t>              canonical(candidates.size());
        for (size_t index = 0; index < order.size(); ++index)
        {
            canonical[index]      = index;
            const auto& candidate = candidates[order[index]];
            for (const ELF::Relocation* relocation : candidate.relocations)
            {
                const auto target = byName.find(candidate.file->symbols[relocation->symbol].name);
                if (target != byName.end())
                    readers[target->second].push_back(index);
            }
        }
        const auto targetKey = [&](const ElfContentCandidate& candidate, const ELF::Relocation& relocation) {
            return contentRelocationTarget(candidate, relocation, contentAliases_);
        };
        const auto hash = [&](const size_t index) {
            return contentHash(candidates[order[index]], targetKey);
        };
        const auto equal = [&](const size_t index, const size_t other) {
            // An observed address must stay distinct from every other function, except from
            // another artifact's copy of the same declaration: that is one function.
            const bool mayFold = !observed[order[index]] || sameFunctionAcrossArtifacts(candidates[order[index]].symbol->name, candidates[order[other]].symbol->name);
            return mayFold && sameContent(candidates[order[index]], candidates[order[other]], targetKey);
        };
        foldIdenticalContentGraph(readers, hash, equal, [&](const size_t index, const size_t survivor) {
            canonical[index] = survivor;
            contentAliases_.emplace(candidates[order[index]].symbol->name, candidates[order[survivor]].symbol->name);
        });
        for (size_t index = 0; index < order.size(); ++index)
        {
            if (canonical[index] == index)
                continue;
            size_t survivor = canonical[index];
            while (canonical[survivor] != survivor)
                survivor = canonical[survivor];
            auto& candidate = candidates[order[index]];
            foldedSections_.emplace(candidate.sections[0], candidates[order[survivor]].sections[0]);
            // Keep only the survivor's unwind and source records, so one address
            // cannot select conflicting frame descriptions or stack-trace names.
            for (ELF::Section& input : candidate.file->sections)
                if (&input != candidate.sections[0])
                    discardedSections_.insert(&input);
            candidate.file->relocations.clear();
            for (ELF::Symbol& symbol : candidate.file->symbols)
                if (symbol.section && symbol.section < candidate.file->sections.size() && &candidate.file->sections[symbol.section] != candidate.sections[0])
                    symbol = {};
        }
    }

    // Constants and functions reference each other: a type descriptor names its lifecycle
    // functions, and a function names the constants it reads. Each pass can therefore expose
    // new duplicates to the other one, until neither finds any.
    void ElfImageLink::foldIdenticalContent()
    {
        for (size_t folded = SIZE_MAX; folded != foldedSections_.size();)
        {
            folded = foldedSections_.size();
            foldReadOnlyData();
            foldFunctions();
        }
    }

    // An executable keeps one descriptor per type: see unifyTypeDescriptors.
    bool ElfImageLink::unifyTypeDescriptors()
    {
        if (shared_)
            return false;

        struct Allocation
        {
            ELF::File*         file    = nullptr;
            ELF::Section*      section = nullptr;
            const ELF::Symbol* symbol  = nullptr;
        };
        std::vector<Allocation> allocations;
        for (const auto& file : objects_)
        {
            Allocation allocation{.file = file.get()};
            if (contentUnit(*file, allocation.section, allocation.symbol) == ContentUnitKind::Constant && !foldedSections_.contains(allocation.section))
                allocations.push_back(allocation);
        }

        const auto name = [&](const size_t index) {
            return std::string_view{allocations[index].symbol->name};
        };
        const auto fold = [&](const size_t index, const size_t survivor) {
            const Allocation& copy = allocations[index];
            foldedSections_.emplace(copy.section, allocations[survivor].section);
            contentAliases_.emplace(copy.symbol->name, allocations[survivor].symbol->name);
            std::erase_if(copy.file->relocations, [&](const ELF::Relocation& relocation) { return &copy.file->sections[relocation.section] == copy.section; });
        };
        return swc::unifyTypeDescriptors(allocations.size(), name, fold);
    }

    // What nothing reaches any more is left out of the image: see reachContent.
    void ElfImageLink::discardUnreachableContent()
    {
        if (shared_ || archiveObjects_.empty())
            return;

        std::vector<ELF::File*>                         units;
        std::unordered_map<const ELF::Section*, size_t> unitBySection;
        std::unordered_set<const ELF::File*>            unitFiles;
        for (const auto& file : objects_)
        {
            ELF::Section*      section = nullptr;
            const ELF::Symbol* symbol  = nullptr;
            if (!archiveObjects_.contains(file.get()) || contentUnit(*file, section, symbol) == ContentUnitKind::None || foldedSections_.contains(section))
                continue;
            unitBySection.emplace(section, units.size());
            units.push_back(file.get());
            unitFiles.insert(file.get());
        }

        const auto unitOf = [&](const ELF::Section* section) {
            for (auto folded = foldedSections_.find(const_cast<ELF::Section*>(section)); folded != foldedSections_.end(); folded = foldedSections_.find(const_cast<ELF::Section*>(section)))
                section = folded->second;
            const auto unit = unitBySection.find(section);
            return unit == unitBySection.end() ? SIZE_MAX : unit->second;
        };
        const auto unitOfSymbol = [&](const ELF::File& file, const ELF::Symbol& symbol) {
            if (symbol.section && symbol.section < file.sections.size())
                return unitOf(&file.sections[symbol.section]);
            const auto global = globals_.find(symbol.name);
            if (symbol.section || global == globals_.end())
                return SIZE_MAX;
            const ELF::File&   definer    = *global->second.definition.file;
            const ELF::Symbol& definition = global->second.definition.symbol();
            return definition.section && definition.section < definer.sections.size() ? unitOf(&definer.sections[definition.section]) : SIZE_MAX;
        };
        const auto visitTargets = [&](const ELF::File& file, const auto& visit) {
            for (const ELF::Relocation& relocation : file.relocations)
                if (relocation.type)
                    if (const size_t unit = unitOfSymbol(file, file.symbols[relocation.symbol]); unit != SIZE_MAX)
                        visit(unit);
        };

        std::vector<size_t> roots;
        const auto          addRoot = [&](const size_t unit) {
            roots.push_back(unit);
        };
        for (const auto& file : objects_)
            if (!unitFiles.contains(file.get()))
                visitTargets(*file, addRoot);
        for (const auto& library : libraries_)
            for (const ELF::Symbol& symbol : library->symbols)
                if (!symbol.section && symbol.binding())
                    if (const size_t unit = unitOfSymbol(*library, symbol); unit != SIZE_MAX)
                        roots.push_back(unit);

        const std::vector<bool> reached = reachContent(units.size(), roots, [&](const size_t unit, const auto& visit) { visitTargets(*units[unit], visit); });
        for (size_t unit = 0; unit < units.size(); ++unit)
        {
            if (reached[unit])
                continue;
            for (ELF::Section& input : units[unit]->sections)
                discardedSections_.insert(&input);
            units[unit]->relocations.clear();
        }
    }

    bool ElfImageLink::mergeObjects()
    {
        struct ArrayContribution
        {
            ELF::File*    file;
            ELF::Section* input;
            uint32_t      priority = 65535;
        };
        std::vector<ArrayContribution> arrays;
        std::vector<ArrayContribution> frames;
        for (const auto& file : objects_)
        {
            for (size_t index = 1; index < file->sections.size(); ++index)
            {
                ELF::Section& input = file->sections[index];
                if (foldedSections_.contains(&input) || discardedSections_.contains(&input))
                    continue;
                if (input.name == ".eh_frame")
                {
                    frames.push_back({file.get(), &input});
                    continue;
                }
                if (input.type < ELF::SHT_INIT_ARRAY || input.type > ELF::SHT_PREINIT_ARRAY)
                {
                    if (!mergeSection(*file, input))
                        return false;
                    continue;
                }
                ArrayContribution contribution{file.get(), &input};
                const size_t      suffix = input.name.rfind('.');
                if (suffix != std::string::npos && suffix > 0)
                {
                    const char* begin  = input.name.data() + suffix + 1;
                    const char* end    = input.name.data() + input.name.size();
                    const auto  parsed = std::from_chars(begin, end, contribution.priority);
                    if (parsed.ec != std::errc{} || parsed.ptr != end || contribution.priority > 65535)
                        return fail(std::format("{}: ELF constructor priority needs an integer from 0 to 65535", file->name));
                }
                arrays.push_back(contribution);
            }
        }
        // One dynamic tag describes each array, so priority subsections must be merged
        // globally. Equal priorities retain input order; fini arrays run in reverse at exit.
        std::stable_sort(arrays.begin(), arrays.end(), [](const ArrayContribution& left, const ArrayContribution& right) { return std::tie(left.input->type, left.priority) < std::tie(right.input->type, right.priority); });
        for (const ArrayContribution& contribution : arrays)
            if (!mergeSection(*contribution.file, *contribution.input))
                return false;
        for (const auto& [input, folded] : foldedSections_)
        {
            // A survivor of one folding pass can itself be folded by a later one.
            const ELF::Section* survivor = folded;
            for (auto next = foldedSections_.find(const_cast<ELF::Section*>(survivor)); next != foldedSections_.end(); next = foldedSections_.find(const_cast<ELF::Section*>(survivor)))
                survivor = next->second;
            input->output       = survivor->output;
            input->contribution = survivor->contribution;
        }
        for (const auto& frame : frames)
            if (!mergeSection(*frame.file, *frame.input))
                return false;
        if (!emitNativeUnwind())
            return false;
        for (const auto& [index, _] : sharedCieOffsets_)
        {
            sections_[index].bytes.appendLe32(0);
            sections_[index].size = sections_[index].bytes.size();
        }
        return true;
    }

    size_t ElfImageLink::addTarget(const std::string_view name, const SymbolReference& reference, const bool imported)
    {
        const ELF::Symbol& symbol = reference.symbol();
        Target             target;
        target.name       = name;
        target.reference  = reference;
        target.info       = imported ? static_cast<uint8_t>((symbol.binding() == 2 ? 0x20 : 0x10) | (symbol.type() == K_STT_GNU_IFUNC ? K_STT_FUNC : symbol.type())) : symbol.info;
        target.visibility = imported ? 0 : symbol.visibility;
        target.size       = symbol.size;
        target.weak       = symbol.binding() == 2;
        target.imported   = imported;
        if (!imported && symbol.section == ELF::SHN_ABS)
        {
            target.absolute = true;
            target.offset   = symbol.value;
        }
        else if (!imported && symbol.section == ELF::SHN_COMMON)
        {
            SWC_ASSERT(std::has_single_bit(std::max<uint64_t>(1, symbol.value)));
            target.section     = section(".bss", ELF::SHT_NOBITS, ELF::SHF_ALLOC | ELF::SHF_WRITE, std::max<uint64_t>(1, symbol.value));
            OutputSection& bss = sections_[target.section];
            target.offset      = alignTo(bss.size, std::max<uint64_t>(1, symbol.value));
            bss.size           = target.offset + symbol.size;
        }
        else if (!imported && symbol.section)
        {
            const ELF::Section& contribution = reference.file->sections[symbol.section];
            target.section                   = contribution.output;
            target.offset                    = contribution.contribution + symbol.value;
        }
        targets_.push_back(std::move(target));
        return targets_.size() - 1;
    }

    bool ElfImageLink::resolveTargets()
    {
        if (!job_->elfRuntimeHook.empty())
        {
            const auto hook = globals_.find(job_->elfRuntimeHook.view());
            if (hook == globals_.end())
                return fail("shared module has no runtime initialization hook");
            globals_.try_emplace(K_SHARED_RUNTIME_HOOK_SYMBOL, hook->second);
        }

        // Preserve name order for COMMON storage and the emitted symbol tables.
        std::vector<GlobalSymbols::value_type*> orderedDefinitions;
        orderedDefinitions.reserve(globals_.size());
        for (auto& entry : globals_)
            orderedDefinitions.push_back(&entry);
        std::ranges::sort(orderedDefinitions, {}, [](const auto* entry) { return entry->first; });
        targets_.reserve(orderedDefinitions.size());
        for (auto* entry : orderedDefinitions)
            entry->second.target = addTarget(entry->first, entry->second.definition, false);

        for (const auto& library : libraries_)
            for (const ELF::Symbol& symbol : library->symbols)
            {
                if (symbol.section || !symbol.binding())
                    continue;
                const auto found = globals_.find(symbol.name);
                if (found != globals_.end())
                    targets_[found->second.target].exported = true;
            }
        for (const auto& file : objects_)
        {
            for (size_t index = 0; index < file->symbols.size(); ++index)
            {
                ELF::Symbol& symbol = file->symbols[index];
                if (symbol.binding())
                {
                    const auto [global, inserted] = globals_.try_emplace(symbol.name);
                    if (inserted)
                    {
                        const auto            imported  = imports_.find(symbol.name);
                        const SymbolReference reference = imported != imports_.end() ? imported->second : SymbolReference{file.get(), index};
                        global->second.target           = addTarget(symbol.name, reference, true);
                    }
                    symbol.target = global->second.target;
                }
                else
                    symbol.target = addTarget(symbol.name, {file.get(), index}, false);
            }
        }
        for (const auto& file : objects_)
            for (const ELF::Relocation& relocation : file->relocations)
            {
                if (!relocation.type)
                    continue;
                Target& target        = targets_[file->symbols[relocation.symbol].target];
                target.used           = true;
                const bool localTls   = target.section && (sections_[target.section].flags & ELF::SHF_TLS);
                const bool dynamicTls = target.imported && target.reference.file->shared && target.reference.symbol().type() == K_STT_TLS;
                if (relocation.type == ELF::R_TLSGD)
                {
                    if (!localTls && !dynamicTls)
                        return fail(std::format("{}: TLS relocation requires a definition for '{}'", file->name, target.name));
                    if (target.tlsGot == K_NO_TARGET)
                    {
                        target.tlsGot = sections_[got_].bytes.size();
                        sections_[got_].bytes.resize(target.tlsGot + 16);
                    }
                    continue;
                }
                if (relocation.type == ELF::R_TLSLD)
                {
                    if (!tdata_ && !tbss_)
                        return fail(std::format("{}: local-dynamic TLS relocation requires a TLS segment", file->name));
                    if (tlsModuleGot_ == K_NO_TARGET)
                    {
                        tlsModuleGot_ = sections_[got_].bytes.size();
                        sections_[got_].bytes.resize(tlsModuleGot_ + 16);
                    }
                    continue;
                }
                if (relocation.type == ELF::R_DTPOFF32)
                {
                    if (!localTls)
                        return fail(std::format("{}: module-relative TLS relocation requires a local definition for '{}'", file->name, target.name));
                    continue;
                }
                if (localTls || (target.imported && target.reference.symbol().type() == K_STT_TLS))
                    return fail(std::format("{}: TLS symbol '{}' needs a supported TLS relocation model", file->name, target.name));
                if (!target.imported && !target.absolute && !target.section && target.reference.symbol().section)
                    return fail(std::format("{}: symbol '{}' references a discarded metadata section", file->name, target.name));
                if (target.imported && !target.reference.file->shared && !target.weak)
                    return fail(std::format("cannot resolve ELF symbol '{}' referenced by '{}'", target.name, file->name));
                if ((relocation.type == ELF::R_PC32 || relocation.type == ELF::R_PLT32) && target.imported && target.reference.symbol().type() == 1)
                {
                    if (shared_ || target.reference.symbol().visibility == 3)
                        return fail(std::format("shared or protected imported ELF data '{}' needs a GOT-relative access", target.name));
                    if (!target.copy)
                    {
                        const ELF::Symbol& imported  = target.reference.symbol();
                        uint64_t           alignment = 16;
                        if (imported.section < target.reference.file->sections.size())
                        {
                            const uint64_t sectionAlign = target.reference.file->sections[imported.section].align;
                            const uint64_t valueAlign   = imported.value ? imported.value & (~imported.value + 1) : sectionAlign;
                            alignment                   = std::max(alignment, std::min(sectionAlign, valueAlign));
                        }
                        if (alignment > UINT32_MAX || target.size > UINT32_MAX)
                            return fail(std::format("imported ELF data '{}' exceeds the image size or alignment range", target.name));
                        target.section     = section(".bss", ELF::SHT_NOBITS, ELF::SHF_ALLOC | ELF::SHF_WRITE, alignment);
                        OutputSection& bss = sections_[target.section];
                        target.offset      = alignTo(bss.size, alignment);
                        bss.size           = target.offset + target.size;
                        if (bss.size > UINT32_MAX)
                            return fail("ELF copy relocations exceed the image size limit");
                        target.copy = true;
                    }
                }
                const ELF::Section& source = file->sections[relocation.section];
                // The target type already treats a shared IFUNC as a function. The GOT resolves its implementation.
                const bool importedFunctionAddress = !shared_ && target.imported && target.reference.file->shared &&
                                                     (target.info & 15) == K_STT_FUNC && relocation.type == ELF::R_ABS64 &&
                                                     source.output && (sections_[source.output].flags & ELF::SHF_ALLOC) &&
                                                     !(sections_[source.output].flags & ELF::SHF_WRITE);
                if (relocation.type == ELF::R_GOTPCREL || relocation.type == ELF::R_GOTPCRELX || relocation.type == ELF::R_REX_GOTPCRELX ||
                    ((relocation.type == ELF::R_PC32 || relocation.type == ELF::R_PLT32) && target.imported && !target.copy) || importedFunctionAddress)
                {
                    if (target.got == K_NO_TARGET)
                    {
                        target.got = sections_[got_].bytes.size();
                        sections_[got_].bytes.appendLe64(0);
                    }
                    if (((relocation.type == ELF::R_PC32 || relocation.type == ELF::R_PLT32) || importedFunctionAddress) && target.plt == K_NO_TARGET)
                    {
                        target.plt = sections_[plt_].bytes.size();
                        sections_[plt_].bytes.resize(target.plt + 16, std::byte{0x90});
                    }
                }
            }
        return true;
    }

    uint32_t ElfImageLink::dynamicString(const std::string_view name)
    {
        return sections_[dynstr_].bytes.appendStringEntry(name);
    }

    uint64_t ElfImageLink::address(const Target& target) const
    {
        return target.absolute ? target.offset : target.section ? sections_[target.section].address + target.offset
                                                                : 0;
    }

    uint64_t ElfImageLink::symbolValue(const Target& target) const
    {
        const uint64_t value = address(target);
        if (target.section && (target.info & 15) == K_STT_TLS)
            return value - (base_ + tls_.begin);
        return value;
    }

    uint16_t ElfImageLink::programCount() const
    {
        return (shared_ ? 9 : 10) + (tdata_ || tbss_ ? 1 : 0);
    }

    bool ElfImageLink::prepareDynamic()
    {
        dynstr_  = section(".dynstr", ELF::SHT_STRTAB, ELF::SHF_ALLOC);
        dynsym_  = section(".dynsym", ELF::SHT_DYNSYM, ELF::SHF_ALLOC, 8);
        hash_    = section(".hash", 5, ELF::SHF_ALLOC, 8);
        versym_  = section(".gnu.version", 0x6fffffff, ELF::SHF_ALLOC, 2);
        verneed_ = section(".gnu.version_r", 0x6ffffffe, ELF::SHF_ALLOC, 8);
        rela_    = section(".rela.dyn", ELF::SHT_RELA, ELF::SHF_ALLOC, 8);
        dynamic_ = section(".dynamic", ELF::SHT_DYNAMIC, ELF::SHF_ALLOC | ELF::SHF_WRITE, 8);
        unwind_  = section(".eh_frame_hdr", ELF::SHT_PROGBITS, ELF::SHF_ALLOC, 4);
        sections_[dynstr_].bytes.pushBack(std::byte{0});
        dynamicCount_ = 1;
        for (Target& target : targets_)
        {
            if ((target.info >> 4) == 0 || target.name.empty() || target.visibility == 1 || target.visibility == 2)
                continue;
            if (!target.imported && ((!target.section && !target.absolute) || (!shared_ && !target.exported)))
                continue;
            // Shared objects export their definitions. Executables only export definitions
            // needed by a DSO; private functions remain in .symtab and runtime debug metadata.
            if (target.imported)
            {
                if (!target.used)
                    continue;
                if (target.reference.file->shared)
                {
                    const std::string& provider = target.reference.file->soname;
                    if (std::ranges::find(needed_, provider) == needed_.end())
                        needed_.push_back(provider);
                    const std::string_view version = target.reference.symbol().version;
                    if (!version.empty())
                    {
                        const auto [entry, inserted] = versions_.try_emplace({provider, std::string(version)}, static_cast<uint16_t>(versions_.size() + 2));
                        SWC_UNUSED(inserted);
                        target.version = entry->second;
                    }
                }
            }
            target.dynamicIndex = static_cast<uint32_t>(dynamicCount_++);
            target.nameOffset   = dynamicString(target.name);
        }
        if (dynamicCount_ > UINT32_MAX || versions_.size() >= 0x7ffe)
            return fail("ELF dynamic symbols exceed the supported index range");
        for (const std::string& needed : needed_)
            neededOffsets_.push_back(dynamicString(needed));
        // One Verneed record per provider, followed by its Vernaux records.
        std::map<std::string, std::vector<std::pair<std::string, uint16_t>>> providers;
        for (const auto& [key, index] : versions_)
            providers[key.first].push_back({key.second, index});
        for (auto provider = providers.begin(); provider != providers.end(); ++provider)
        {
            ByteArray& bytes = sections_[verneed_].bytes;
            bytes.appendLe16(1);
            bytes.appendLe16(static_cast<uint16_t>(provider->second.size()));
            const uint32_t fileName = dynamicString(provider->first);
            bytes.appendLe32(fileName);
            bytes.appendLe32(16);
            bytes.appendLe32(std::next(provider) == providers.end() ? 0 : static_cast<uint32_t>(16 + provider->second.size() * 16));
            for (size_t index = 0; index < provider->second.size(); ++index)
            {
                const auto& [name, version] = provider->second[index];
                bytes.appendLe32(ELF::hash(name));
                bytes.appendLe16(0);
                bytes.appendLe16(version);
                const uint32_t nameOffset = dynamicString(name);
                bytes.appendLe32(nameOffset);
                bytes.appendLe32(index + 1 == provider->second.size() ? 0 : 16);
            }
        }
        sections_[verneed_].info      = static_cast<uint32_t>(providers.size());
        sections_[verneed_].link      = static_cast<uint32_t>(dynstr_);
        sections_[versym_].link       = static_cast<uint32_t>(dynsym_);
        sections_[versym_].entrySize  = 2;
        sections_[dynsym_].link       = static_cast<uint32_t>(dynstr_);
        sections_[dynsym_].info       = 1;
        sections_[dynsym_].entrySize  = 24;
        sections_[hash_].link         = static_cast<uint32_t>(dynsym_);
        sections_[hash_].entrySize    = 4;
        sections_[rela_].link         = static_cast<uint32_t>(dynsym_);
        sections_[rela_].entrySize    = 24;
        sections_[dynamic_].link      = static_cast<uint32_t>(dynstr_);
        sections_[dynamic_].entrySize = 16;
        sections_[dynsym_].bytes.resize(dynamicCount_ * 24);
        sections_[versym_].bytes.resize(dynamicCount_ * 2);
        const uint32_t bucketCount = std::max<uint32_t>(1, static_cast<uint32_t>(dynamicCount_ / 4));
        ByteArray&     hashes      = sections_[hash_].bytes;
        hashes.resize(8 + (bucketCount + dynamicCount_) * 4);
        hashes.writeLe32(0, bucketCount);
        hashes.writeLe32(4, static_cast<uint32_t>(dynamicCount_));
        for (const Target& target : targets_)
        {
            if (!target.dynamicIndex)
                continue;
            const uint32_t bucket   = ELF::hash(target.name) % bucketCount;
            const uint32_t previous = hashes.readLe32(8 + bucket * 4);
            hashes.writeLe32(8 + (bucketCount + target.dynamicIndex) * 4, previous);
            hashes.writeLe32(8 + bucket * 4, target.dynamicIndex);
        }
        relocationCount_ = tlsModuleGot_ != K_NO_TARGET ? 1 : 0;
        for (const Target& target : targets_)
        {
            if (target.tlsGot != K_NO_TARGET)
                relocationCount_ += target.imported ? 2 : 1;
            if (target.got != K_NO_TARGET && ((target.imported && !target.copy) || (shared_ && !target.absolute)))
                ++relocationCount_;
            if (target.copy)
                ++relocationCount_;
        }
        for (const auto& file : objects_)
        {
            for (const ELF::Relocation& relocation : file->relocations)
            {
                const ELF::Section& source = file->sections[relocation.section];
                if (relocation.type == ELF::R_ABS64 && source.output && (source.flags & ELF::SHF_ALLOC))
                {
                    const Target& target     = targets_[file->symbols[relocation.symbol].target];
                    const bool    pltAddress = !shared_ && target.imported && target.plt != K_NO_TARGET &&
                                            !(sections_[source.output].flags & ELF::SHF_WRITE);
                    if (!target.absolute && (shared_ || (target.imported && !target.copy && !pltAddress)))
                        ++relocationCount_;
                }
            }
        }
        sections_[rela_].bytes.resize(relocationCount_ * 24);
        sections_[unwind_].bytes.resize(12 + frameOffsets_.size() * 8);
        // Reserve exactly the entries emitted by finishDynamic, before assigning addresses.
        size_t entries = 15 + needed_.size();
        runpathOffset_ = dynamicString("$ORIGIN");
        if (shared_)
            sonameOffset_ = dynamicString(job_->outputPath.filename().string());
        if (!versions_.empty())
            entries += 3;
        if (shared_)
            ++entries;
        for (const auto& output : sections_)
            if (output.type == ELF::SHT_INIT_ARRAY || output.type == ELF::SHT_FINI_ARRAY || output.type == ELF::SHT_PREINIT_ARRAY)
                entries += 2;
        sections_[dynamic_].bytes.resize(entries * 16);
        return true;
    }

    bool ElfImageLink::layout()
    {
        if (!job_->elfStripSymbols)
        {
            symtab_ = section(".symtab", ELF::SHT_SYMTAB, 0, 8);
            strtab_ = section(".strtab", ELF::SHT_STRTAB, 0);
            sections_[strtab_].bytes.pushBack(std::byte{0});
            size_t   staticCount = 1;
            uint32_t localCount  = 1;
            for (Target& target : targets_)
            {
                if (target.name.empty() && !target.section && !target.absolute)
                    continue;
                target.staticNameOffset = sections_[strtab_].bytes.appendStringEntry(target.name);
                ++staticCount;
                if (!(target.info >> 4))
                    ++localCount;
            }
            sections_[symtab_].bytes.resize(staticCount * 24);
            sections_[symtab_].entrySize = 24;
            sections_[symtab_].link      = static_cast<uint32_t>(strtab_);
            sections_[symtab_].info      = localCount;
        }
        shstrtab_ = section(".shstrtab", ELF::SHT_STRTAB, 0);
        sections_[shstrtab_].bytes.pushBack(std::byte{0});
        for (size_t index = 1; index < sections_.size(); ++index)
            sections_[index].nameOffset = sections_[shstrtab_].bytes.appendStringEntry(sections_[index].name);
        for (OutputSection& output : sections_)
        {
            if (output.type != ELF::SHT_NOBITS)
                output.size = output.bytes.size();
            if (output.flags & ELF::SHF_ALLOC)
                page_ = std::max(page_, output.align);
        }
        base_           = shared_ ? 0 : alignTo(0x400000, page_);
        uint64_t cursor = 64 + uint64_t{programCount()} * 56;
        for (size_t group = 0; group < 4; ++group)
        {
            if (group)
                cursor = alignTo(cursor, page_);
            segments_[group].begin = group ? cursor : 0;
            for (const bool uninitialized : {false, true})
            {
                if (group == 3 && uninitialized && (tdata_ || tbss_))
                    layoutTls(cursor);
                for (size_t index = 1; index < sections_.size(); ++index)
                {
                    OutputSection& output = sections_[index];
                    if (!(output.flags & ELF::SHF_ALLOC) || (output.flags & ELF::SHF_TLS) || (output.type == ELF::SHT_NOBITS) != uninitialized)
                        continue;
                    const bool   writable = (output.flags & ELF::SHF_WRITE) != 0;
                    const bool   relro    = output.name == ".dynamic" || output.name == ".got" || output.name.starts_with(".data.rel.ro") || output.type == ELF::SHT_INIT_ARRAY || output.type == ELF::SHT_FINI_ARRAY || output.type == ELF::SHT_PREINIT_ARRAY;
                    const size_t selected = output.flags & ELF::SHF_EXEC ? 1 : writable ? (relro ? 2 : 3)
                                                                                        : 0;
                    if (selected != group)
                        continue;
                    cursor         = alignTo(cursor, output.align);
                    output.offset  = cursor;
                    output.address = base_ + cursor;
                    cursor += output.size;
                    if (!uninitialized)
                        segments_[group].end = cursor;
                }
            }
            if (group == 2)
                cursor = alignTo(cursor, page_);
            segments_[group].memoryEnd = cursor;
            segments_[group].end       = std::max(segments_[group].end, segments_[group].begin);
            if (group != 3)
                segments_[group].end = cursor;
        }
        cursor = std::max(segments_[3].end, segments_[3].begin);
        for (size_t index = 1; index < sections_.size(); ++index)
        {
            OutputSection& output = sections_[index];
            if (output.flags & ELF::SHF_ALLOC)
                continue;
            cursor         = alignTo(cursor, output.align);
            output.offset  = cursor;
            output.address = 0;
            cursor += output.size;
        }
        fileEnd_ = alignTo(cursor, 8);
        if (fileEnd_ > UINT32_MAX || segments_[3].memoryEnd > UINT32_MAX || sections_.size() >= 0xff00)
            return fail("ELF image exceeds the supported size or section index range");
        return true;
    }

    void ElfImageLink::layoutTls(uint64_t& cursor)
    {
        cursor     = alignTo(cursor, tlsAlign_);
        tls_.begin = tls_.end = cursor;
        if (tdata_)
        {
            OutputSection& output = sections_[tdata_];
            output.offset         = cursor;
            output.address        = base_ + cursor;
            cursor += output.size;
            tls_.end         = cursor;
            segments_[3].end = cursor;
        }
        if (tbss_)
        {
            OutputSection& output = sections_[tbss_];
            cursor                = alignTo(cursor, output.align);
            output.offset         = cursor;
            output.address        = base_ + cursor;
            cursor += output.size;
        }
        tls_.memoryEnd = cursor;
    }

    void ElfImageLink::appendDynamicRelocation(const uint64_t location, const uint32_t type, const Target& target, const int64_t addend)
    {
        dynamicRelocations_.push_back({location, type == ELF::R_RELATIVE ? 0 : target.dynamicIndex, type, addend});
    }

    bool ElfImageLink::relocate()
    {
        if (tlsModuleGot_ != K_NO_TARGET)
            dynamicRelocations_.push_back({.address = sections_[got_].address + tlsModuleGot_, .type = ELF::R_DTPMOD64});
        for (const Target& target : targets_)
        {
            if (target.tlsGot != K_NO_TARGET)
            {
                const uint64_t location = sections_[got_].address + target.tlsGot;
                dynamicRelocations_.push_back({location, target.imported ? target.dynamicIndex : 0, ELF::R_DTPMOD64, 0});
                if (target.imported)
                    appendDynamicRelocation(location + 8, ELF::R_DTPOFF64, target);
                else
                    sections_[got_].bytes.writeLe64(target.tlsGot + 8, address(target) - (base_ + tls_.begin));
            }
            if (target.got != K_NO_TARGET)
            {
                const uint64_t location = sections_[got_].address + target.got;
                if (target.imported && !target.copy)
                    appendDynamicRelocation(location, ELF::R_GLOB_DAT, target);
                else if (shared_ && !target.absolute)
                    appendDynamicRelocation(location, ELF::R_RELATIVE, target, static_cast<int64_t>(address(target)));
                else
                    sections_[got_].bytes.writeLe64(target.got, address(target));
            }
            if (target.plt != K_NO_TARGET)
            {
                ByteArray& code            = sections_[plt_].bytes;
                code[target.plt]           = std::byte{0xff};
                code[target.plt + 1]       = std::byte{0x25};
                const int64_t displacement = static_cast<int64_t>(sections_[got_].address + target.got) - static_cast<int64_t>(sections_[plt_].address + target.plt + 6);
                if (displacement < INT32_MIN || displacement > INT32_MAX)
                    return fail("ELF import trampoline exceeds its signed 32-bit displacement range");
                code.writeLe32(target.plt + 2, static_cast<uint32_t>(displacement));
            }
            if (target.copy)
                appendDynamicRelocation(address(target), ELF::R_COPY, target);
        }
        for (const auto& file : objects_)
        {
            for (const ELF::Relocation& relocation : file->relocations)
            {
                const ELF::Section& source = file->sections[relocation.section];
                if (!source.output || !relocation.type)
                    continue;
                OutputSection& output = sections_[source.output];
                const Target&  target = targets_[file->symbols[relocation.symbol].target];
                uint64_t       offset = source.contribution + relocation.offset;
                if (source.name == ".eh_frame")
                {
                    const auto remapped = unwindRelocationOffsets_.find(&relocation);
                    if (remapped != unwindRelocationOffsets_.end())
                    {
                        if (remapped->second == UINT64_MAX)
                            continue;
                        offset = remapped->second;
                    }
                }
                const uint64_t location  = output.address + offset;
                uint64_t       value     = address(target);
                const bool     got       = relocation.type == ELF::R_GOTPCREL || relocation.type == ELF::R_GOTPCRELX || relocation.type == ELF::R_REX_GOTPCRELX;
                const bool     tlsGot    = relocation.type == ELF::R_TLSGD || relocation.type == ELF::R_TLSLD;
                const bool     tlsOffset = relocation.type == ELF::R_DTPOFF32;
                const bool     relative  = relocation.type == ELF::R_PC32 || relocation.type == ELF::R_PLT32 || relocation.type == ELF::R_PC64 || got;
                const bool     full      = relocation.type == ELF::R_ABS64 || relocation.type == ELF::R_PC64;
                if (relative && !got && target.imported && !target.copy && target.plt == K_NO_TARGET)
                    return fail(std::format("{}: imported symbol '{}' needs a PLT-compatible relocation", file->name, target.name));
                if (!relative && !tlsGot && !tlsOffset && relocation.type != ELF::R_ABS64 && relocation.type != ELF::R_32 && relocation.type != ELF::R_32S)
                    return fail(std::format("{}: ELF relocation type {} is not supported for '{}'", file->name, relocation.type, target.name));
                if (relocation.offset > source.size || (full ? 8u : 4u) > source.size - relocation.offset || output.type == ELF::SHT_NOBITS)
                    return fail(std::format("{}: relocation for '{}' extends beyond its section", file->name, target.name));
                if (tlsGot || tlsOffset)
                {
                    if (tlsGot)
                    {
                        const size_t slot = relocation.type == ELF::R_TLSGD ? target.tlsGot : tlsModuleGot_;
                        value             = sections_[got_].address + slot - location;
                    }
                    else
                        value -= base_ + tls_.begin;
                    const int64_t result = std::bit_cast<int64_t>(value + static_cast<uint64_t>(relocation.addend));
                    if (result < INT32_MIN || result > INT32_MAX)
                        return fail(std::format("{}: TLS relocation for '{}' exceeds its signed 32-bit range", file->name, target.name));
                    output.bytes.writeLe32(offset, static_cast<uint32_t>(result));
                    continue;
                }
                if (got)
                    value = sections_[got_].address + target.got;
                else if (relative && target.imported && !target.copy)
                    value = sections_[plt_].address + target.plt;
                const bool allocated = (output.flags & ELF::SHF_ALLOC) != 0;
                if (shared_ && allocated && !target.absolute && (relocation.type == ELF::R_32 || relocation.type == ELF::R_32S))
                    return fail(std::format("{}: absolute 32-bit relocation for '{}' needs position-independent code", file->name, target.name));
                if (relocation.type == ELF::R_ABS64 && allocated && shared_ && !target.absolute)
                {
                    if (!(output.flags & ELF::SHF_WRITE))
                        return fail(std::format("{}: absolute relocation for '{}' needs writable relocation storage, found '{}'", file->name, target.name, output.name));
                    if (target.imported)
                        appendDynamicRelocation(location, ELF::R_ABS64, target, relocation.addend);
                    else
                        appendDynamicRelocation(location, ELF::R_RELATIVE, target, static_cast<int64_t>(value + static_cast<uint64_t>(relocation.addend)));
                    output.bytes.writeLe64(offset, 0);
                    continue;
                }
                if (target.imported && !target.copy && !relative)
                {
                    if (allocated)
                    {
                        if (!shared_ && relocation.type == ELF::R_ABS64 && target.plt != K_NO_TARGET && !(output.flags & ELF::SHF_WRITE))
                            value = sections_[plt_].address + target.plt;
                        else
                        {
                            // Absolute imported pointers in writable data are resolved by the loader.
                            if (relocation.type != ELF::R_ABS64 || !(output.flags & ELF::SHF_WRITE))
                                return fail(std::format("{}: imported symbol '{}' needs a GOT-relative access", file->name, target.name));
                            appendDynamicRelocation(location, ELF::R_ABS64, target, relocation.addend);
                            output.bytes.writeLe64(offset, 0);
                            continue;
                        }
                    }
                    else
                        value = 0;
                }
                value += static_cast<uint64_t>(relocation.addend);
                if (relative)
                    value -= location;
                const int64_t signedValue = std::bit_cast<int64_t>(value);
                if (!full && (relative || relocation.type == ELF::R_32S) && (signedValue < INT32_MIN || signedValue > INT32_MAX))
                    return fail(std::format("{}: relocation for '{}' exceeds its signed 32-bit range", file->name, target.name));
                if (relocation.type == ELF::R_32 && value > UINT32_MAX)
                    return fail(std::format("{}: relocation for '{}' exceeds its unsigned 32-bit range", file->name, target.name));
                if (full)
                    output.bytes.writeLe64(offset, value);
                else
                    output.bytes.writeLe32(offset, static_cast<uint32_t>(value));
            }
        }
        return true;
    }

    bool ElfImageLink::buildUnwindHeader()
    {
        std::vector<std::pair<uint64_t, uint64_t>> frames;
        uint64_t                                   frameSection = 0;
        for (const auto& [index, offset] : frameOffsets_)
        {
            const OutputSection& output = sections_[index];
            frameSection                = output.address;
            const int32_t  displacement = std::bit_cast<int32_t>(output.bytes.readLe32(offset + 8));
            const uint64_t pc           = output.address + offset + 8 + static_cast<uint64_t>(displacement);
            frames.emplace_back(pc, output.address + offset);
        }
        std::ranges::sort(frames);
        ByteArray bytes;
        bytes.pushBack(std::byte{1});
        bytes.pushBack(std::byte{0x1b}); // PC-relative signed 32-bit .eh_frame pointer.
        bytes.pushBack(std::byte{3});    // Unsigned 32-bit FDE count.
        bytes.pushBack(std::byte{0x3b}); // Header-relative signed 32-bit table entries.
        const uint64_t base = sections_[unwind_].address;
        bytes.appendLe32(static_cast<uint32_t>(frameSection ? frameSection - (base + 4) : 0));
        bytes.appendLe32(static_cast<uint32_t>(frames.size()));
        for (const auto& [pc, frame] : frames)
        {
            bytes.appendLe32(static_cast<uint32_t>(pc - base));
            bytes.appendLe32(static_cast<uint32_t>(frame - base));
        }
        SWC_ASSERT(bytes.size() == sections_[unwind_].size);
        sections_[unwind_].bytes = std::move(bytes);
        return true;
    }

    void ElfImageLink::dynamicEntry(const uint64_t tag, const uint64_t value)
    {
        sections_[dynamic_].bytes.appendLe64(tag);
        sections_[dynamic_].bytes.appendLe64(value);
    }

    bool ElfImageLink::finishDynamic()
    {
        for (const Target& target : targets_)
        {
            if (!target.dynamicIndex)
                continue;
            ByteArray&     symbols = sections_[dynsym_].bytes;
            const uint64_t entry   = uint64_t{target.dynamicIndex} * 24;
            symbols.writeLe32(entry, target.nameOffset);
            symbols[entry + 4] = static_cast<std::byte>(target.info);
            symbols[entry + 5] = static_cast<std::byte>(target.visibility);
            symbols.writeLe16(entry + 6, target.absolute ? ELF::SHN_ABS : static_cast<uint16_t>(target.section));
            symbols.writeLe64(entry + 8, symbolValue(target));
            symbols.writeLe64(entry + 16, target.size);
            sections_[versym_].bytes.writeLe16(uint64_t{target.dynamicIndex} * 2, target.version);
        }
        ByteArray& relocations = sections_[rela_].bytes;
        relocations.clear();
        // RELATIVE entries precede symbol lookups; stable ordering keeps emitted bytes deterministic.
        std::stable_sort(dynamicRelocations_.begin(), dynamicRelocations_.end(), [](const DynamicRelocation& left, const DynamicRelocation& right) { return (left.type == ELF::R_RELATIVE) > (right.type == ELF::R_RELATIVE); });
        for (const DynamicRelocation& relocation : dynamicRelocations_)
        {
            relocations.appendLe64(relocation.address);
            relocations.appendLe64((uint64_t{relocation.symbol} << 32) | relocation.type);
            relocations.appendLe64(std::bit_cast<uint64_t>(relocation.addend));
        }
        if (relocations.size() != sections_[rela_].size)
            return fail("ELF relocation planning disagrees with the final relocation count");
        ByteArray& dynamic = sections_[dynamic_].bytes;
        dynamic.clear();
        for (const uint32_t offset : neededOffsets_)
            dynamicEntry(1, offset); // DT_NEEDED
        if (shared_)
            dynamicEntry(14, sonameOffset_);
        dynamicEntry(5, sections_[dynstr_].address);
        dynamicEntry(10, sections_[dynstr_].size);
        dynamicEntry(6, sections_[dynsym_].address);
        dynamicEntry(11, 24);
        dynamicEntry(4, sections_[hash_].address);
        dynamicEntry(7, sections_[rela_].address);
        dynamicEntry(8, sections_[rela_].size);
        dynamicEntry(9, 24);
        dynamicEntry(3, sections_[got_].address);
        dynamicEntry(24, 0);                     // DT_BIND_NOW: Swag also carries arguments in R10/R11.
        dynamicEntry(30, shared_ ? 0x0a : 0x08); // DF_SYMBOLIC | DF_BIND_NOW.
        dynamicEntry(0x6ffffffb, 1);             // DF_1_NOW
        dynamicEntry(shared_ ? 16 : 21, 0);      // DT_SYMBOLIC or the loader's DT_DEBUG slot.
        dynamicEntry(29, runpathOffset_);
        if (!versions_.empty())
        {
            dynamicEntry(0x6ffffff0, sections_[versym_].address);
            dynamicEntry(0x6ffffffe, sections_[verneed_].address);
            dynamicEntry(0x6fffffff, sections_[verneed_].info);
        }
        for (const OutputSection& output : sections_)
        {
            const uint64_t tag = output.type == ELF::SHT_INIT_ARRAY ? 25 : output.type == ELF::SHT_FINI_ARRAY  ? 26
                                                                       : output.type == ELF::SHT_PREINIT_ARRAY ? 32
                                                                                                               : 0;
            if (tag)
            {
                dynamicEntry(tag, output.address);
                dynamicEntry(tag == 25 ? 27 : tag == 26 ? 28
                                                        : 33,
                             output.size);
            }
        }
        dynamicEntry(0, 0);
        if (dynamic.size() != sections_[dynamic_].size)
            return fail("ELF dynamic table planning disagrees with the final entry count");
        if (!symtab_)
            return buildUnwindHeader();

        ByteArray& symbols = sections_[symtab_].bytes;
        size_t     index   = 1;
        for (const bool local : {true, false})
        {
            for (const Target& target : targets_)
            {
                if (((target.info >> 4) == 0) != local || (target.name.empty() && !target.section && !target.absolute))
                    continue;
                const uint64_t entry = index++ * 24;
                symbols.writeLe32(entry, target.staticNameOffset);
                symbols[entry + 4] = static_cast<std::byte>(target.info);
                symbols[entry + 5] = static_cast<std::byte>(target.visibility);
                symbols.writeLe16(entry + 6, target.absolute ? ELF::SHN_ABS : static_cast<uint16_t>(target.section));
                symbols.writeLe64(entry + 8, symbolValue(target));
                symbols.writeLe64(entry + 16, target.size);
            }
        }
        return buildUnwindHeader();
    }

    void appendProgram(ByteArray& bytes, const uint32_t type, const uint32_t flags, const uint64_t offset, const uint64_t address, const uint64_t fileSize, const uint64_t memorySize, const uint64_t align)
    {
        bytes.appendLe32(type);
        bytes.appendLe32(flags);
        bytes.appendLe64(offset);
        bytes.appendLe64(address);
        bytes.appendLe64(address);
        bytes.appendLe64(fileSize);
        bytes.appendLe64(memorySize);
        bytes.appendLe64(align);
    }

    bool ElfImageLink::emit(ByteArray& bytes)
    {
        ByteArray      image(64);
        const uint16_t phCount = programCount();
        image.writeLe32(0, 0x464c457f);
        image[4] = std::byte{2};
        image[5] = std::byte{1};
        image[6] = std::byte{1};
        image.writeLe16(16, shared_ ? 3 : 2);
        image.writeLe16(18, 62);
        image.writeLe32(20, 1);
        if (!shared_)
        {
            const auto entry = globals_.find("_start");
            if (entry == globals_.end())
                return fail("ELF executable has no process entry symbol");
            image.writeLe64(24, address(targets_[entry->second.target]));
        }
        image.writeLe64(32, 64);
        image.writeLe64(40, fileEnd_);
        image.writeLe16(52, 64);
        image.writeLe16(54, 56);
        image.writeLe16(56, phCount);
        image.writeLe16(58, 64);
        image.writeLe16(60, static_cast<uint16_t>(sections_.size()));
        image.writeLe16(62, static_cast<uint16_t>(shstrtab_));
        appendProgram(image, 6, 4, 64, base_ + 64, phCount * 56, phCount * 56, 8);
        if (!shared_)
            appendProgram(image, 3, 4, sections_[interp_].offset, sections_[interp_].address, sections_[interp_].size, sections_[interp_].size, 1);
        for (size_t index = 0; index < 4; ++index)
        {
            const Segment& segment = segments_[index];
            appendProgram(image, 1, index == 1 ? 5 : index ? 6
                                                           : 4,
                          segment.begin, base_ + segment.begin, segment.end - segment.begin, segment.memoryEnd - segment.begin, page_);
        }
        const OutputSection& dynamic = sections_[dynamic_];
        appendProgram(image, 2, 6, dynamic.offset, dynamic.address, dynamic.size, dynamic.size, 8);
        if (tdata_ || tbss_)
            appendProgram(image, 7, 4, tls_.begin, base_ + tls_.begin, tls_.end - tls_.begin, tls_.memoryEnd - tls_.begin, tlsAlign_);
        const OutputSection& unwind = sections_[unwind_];
        appendProgram(image, 0x6474e550, 4, unwind.offset, unwind.address, unwind.size, unwind.size, 4);
        appendProgram(image, 0x6474e551, 6, 0, 0, 0, 0, 16);
        const Segment& relro = segments_[2];
        appendProgram(image, 0x6474e552, 4, relro.begin, base_ + relro.begin, relro.end - relro.begin, relro.memoryEnd - relro.begin, 1);
        SWC_ASSERT(image.size() == 64 + size_t{phCount} * 56);
        image.resize(fileEnd_);
        // Release each section once the image holds it, so the merged contents and the image
        // never both exist in full.
        for (size_t index = 1; index < sections_.size(); ++index)
        {
            OutputSection& output = sections_[index];
            if (output.type != ELF::SHT_NOBITS && !output.bytes.empty())
                std::memcpy(image.data() + output.offset, output.bytes.data(), output.bytes.size());
            output.bytes = ByteArray{};
        }
        image.resize(image.size() + 64); // Mandatory null section.
        for (size_t index = 1; index < sections_.size(); ++index)
        {
            const OutputSection& output = sections_[index];
            image.appendLe32(output.nameOffset);
            image.appendLe32(output.type);
            image.appendLe64(output.flags);
            image.appendLe64(output.address);
            image.appendLe64(output.offset);
            image.appendLe64(output.size);
            image.appendLe32(output.link);
            image.appendLe32(output.info);
            image.appendLe64(output.align);
            image.appendLe64(output.entrySize);
        }
        bytes = std::move(image);
        return true;
    }

    bool ElfImageLink::run(ByteArray& bytes)
    {
        search_ = job_->elfSearchDirs;
        for (const std::string_view variable : {"LIBRARY_PATH", "LD_LIBRARY_PATH"})
        {
            const auto value = Os::readEnvironmentVariable(variable);
            if (!value)
                continue;
            std::string_view paths = value->view();
            while (!paths.empty())
            {
                const size_t           separator = paths.find(':');
                const std::string_view path      = paths.substr(0, separator);
                if (!path.empty())
                    search_.emplace_back(path);
                if (separator == std::string_view::npos)
                    break;
                paths.remove_prefix(separator + 1);
            }
        }
        for (const char* directory : {"/usr/local/lib", "/lib/x86_64-linux-gnu", "/usr/lib/x86_64-linux-gnu", "/lib64", "/usr/lib64", "/lib", "/usr/lib"})
            search_.emplace_back(directory);
        got_ = section(".got", ELF::SHT_PROGBITS, ELF::SHF_ALLOC | ELF::SHF_WRITE, 8);
        plt_ = section(".plt", ELF::SHT_PROGBITS, ELF::SHF_ALLOC | ELF::SHF_EXEC, 16);
        if (!shared_)
        {
            interp_ = section(".interp", ELF::SHT_PROGBITS, ELF::SHF_ALLOC);
            // The Linux x86-64 ABI uses this runtime interpreter independently of GCC.
            sections_[interp_].bytes.appendStringEntry("/lib64/ld-linux-x86-64.so.2");
            if (!addBootstrap())
                return false;
        }
        for (const LinkArchiveMember& object : job_->archiveMembers)
            if (!readObject(object.bytes.span(), object.name))
                return false;
        for (const fs::path& library : job_->elfLibraries)
            if (!loadLibrary(library))
                return false;
        if (!extractArchives())
            return false;
        foldIdenticalContent();
        if (unifyTypeDescriptors())
            foldIdenticalContent();
        discardUnreachableContent();
        if (!mergeObjects() || !resolveTargets() || !prepareDynamic() || !layout() || !relocate() || !finishDynamic())
            return false;
        return emit(bytes);
    }
}

bool buildElfImage(ByteArray& outBytes, Utf8& outError, const LinkJob& job)
{
    outBytes.clear();
    outError.clear();
    return ElfImageLink(outError, job).run(outBytes);
}

SWC_END_NAMESPACE();
