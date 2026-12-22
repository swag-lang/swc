#include "pch.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Backend/Debug/SymbolTable.h"
#include "Backend/Linker/Format.COFF.h"
#include "Backend/Linker/IdenticalContentFold.h"
#include "Support/Core/StringMap.h"
#include "Support/Math/Hash.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool containsRange(const std::span<const std::byte> bytes, const size_t offset, const size_t size) noexcept
    {
        return offset <= bytes.size() && size <= bytes.size() - offset;
    }

    template<typename T>
    bool tryReadValue(T& outValue, const std::span<const std::byte> bytes, const size_t offset) noexcept
    {
        static_assert(std::is_trivially_copyable_v<T>);
        if (!containsRange(bytes, offset, sizeof(T)))
            return false;

        std::memcpy(&outValue, bytes.data() + offset, sizeof(T));
        return true;
    }

    std::string_view readStringTableNameView(std::span<const std::byte> bytes, size_t stringTableOffset, uint32_t nameOffset)
    {
        const size_t start = stringTableOffset + nameOffset;
        if (start >= bytes.size())
            return {};

        const auto* begin = reinterpret_cast<const char*>(bytes.data() + start);
        size_t      len   = 0;
        while (start + len < bytes.size() && begin[len] != '\0')
            ++len;
        return {begin, len};
    }

    std::string_view symbolNameView(const PE::Symbol& record, std::span<const std::byte> bytes, size_t symbolOffset, size_t stringTableOffset)
    {
        if (record.N.Name.Short != 0)
        {
            // Borrow from the input image, not the temporary PE::Symbol copy.
            const auto* shortName = reinterpret_cast<const char*>(bytes.data() + symbolOffset + offsetof(PE::Symbol, N));
            size_t      len       = 0;
            while (len < PE::SIZEOF_SHORT_NAME && shortName[len] != '\0')
                ++len;
            return {shortName, len};
        }

        return readStringTableNameView(bytes, stringTableOffset, record.N.Name.Long);
    }
}

EnumFlags<LinkSectionFlagsE> linkSectionFlagsFromCoffCharacteristics(uint32_t characteristics)
{
    EnumFlags<LinkSectionFlagsE> flags;
    if (characteristics & PE::SCN_CNT_CODE)
        flags.add(LinkSectionFlagsE::Code);
    if (characteristics & PE::SCN_MEM_EXECUTE)
        flags.add(LinkSectionFlagsE::Execute);
    if (characteristics & PE::SCN_MEM_READ)
        flags.add(LinkSectionFlagsE::Read);
    if (characteristics & PE::SCN_MEM_WRITE)
        flags.add(LinkSectionFlagsE::Write);
    if (characteristics & PE::SCN_CNT_UNINITIALIZED_DATA)
        flags.add(LinkSectionFlagsE::Uninit);

    return flags;
}

bool linkRelocKindFromCoffType(LinkRelocKind& outKind, uint16_t type)
{
    switch (type)
    {
        case PE::REL_AMD64_ADDR64:
            outKind = LinkRelocKind::Abs64;
            return true;
        case PE::REL_AMD64_ADDR32NB:
            outKind = LinkRelocKind::Rva32;
            return true;
        case PE::REL_AMD64_REL32:
        case PE::REL_AMD64_REL32_1:
        case PE::REL_AMD64_REL32_2:
        case PE::REL_AMD64_REL32_3:
        case PE::REL_AMD64_REL32_4:
        case PE::REL_AMD64_REL32_5:
            outKind = LinkRelocKind::Rel32;
            return true;
        case PE::REL_AMD64_SECREL:
            outKind = LinkRelocKind::SecRel32;
            return true;
        default:
            return false;
    }
}

namespace
{
    struct CoffSymbolRecordView
    {
        std::string_view name;
        int32_t          sectionNumber = 0;
        uint32_t         value         = 0;
        bool             local         = false;
    };

    struct CoffSectionDefinitionView
    {
        std::string_view         name;
        PE::SectionDefinitionAux auxiliary{};
    };

    void readCoffDirectives(CoffObject& object, const std::span<const std::byte> bytes)
    {
        std::string_view directives{reinterpret_cast<const char*>(bytes.data()), bytes.size()};
        if (directives.starts_with("\xEF\xBB\xBF"))
            directives.remove_prefix(3);
        constexpr std::string_view whitespace{" \t\r\n\0", 5};
        constexpr std::string_view alternateName = "/alternatename:";
        while (!directives.empty())
        {
            const size_t start = directives.find_first_not_of(whitespace);
            if (start == std::string_view::npos)
                break;
            directives.remove_prefix(start);
            const bool             quoted = directives.front() == '"';
            const size_t           skip   = quoted ? 1 : 0;
            const size_t           end    = quoted ? directives.find('"', 1) : directives.find_first_of(whitespace);
            const std::string_view token  = directives.substr(skip, end == std::string_view::npos ? end : end - skip);
            directives.remove_prefix(end == std::string_view::npos ? directives.size() : end + skip);
            const size_t colon = token.find(':');
            if (colon == std::string_view::npos || colon + 1 == token.size())
                continue;
            Utf8 option(token.substr(0, colon + 1));
            option.make_lower();
            if (option == "/include:")
            {
                object.forcedSymbols.emplace_back(token.substr(colon + 1));
                continue;
            }
            if (option != alternateName)
                continue;
            const std::string_view names = token.substr(colon + 1);
            const size_t           split = names.find('=');
            if (split != 0 && split != std::string_view::npos && split + 1 < names.size())
                object.weakExternals.push_back({Utf8{names.substr(0, split)}, Utf8{names.substr(split + 1)}, true});
        }
    }

    bool readCoffContent(std::vector<CoffInputSymbol>& outSymbols, CoffObject* outObject, Diagnostic& outDiag, const std::span<const std::byte> bytes, const bool requireLocalRelocations = false, const std::string_view localNamePrefix = {})
    {
        PE::FileHeader fileHeader{};
        if (!tryReadValue(fileHeader, bytes, 0))
        {
            outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_header);
            return false;
        }

        if (fileHeader.Machine != PE::FILE_MACHINE_AMD64)
        {
            outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_unsupported_machine);
            return false;
        }

        const size_t sectionTableOffset = sizeof(PE::FileHeader) + fileHeader.SizeOfOptionalHeader;
        const size_t sectionCount       = fileHeader.NumberOfSections;
        const size_t symbolTableOffset  = fileHeader.PointerToSymbolTable;
        const size_t symbolCount        = fileHeader.NumberOfSymbols;
        const size_t stringTableOffset  = symbolTableOffset + symbolCount * sizeof(PE::Symbol);

        // Views stay within this call; copy names only when they become owned output symbols or
        // relocations. Auxiliary records retain their index but have no name of their own.
        std::vector<CoffSymbolRecordView>                   records(symbolCount);
        std::vector<std::pair<size_t, PE::WeakExternalAux>> weakExternals;
        std::vector<std::pair<size_t, Utf8>>                localNames;
        std::vector<CoffSectionDefinitionView>              sectionDefinitions;
        for (size_t i = 0; i < symbolCount;)
        {
            const size_t symbolOffset = symbolTableOffset + i * sizeof(PE::Symbol);
            PE::Symbol   record{};
            if (!tryReadValue(record, bytes, symbolOffset))
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_symbols);
                return false;
            }

            records[i].name          = symbolNameView(record, bytes, symbolOffset, stringTableOffset);
            records[i].sectionNumber = record.SectionNumber;
            records[i].value         = record.Value;

            // MSVC reuses names such as $LN6 for separate symbol records, even
            // within one member. Retain the identity of each local reference.
            const bool local = record.StorageClass == PE::SYM_CLASS_STATIC || record.StorageClass == PE::SYM_CLASS_LABEL;
            records[i].local = local;
            if (!localNamePrefix.empty() && local && record.SectionNumber > 0 && !records[i].name.empty())
                localNames.emplace_back(i, std::format("{}{}", localNamePrefix, i));

            if (outObject && record.StorageClass == PE::SYM_CLASS_STATIC && !record.Value && !record.Type &&
                record.SectionNumber > 0 && std::cmp_less_equal(record.SectionNumber, sectionCount) && record.NumberOfAuxSymbols)
            {
                if (sectionDefinitions.empty())
                    sectionDefinitions.resize(sectionCount);
                CoffSectionDefinitionView& definition = sectionDefinitions[record.SectionNumber - 1];
                definition.name                       = records[i].name;
                if (!tryReadValue(definition.auxiliary, bytes, symbolOffset + sizeof(record)))
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_symbols);
                    return false;
                }
            }

            if (record.StorageClass == PE::SYM_CLASS_WEAK_EXTERNAL)
            {
                PE::WeakExternalAux aux{};
                if (!record.NumberOfAuxSymbols || i + 1 >= symbolCount || !tryReadValue(aux, bytes, symbolOffset + sizeof(record)))
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_symbols);
                    return false;
                }
                weakExternals.emplace_back(i, aux);
            }

            const size_t step = 1 + record.NumberOfAuxSymbols;
            i += step;
        }

        for (const auto& [index, name] : localNames)
            records[index].name = name.view();

        for (const auto& [index, aux] : weakExternals)
        {
            if (aux.TagIndex >= records.size() || records[aux.TagIndex].name.empty())
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_reloc_symbol_out_of_range);
                return false;
            }
            if (outObject && !records[index].name.empty() &&
                (aux.Characteristics == PE::WEAK_SEARCH_NOLIBRARY || aux.Characteristics == PE::WEAK_SEARCH_LIBRARY || aux.Characteristics == PE::WEAK_SEARCH_ALIAS))
                outObject->weakExternals.push_back({Utf8{records[index].name}, Utf8{records[aux.TagIndex].name}, aux.Characteristics == PE::WEAK_SEARCH_LIBRARY});
        }

        // Validate every section and relocation, even when the caller only needs defined symbols.
        if (outObject)
            outObject->sections.resize(sectionCount);

        for (size_t s = 0; s < sectionCount; ++s)
        {
            PE::SectionHeader header{};
            if (!tryReadValue(header, bytes, sectionTableOffset + s * sizeof(PE::SectionHeader)))
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_section);
                return false;
            }

            std::string_view name{reinterpret_cast<const char*>(header.Name), PE::SIZEOF_SHORT_NAME};
            name = name.substr(0, name.find('\0'));
            if (name.starts_with('/'))
            {
                uint32_t nameOffset     = 0;
                uint32_t tableSize      = 0;
                const auto [end, error] = std::from_chars(name.data() + 1, name.data() + name.size(), nameOffset);
                if (error != std::errc{} || end != name.data() + name.size() || nameOffset < sizeof(tableSize) ||
                    !tryReadValue(tableSize, bytes, stringTableOffset) || nameOffset >= tableSize ||
                    !containsRange(bytes, stringTableOffset, tableSize))
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_section);
                    return false;
                }
                name = readStringTableNameView(bytes.first(stringTableOffset + tableSize), stringTableOffset, nameOffset);
                if (name.empty() || name.size() >= tableSize - nameOffset)
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_section);
                    return false;
                }
            }

            CoffInputSection* section = outObject ? &outObject->sections[s] : nullptr;
            if (section)
            {
                section->name            = Utf8{name};
                section->characteristics = header.Characteristics;
                section->isBss           = (header.Characteristics & PE::SCN_CNT_UNINITIALIZED_DATA) != 0;
                section->bssSize         = section->isBss ? header.SizeOfRawData : 0;
                if ((header.Characteristics & PE::SCN_LNK_COMDAT) && !sectionDefinitions.empty())
                {
                    const CoffSectionDefinitionView& definition = sectionDefinitions[s];
                    if (definition.name == name)
                    {
                        section->comdatSelection = definition.auxiliary.Selection;
                        section->comdatParent    = definition.auxiliary.Number | (uint32_t{definition.auxiliary.HighNumber} << 16);
                    }
                }
            }

            const bool isUninit = (header.Characteristics & PE::SCN_CNT_UNINITIALIZED_DATA) != 0;
            if (!isUninit && header.SizeOfRawData != 0 && header.PointerToRawData != 0)
            {
                if (!containsRange(bytes, header.PointerToRawData, header.SizeOfRawData))
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_section_out_of_bounds);
                    return false;
                }

                if (section)
                {
                    const auto rawBegin = bytes.begin() + header.PointerToRawData;
                    const auto rawEnd   = rawBegin + header.SizeOfRawData;
                    section->bytes.assign(rawBegin, rawEnd);
                }
                if (outObject && name == ".drectve")
                    readCoffDirectives(*outObject, bytes.subspan(header.PointerToRawData, header.SizeOfRawData));
            }

            if (header.NumberOfRelocations == 0 && (header.Characteristics & PE::SCN_LNK_NRELOC_OVFL) == 0)
                continue;

            size_t   relocOffset = header.PointerToRelocations;
            uint32_t relocCount  = header.NumberOfRelocations;
            if (header.Characteristics & PE::SCN_LNK_NRELOC_OVFL)
            {
                // The real count lives in the first record; skip that placeholder.
                PE::Relocation overflow{};
                if (!tryReadValue(overflow, bytes, relocOffset))
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_reloc_overflow);
                    return false;
                }

                relocCount = overflow.RelocCount;
                relocOffset += sizeof(PE::Relocation);
                if (relocCount > 0)
                    relocCount -= 1;
            }

            if (section)
                section->relocs.reserve(relocCount);

            for (uint32_t r = 0; r < relocCount; ++r)
            {
                PE::Relocation reloc{};
                if (!tryReadValue(reloc, bytes, relocOffset + r * sizeof(PE::Relocation)))
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_relocs);
                    return false;
                }

                if (reloc.SymbolTableIndex >= records.size())
                {
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_reloc_symbol_out_of_range);
                    return false;
                }

                const CoffSymbolRecordView& target = records[reloc.SymbolTableIndex];
                if (requireLocalRelocations && (target.name.empty() || target.sectionNumber <= 0 || std::cmp_greater(target.sectionNumber, sectionCount)))
                    return false;

                if (section)
                {
                    CoffInputReloc out;
                    out.offset     = reloc.VirtualAddress;
                    out.symbolName = Utf8{target.name};
                    out.type       = reloc.Type;
                    section->relocs.push_back(std::move(out));
                }
            }
        }

        // Collect the symbols this object defines (those bound to one of its sections).
        for (const CoffSymbolRecordView& record : records)
        {
            const int32_t sectionNumber = record.sectionNumber;
            if (sectionNumber <= 0 || std::cmp_greater(sectionNumber, sectionCount))
                continue;
            if (record.name.empty())
                continue;

            CoffInputSymbol symbol;
            symbol.name         = Utf8{record.name};
            symbol.sectionIndex = static_cast<uint32_t>(sectionNumber - 1);
            symbol.value        = record.value;
            symbol.local        = record.local;
            outSymbols.push_back(std::move(symbol));
        }

        return true;
    }
}

bool readCoffObject(CoffObject& outObject, Diagnostic& outDiag, const ByteArray& bytes)
{
    return readCoffObject(outObject, outDiag, bytes.span());
}

bool readCoffObject(CoffObject& outObject, Diagnostic& outDiag, const std::span<const std::byte> bytes, const std::string_view localNamePrefix)
{
    outObject = {};
    return readCoffContent(outObject.definedSymbols, &outObject, outDiag, bytes, false, localNamePrefix);
}

bool readCoffDefinedSymbols(std::vector<CoffInputSymbol>& outSymbols, Diagnostic& outDiag, const std::span<const std::byte> bytes)
{
    outSymbols.clear();
    return readCoffContent(outSymbols, nullptr, outDiag, bytes);
}

bool isSelfContainedCoffObject(const std::span<const std::byte> bytes, const std::string_view requiredSymbol)
{
    std::vector<CoffInputSymbol> symbols;
    Diagnostic                   diag;
    return readCoffContent(symbols, nullptr, diag, bytes, true) &&
           std::ranges::any_of(symbols, [&](const CoffInputSymbol& symbol) { return symbol.name == requiredSymbol; });
}

namespace
{
    bool omitCoffSection(const CoffInputSection& section)
    {
        return section.name.view().starts_with(".debug") || section.name.view() == SymbolTable::OBJECT_SECTION ||
               (section.characteristics & PE::SCN_LNK_REMOVE);
    }

    void discardDuplicateCoffComdats(std::vector<CoffObject>& objects)
    {
        std::unordered_map<std::string_view, const CoffInputSection*> selected;
        for (CoffObject& object : objects)
        {
            if (std::ranges::none_of(object.sections, [](const CoffInputSection& section) { return section.comdatSelection == PE::COMDAT_SELECT_ANY; }))
                continue;

            const size_t                        count = object.sections.size();
            std::vector<const CoffInputSymbol*> keys(count);
            std::vector<bool>                   multipleDefinitions(count);
            for (const CoffInputSymbol& symbol : object.definedSymbols)
            {
                if (symbol.local || symbol.sectionIndex >= count)
                    continue;
                const size_t section         = symbol.sectionIndex;
                multipleDefinitions[section] = keys[section] != nullptr;
                keys[section]                = &symbol;
            }

            std::vector<size_t>              roots;
            std::vector<std::vector<size_t>> children(count);
            bool                             hasDuplicate = false;
            for (size_t index = 0; index < count; ++index)
            {
                const CoffInputSection& section = object.sections[index];
                if (omitCoffSection(section))
                    continue;
                if (section.comdatSelection == PE::COMDAT_ASSOCIATIVE && section.comdatParent && section.comdatParent <= count &&
                    !omitCoffSection(object.sections[section.comdatParent - 1]))
                {
                    children[section.comdatParent - 1].push_back(index);
                    if (!keys[index])
                        continue;
                }
                if (section.comdatSelection == PE::COMDAT_SELECT_ANY && keys[index] && !keys[index]->value && !multipleDefinitions[index])
                {
                    const auto [prior, inserted] = selected.try_emplace(keys[index]->name.view(), &section);
                    if (!inserted && prior->second->name == section.name && prior->second->characteristics == section.characteristics)
                    {
                        hasDuplicate = true;
                        continue;
                    }
                }
                roots.push_back(index);
            }
            if (!hasDuplicate)
                continue;

            std::unordered_map<std::string_view, size_t> localTargets;
            for (const CoffInputSymbol& symbol : object.definedSymbols)
                if (symbol.local && symbol.sectionIndex < count)
                    localTargets.try_emplace(symbol.name.view(), symbol.sectionIndex);

            // External references to the key resolve to the first definition.
            // Object-local references still require their own section. Keeping an
            // associative section also keeps its owner and the rest of the group.
            const auto reached = reachContent(count, roots, [&](const size_t index, const auto& visit) {
                const CoffInputSection& section = object.sections[index];
                for (const size_t child : children[index])
                    visit(child);
                if (section.comdatSelection == PE::COMDAT_ASSOCIATIVE && section.comdatParent && section.comdatParent <= count)
                    visit(section.comdatParent - 1);
                for (const CoffInputReloc& relocation : section.relocs)
                    if (const auto local = localTargets.find(relocation.symbolName.view()); local != localTargets.end())
                        visit(local->second);
            });
            for (size_t index = 0; index < count; ++index)
                object.sections[index].discarded = !reached[index];
        }
    }

    // A compiler gives a function or a constant its own COMDAT section so that a link can leave
    // it out. Initializer and thread-storage records are found by position instead of by name.
    bool isRemovableCoffComdat(const CoffInputSection& section)
    {
        const auto name = section.name.view();
        return section.comdatSelection && section.comdatSelection != PE::COMDAT_ASSOCIATIVE && !(section.characteristics & PE::SCN_MEM_WRITE) &&
               !name.starts_with(".CRT") && !name.starts_with(".tls");
    }

    // Every retained section of a link, numbered across its objects, with the names they define.
    class CoffSectionGraph
    {
    public:
        struct Address
        {
            size_t   unit  = 0;
            uint32_t value = 0;
        };

        CoffSectionGraph(std::vector<CoffObject>& objects, const CoffLinkRoots& linkRoots) :
            aliases_(linkRoots.aliases)
        {
            for (CoffObject& object : objects)
            {
                const size_t firstUnit    = units.size();
                const size_t sectionCount = object.sections.size();
                units.resize(firstUnit + sectionCount);
                parents.resize(units.size(), SIZE_MAX);
                children.resize(units.size());
                const auto retained = [&](const size_t index) {
                    return index < sectionCount && !object.sections[index].discarded && !omitCoffSection(object.sections[index]);
                };
                for (size_t index = 0; index < sectionCount; ++index)
                {
                    if (!retained(index))
                        continue;
                    CoffInputSection& section = object.sections[index];
                    const size_t      unit    = firstUnit + index;
                    units[unit]               = &section;
                    if (section.comdatSelection != PE::COMDAT_ASSOCIATIVE || !section.comdatParent || !retained(section.comdatParent - 1))
                        continue;
                    parents[unit] = firstUnit + section.comdatParent - 1;
                    children[parents[unit]].push_back(unit);
                }

                // The first retained definition of a name is the one the image uses.
                for (const CoffInputSymbol& symbol : object.definedSymbols)
                    if (retained(symbol.sectionIndex))
                        addresses_.try_emplace(symbol.name.view(), Address{firstUnit + symbol.sectionIndex, symbol.value});
            }
        }

        const Address* find(const Utf8& name) const
        {
            if (const auto found = addresses_.find(name.view()); found != addresses_.end())
                return &found->second;
            if (!aliases_)
                return nullptr;
            const auto alias = aliases_->find(name);
            if (alias == aliases_->end())
                return nullptr;
            const auto found = addresses_.find(alias->second.view());
            return found == addresses_.end() ? nullptr : &found->second;
        }

        std::vector<CoffInputSection*>   units; // null for a section the image leaves out
        std::vector<size_t>              parents;
        std::vector<std::vector<size_t>> children;

    private:
        std::unordered_map<std::string_view, Address> addresses_;
        const std::unordered_map<Utf8, Utf8>*         aliases_ = nullptr;
    };

    // Visits what the link names besides the relocations of the objects.
    template<typename Visit>
    void visitCoffLinkRoots(const CoffSectionGraph& graph, const LinkImage& image, const CoffLinkRoots& linkRoots, Visit visit)
    {
        const auto visitName = [&](const Utf8& name) {
            if (const auto* address = graph.find(name))
                visit(address->unit);
        };
        for (const LinkSection& section : image.sections)
            for (const LinkReloc& relocation : section.relocs)
                visitName(relocation.symbolName);
        for (const LinkExport& exported : image.exports)
            visitName(exported.symbolName);
        for (const Utf8& symbol : linkRoots.forcedSymbols)
            visitName(symbol);
        visitName(image.entrySymbol);
        visitName(Utf8("_tls_used")); // the image writer looks it up by name
    }

    void discardUnreachableCoffComdats(CoffSectionGraph& graph, const LinkImage& image, const CoffLinkRoots& linkRoots)
    {
        std::vector<size_t> roots;
        for (size_t unit = 0; unit < graph.units.size(); ++unit)
            if (graph.units[unit] && graph.parents[unit] == SIZE_MAX && !isRemovableCoffComdat(*graph.units[unit]))
                roots.push_back(unit);
        visitCoffLinkRoots(graph, image, linkRoots, [&](const size_t unit) { roots.push_back(unit); });

        // A group stays whole: its key brings the associative sections, and one of them brings its key.
        const std::vector<bool> reached = reachContent(graph.units.size(), roots, [&](const size_t unit, const auto& visit) {
            for (const size_t child : graph.children[unit])
                visit(child);
            if (graph.parents[unit] != SIZE_MAX)
                visit(graph.parents[unit]);
            for (const CoffInputReloc& relocation : graph.units[unit]->relocs)
                if (const auto* address = graph.find(relocation.symbolName))
                    visit(address->unit);
        });
        for (size_t unit = 0; unit < graph.units.size(); ++unit)
        {
            if (!graph.units[unit] || reached[unit])
                continue;
            graph.units[unit]->discarded = true;
            graph.units[unit]            = nullptr;
        }
    }

    bool isCoffUnwindSection(const CoffInputSection& section)
    {
        return section.name.view().starts_with(".pdata") || section.name.view().starts_with(".xdata");
    }

    // A call or a jump ends with its displacement. Its last opcode byte cannot be taken for the
    // ModRM byte of an instruction that computes the address.
    bool isCoffBranch(const CoffInputSection& section, const CoffInputReloc& relocation)
    {
        if (!(section.characteristics & PE::SCN_CNT_CODE) || relocation.type != PE::REL_AMD64_REL32 || !relocation.offset || relocation.offset > section.bytes.size())
            return false;
        const auto opcode = std::to_integer<uint8_t>(section.bytes[relocation.offset - 1]);
        if (opcode == 0xE8 || opcode == 0xE9)
            return true;
        return (opcode & 0xF0) == 0x80 && relocation.offset > 1 && section.bytes[relocation.offset - 2] == std::byte{0x0F};
    }

    // Keeps one copy of the foreign functions whose code, unwind data and exception data are the
    // same. Templates over different types often compile to one body. A program may compare
    // function addresses, so a function folds only when nothing but calls, jumps and virtual
    // tables names it.
    void foldIdenticalCoffFunctions(const CoffSectionGraph& graph, const std::vector<CoffObject>& objects, const LinkImage& image, const CoffLinkRoots& linkRoots)
    {
        struct Group
        {
            std::vector<size_t> members; // the code, then its associative sections
            size_t              canonical = SIZE_MAX;
            bool                observed  = false;
        };
        struct Member
        {
            size_t group   = SIZE_MAX;
            size_t ordinal = 0;
        };
        std::vector<Group>  groups;
        std::vector<Member> memberOf(graph.units.size());
        for (size_t unit = 0; unit < graph.units.size(); ++unit)
        {
            const CoffInputSection* section = graph.units[unit];
            if (!section || graph.parents[unit] != SIZE_MAX || !isRemovableCoffComdat(*section) || !(section->characteristics & PE::SCN_CNT_CODE))
                continue;
            Group group;
            group.members.push_back(unit);
            for (size_t next = 0; next < group.members.size(); ++next)
            {
                const auto& children = graph.children[group.members[next]];
                group.members.insert(group.members.end(), children.begin(), children.end());
            }
            for (size_t ordinal = 0; ordinal < group.members.size(); ++ordinal)
            {
                memberOf[group.members[ordinal]] = {groups.size(), ordinal};
                group.observed |= (graph.units[group.members[ordinal]]->characteristics & PE::SCN_MEM_WRITE) != 0;
            }
            groups.push_back(std::move(group));
        }
        if (groups.size() < 2)
            return;

        std::vector<bool> virtualTables(graph.units.size());
        size_t            firstUnit = 0;
        for (const CoffObject& object : objects)
        {
            for (const CoffInputSymbol& symbol : object.definedSymbols)
                if (symbol.sectionIndex < object.sections.size() && symbol.name.view().starts_with("??_7"))
                    virtualTables[firstUnit + symbol.sectionIndex] = true;
            firstUnit += object.sections.size();
        }

        for (size_t unit = 0; unit < graph.units.size(); ++unit)
        {
            if (!graph.units[unit])
                continue;
            const CoffInputSection& section = *graph.units[unit];
            const size_t            reader  = memberOf[unit].group;
            for (const CoffInputReloc& relocation : section.relocs)
            {
                const auto* address = graph.find(relocation.symbolName);
                if (!address || memberOf[address->unit].group == SIZE_MAX)
                    continue;
                const auto [target, ordinal] = memberOf[address->unit];

                // Unwind records outside a group describe that very copy of the function.
                const bool named = isCoffBranch(section, relocation) || (virtualTables[unit] && relocation.type == PE::REL_AMD64_ADDR64);
                const bool own   = reader == target && (isCoffUnwindSection(section) || ordinal || address->value);
                groups[target].observed |= !named && !own;
            }
        }
        visitCoffLinkRoots(graph, image, linkRoots, [&](const size_t unit) {
            if (memberOf[unit].group != SIZE_MAX)
                groups[memberOf[unit].group].observed = true;
        });

        // An observed function cannot fold, but it can stand for the others: it comes first.
        std::ranges::stable_partition(groups, [](const Group& group) { return group.observed; });
        for (size_t index = 0; index < groups.size(); ++index)
            for (const size_t unit : groups[index].members)
                memberOf[unit].group = index;

        std::vector<std::vector<size_t>> readers(groups.size());
        for (size_t index = 0; index < groups.size(); ++index)
            for (const size_t unit : groups[index].members)
                for (const CoffInputReloc& relocation : graph.units[unit]->relocs)
                    if (const auto* address = graph.find(relocation.symbolName))
                        if (const size_t target = memberOf[address->unit].group; target != SIZE_MAX && target != index)
                            readers[target].push_back(index);

        // Two relocations agree when they reach the same place of one group, of their own group,
        // or of one other section.
        struct Target
        {
            size_t           place   = SIZE_MAX;
            size_t           ordinal = 0;
            uint32_t         value   = 0;
            std::string_view name;

            bool operator==(const Target&) const = default;
        };
        const auto targetOf = [&](const size_t reader, const CoffInputReloc& relocation) -> Target {
            const auto* address = graph.find(relocation.symbolName);
            if (!address)
                return {.name = relocation.symbolName.view()};
            const auto [group, ordinal] = memberOf[address->unit];
            if (group == SIZE_MAX)
                return {.place = address->unit, .ordinal = SIZE_MAX, .value = address->value};
            if (group == reader)
                return {.place = SIZE_MAX - 1, .ordinal = ordinal, .value = address->value};
            size_t canonical = group;
            while (groups[canonical].canonical != SIZE_MAX)
                canonical = groups[canonical].canonical;
            return {.place = canonical, .ordinal = ordinal, .value = address->value};
        };
        const auto hash = [&](const size_t index) {
            uint32_t result = Math::hashCombine(0, groups[index].members.size());
            for (const size_t unit : groups[index].members)
            {
                const CoffInputSection& section = *graph.units[unit];
                result                          = Math::hashCombine(result, Math::hash(section.bytes.span(), section.characteristics));
                for (const CoffInputReloc& relocation : section.relocs)
                {
                    const Target target = targetOf(index, relocation);
                    result              = Math::hashCombine(result, relocation.offset);
                    result              = Math::hashCombine(result, target.place);
                    result              = Math::hashCombine(result, target.value);
                    result              = Math::hashCombine(result, Math::hash(target.name));
                }
            }
            return result;
        };
        const auto equal = [&](const size_t index, const size_t other) {
            if (groups[index].observed || groups[index].members.size() != groups[other].members.size())
                return false;
            for (size_t ordinal = 0; ordinal < groups[index].members.size(); ++ordinal)
            {
                const CoffInputSection& left  = *graph.units[groups[index].members[ordinal]];
                const CoffInputSection& right = *graph.units[groups[other].members[ordinal]];
                if (left.name != right.name || left.characteristics != right.characteristics || left.bssSize != right.bssSize || left.bytes != right.bytes)
                    return false;
                const auto sameTarget = [&](const CoffInputReloc& leftRelocation, const CoffInputReloc& rightRelocation) {
                    return leftRelocation.offset == rightRelocation.offset && leftRelocation.type == rightRelocation.type &&
                           targetOf(index, leftRelocation) == targetOf(other, rightRelocation);
                };
                if (!std::ranges::equal(left.relocs, right.relocs, sameTarget))
                    return false;
            }
            return true;
        };
        const auto fold = [&](const size_t index, const size_t canonical) {
            groups[index].canonical = canonical;
            for (size_t ordinal = 0; ordinal < groups[index].members.size(); ++ordinal)
            {
                CoffInputSection& section = *graph.units[groups[index].members[ordinal]];
                section.discarded         = true;
                section.foldedInto        = graph.units[groups[canonical].members[ordinal]];
            }
        };
        foldIdenticalContentGraph(readers, hash, equal, fold);
    }

    void reduceCoffComdats(std::vector<CoffObject>& objects, const LinkImage& image, const CoffLinkRoots& linkRoots)
    {
        if (std::ranges::none_of(objects, [](const CoffObject& object) { return std::ranges::any_of(object.sections, isRemovableCoffComdat); }))
            return;

        CoffSectionGraph graph(objects, linkRoots);
        discardUnreachableCoffComdats(graph, image, linkRoots);
        foldIdenticalCoffFunctions(graph, objects, image, linkRoots);
    }
}

bool mergeCoffObjectsIntoImage(LinkImage& outImage, Diagnostic& outDiag, std::vector<CoffObject>&& objects, const CoffLinkRoots* roots)
{
    struct CoffSectionPlacement
    {
        uint32_t base        = 0;
        uint32_t mergedIndex = std::numeric_limits<uint32_t>::max();
    };

    struct Contribution
    {
        CoffInputSection*     section;
        CoffSectionPlacement* placement;
        std::string_view      name;
        std::string_view      suffix;
        bool                  grouped;
    };

    std::unordered_map<Utf8, uint32_t> sectionByName; // name -> outImage.sections index

    // Input object names outlive the merge. Copy existing image names before
    // appending symbols, since growth can move their original storage.
    StringMap<bool>   definedNames;
    std::vector<Utf8> presentNames;
    const auto        defineName = [&](const std::string_view name) {
        return definedNames.try_emplace(name, Math::hash(name), true).second;
    };

    // Seed with any sections already present (typically none).
    for (uint32_t i = 0; i < outImage.sections.size(); ++i)
        sectionByName[outImage.sections[i].name] = i;

    presentNames.reserve(outImage.symbols.size());
    for (const LinkSymbol& symbol : outImage.symbols)
        defineName(presentNames.emplace_back(symbol.name).view());

    discardDuplicateCoffComdats(objects);
    if (roots)
        reduceCoffComdats(objects, outImage, *roots);
    std::vector<std::vector<CoffSectionPlacement>> objectPlacements(objects.size());
    std::vector<Contribution>                      contributions;
    bool                                           hasGroupedSections = false;
    for (size_t index = 0; index < objects.size(); ++index)
    {
        CoffObject& object     = objects[index];
        auto&       placements = objectPlacements[index];
        placements.resize(object.sections.size());

        for (size_t s = 0; s < object.sections.size(); ++s)
        {
            CoffInputSection& section = object.sections[s];

            const std::string_view name = section.name.view();
            if (section.discarded || omitCoffSection(section))
                continue;

            const size_t           separator = name.find('$');
            const std::string_view suffix    = separator == std::string_view::npos ? std::string_view{} : name.substr(separator + 1);
            hasGroupedSections |= separator != std::string_view::npos;
            contributions.push_back({&section, &placements[s], name.substr(0, separator), suffix, separator != std::string_view::npos});
        }
    }

    // Unadorned sections precede grouped sections, including an empty dollar
    // suffix. This puts the CRT's .tls start ahead of the .tls$ data.
    if (hasGroupedSections)
        std::ranges::stable_sort(contributions, {}, [](const Contribution& section) { return std::pair(section.grouped, section.suffix); });
    for (const Contribution& contribution : contributions)
    {
        CoffInputSection& section = *contribution.section;
        const Utf8        name(contribution.name);
        uint32_t          mergedIdx = 0;
        const auto        it        = sectionByName.find(name);
        if (it == sectionByName.end())
        {
            LinkSection merged;
            merged.name  = name;
            merged.align = 1;
            mergedIdx    = static_cast<uint32_t>(outImage.sections.size());
            outImage.sections.push_back(std::move(merged));
            sectionByName.emplace(name, mergedIdx);
        }
        else
        {
            mergedIdx = it->second;
        }

        LinkSection&   merged = outImage.sections[mergedIdx];
        const uint32_t align  = coffSectionAlignmentFromCharacteristics(section.characteristics);
        merged.align          = std::max(merged.align, align);
        merged.flags.add(linkSectionFlagsFromCoffCharacteristics(section.characteristics));

        uint32_t base = 0;
        if (section.isBss)
        {
            merged.bssSize = Math::alignUpU32(merged.bssSize, align);
            base           = merged.bssSize;
            merged.bssSize += section.bssSize;
            merged.flags.add(LinkSectionFlagsE::Uninit);
        }
        else
        {
            base = Math::alignUpU32(static_cast<uint32_t>(merged.bytes.size()), align);
            if (merged.bytes.empty())
            {
                merged.bytes = std::move(section.bytes);
            }
            else
            {
                merged.bytes.resize(base, std::byte{0});
                merged.bytes.insert(merged.bytes.end(), section.bytes.begin(), section.bytes.end());
                section.bytes = ByteArray{};
            }
        }

        *contribution.placement = {.base = base, .mergedIndex = mergedIdx};

        for (CoffInputReloc& reloc : section.relocs)
        {
            LinkRelocKind kind;
            if (!linkRelocKindFromCoffType(kind, reloc.type))
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_unsupported_reloc);
                outDiag.addArgument(Diagnostic::ARG_VALUE, std::to_string(reloc.type));
                outDiag.addArgument(Diagnostic::ARG_TARGET, section.name);
                return false;
            }

            LinkReloc out;
#if SWC_DEBUG_MODE
            out.sectionIndex = mergedIdx;
#endif
            out.offset     = base + reloc.offset;
            out.symbolName = std::move(reloc.symbolName);
            out.kind       = kind;
            // REL32_1 through REL32_5 measure from after the trailing instruction bytes.
            if (kind == LinkRelocKind::Rel32)
                out.addend = PE::REL_AMD64_REL32 - reloc.type;
            merged.relocs.push_back(std::move(out));
        }

        // These records are consumed; only definition names must survive the whole merge.
        std::vector<CoffInputReloc>().swap(section.relocs);
    }

    // The names of a folded section move to the copy that stands for it.
    std::unordered_map<const CoffInputSection*, const CoffSectionPlacement*> placementBySection;
    if (std::ranges::any_of(objects, [](const CoffObject& object) { return std::ranges::any_of(object.sections, [](const CoffInputSection& section) { return section.foldedInto != nullptr; }); }))
        for (const Contribution& contribution : contributions)
            placementBySection.emplace(contribution.section, contribution.placement);
    for (size_t index = 0; index < objects.size() && !placementBySection.empty(); ++index)
    {
        for (size_t s = 0; s < objects[index].sections.size(); ++s)
        {
            const CoffInputSection* survivor = objects[index].sections[s].foldedInto;
            if (!survivor)
                continue;
            while (survivor->foldedInto)
                survivor = survivor->foldedInto;
            objectPlacements[index][s] = *placementBySection.at(survivor);
        }
    }

    for (size_t index = 0; index < objects.size(); ++index)
    {
        const auto& placements = objectPlacements[index];
        for (const CoffInputSymbol& symbol : objects[index].definedSymbols)
        {
            if (symbol.sectionIndex >= placements.size() || placements[symbol.sectionIndex].mergedIndex == std::numeric_limits<uint32_t>::max())
                continue; // defined in a dropped section
            if (!defineName(symbol.name.view()))
                continue; // first definition wins

            const CoffSectionPlacement& placement = placements[symbol.sectionIndex];
            LinkSymbol                  out;
            out.name         = symbol.name;
            out.sectionIndex = placement.mergedIndex;
            out.value        = placement.base + symbol.value;
            outImage.symbols.push_back(std::move(out));
        }
    }

    return true;
}

SWC_END_NAMESPACE();
