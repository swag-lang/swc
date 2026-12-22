#include "pch.h"
#include "Backend/Linker/Format.COFF.h"

#if SWC_HAS_UNITTEST

#include "Backend/Linker/Archive.COFF.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Support/Os/Os.h"
#include "Support/Report/Diagnostic.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr size_t TEXT_HEADER = sizeof(PE::FileHeader);
    constexpr size_t TEXT_DATA   = TEXT_HEADER + 2 * sizeof(PE::SectionHeader);
    constexpr size_t RELOC_DATA  = TEXT_DATA + 4;

    template<typename T>
    void writeRecord(ByteArray& bytes, const size_t offset, const T& record)
    {
        static_assert(std::is_trivially_copyable_v<T>);
        std::memcpy(bytes.data() + offset, &record, sizeof(record));
    }

    ByteArray makeCoffReaderObject(const bool overflow)
    {
        const size_t relocData  = RELOC_DATA + (overflow ? sizeof(PE::Relocation) : 0);
        const size_t symbolData = relocData + 2 * sizeof(PE::Relocation);
        ByteArray    bytes(symbolData + 5 * sizeof(PE::Symbol));

        PE::FileHeader file{};
        file.Machine              = PE::FILE_MACHINE_AMD64;
        file.NumberOfSections     = 2;
        file.PointerToSymbolTable = static_cast<uint32_t>(symbolData);
        file.NumberOfSymbols      = 5;
        writeRecord(bytes, 0, file);

        PE::SectionHeader text{};
        std::memcpy(text.Name, ".text", 5);
        text.SizeOfRawData        = 4;
        text.PointerToRawData     = TEXT_DATA;
        text.PointerToRelocations = RELOC_DATA;
        text.NumberOfRelocations  = overflow ? 0xFFFF : 2;
        text.Characteristics      = PE::SCN_CNT_CODE | PE::SCN_MEM_EXECUTE | PE::SCN_MEM_READ;
        if (overflow)
            text.Characteristics |= PE::SCN_LNK_NRELOC_OVFL;
        writeRecord(bytes, TEXT_HEADER, text);
        bytes.writeLe32(TEXT_DATA, 0x12345678);

        PE::SectionHeader bss{};
        std::memcpy(bss.Name, ".bss", 4);
        bss.SizeOfRawData   = 64;
        bss.Characteristics = PE::SCN_CNT_UNINITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_WRITE;
        writeRecord(bytes, TEXT_HEADER + sizeof(text), bss);

        PE::Relocation reloc{};
        if (overflow)
        {
            reloc.RelocCount = 3; // Includes the count record itself.
            writeRecord(bytes, RELOC_DATA, reloc);
        }
        reloc.VirtualAddress   = 1;
        reloc.SymbolTableIndex = 3;
        reloc.Type             = PE::REL_AMD64_REL32;
        writeRecord(bytes, relocData, reloc);
        reloc.SymbolTableIndex = 0;
        writeRecord(bytes, relocData + sizeof(reloc), reloc);

        PE::Symbol symbol{};
        symbol.N.Name.Long        = 4;
        symbol.SectionNumber      = 1;
        symbol.Value              = 1;
        symbol.StorageClass       = PE::SYM_CLASS_EXTERNAL;
        symbol.NumberOfAuxSymbols = 1;
        writeRecord(bytes, symbolData, symbol);
        // Record 1 is an auxiliary record; it must not become a definition.
        symbol = {};
        std::memcpy(symbol.N.ShortName, "aux", 3);
        symbol.SectionNumber = 1;
        writeRecord(bytes, symbolData + sizeof(symbol), symbol);
        symbol = {};
        std::memcpy(symbol.N.ShortName, "bss", 3);
        symbol.SectionNumber = 2;
        symbol.Value         = 3;
        symbol.StorageClass  = PE::SYM_CLASS_EXTERNAL;
        writeRecord(bytes, symbolData + 2 * sizeof(symbol), symbol);
        symbol = {};
        std::memcpy(symbol.N.ShortName, "external", 8);
        symbol.StorageClass = PE::SYM_CLASS_EXTERNAL;
        writeRecord(bytes, symbolData + 3 * sizeof(symbol), symbol);
        symbol = {};
        std::memcpy(symbol.N.ShortName, "local", 5);
        symbol.SectionNumber = 1;
        symbol.StorageClass  = PE::SYM_CLASS_STATIC;
        writeRecord(bytes, symbolData + 4 * sizeof(symbol), symbol);

        constexpr std::string_view longName = "defined_function_name";
        bytes.appendLe32(static_cast<uint32_t>(4 + longName.size() + 1));
        bytes.appendCString(longName);
        return bytes;
    }

    bool rejectsCoffObject(const ByteArray& bytes, const DiagnosticId expected)
    {
        CoffObject                   object;
        std::vector<CoffInputSymbol> symbols;
        Diagnostic                   fullDiag;
        Diagnostic                   symbolsDiag;
        if (readCoffObject(object, fullDiag, bytes) || readCoffDefinedSymbols(symbols, symbolsDiag, bytes.span()))
            return false;
        return !fullDiag.elements().empty() && !symbolsDiag.elements().empty() &&
               fullDiag.elements().front()->id() == expected && symbolsDiag.elements().front()->id() == expected;
    }
}

SWC_TEST_BEGIN(CoffReader_DefinedSymbolsPreserveObjectSemantics)
{
    for (const bool overflow : {false, true})
    {
        ByteArray                    bytes = makeCoffReaderObject(overflow);
        CoffObject                   object;
        std::vector<CoffInputSymbol> symbols(1); // Reading replaces previous output.
        Diagnostic                   diag;
        if (!readCoffObject(object, diag, bytes) || !readCoffDefinedSymbols(symbols, diag, bytes.span()))
            return Result::Error;
        std::ranges::fill(bytes, std::byte{0xCC});
        bytes = ByteArray{};

        if (symbols.size() != 3 || object.definedSymbols.size() != symbols.size() || object.sections.size() != 2)
            return Result::Error;
        if (symbols[0].name != "defined_function_name" || symbols[0].sectionIndex != 0 || symbols[0].value != 1 ||
            symbols[1].name != "bss" || symbols[1].sectionIndex != 1 || symbols[1].value != 3 ||
            symbols[2].name != "local" || symbols[2].sectionIndex != 0 || symbols[2].value != 0)
            return Result::Error;
        for (size_t i = 0; i < symbols.size(); ++i)
        {
            if (symbols[i].name != object.definedSymbols[i].name || symbols[i].sectionIndex != object.definedSymbols[i].sectionIndex || symbols[i].value != object.definedSymbols[i].value)
                return Result::Error;
        }
        const CoffInputSection& text = object.sections[0];
        const CoffInputSection& bss  = object.sections[1];
        if (text.name != ".text" || text.isBss || text.bytes.size() != 4 || text.bytes.readLe32(0) != 0x12345678 || text.relocs.size() != 2 ||
            text.relocs[0].symbolName != "external" || text.relocs[1].symbolName != "defined_function_name" ||
            text.relocs[0].offset != 1 || text.relocs[0].type != PE::REL_AMD64_REL32 ||
            bss.name != ".bss" || !bss.isBss || bss.bssSize != 64 || !bss.bytes.empty() || !bss.relocs.empty())
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_MergesRelativeRelocationsWithTrailingBytes)
{
    for (uint16_t type = PE::REL_AMD64_REL32; type <= PE::REL_AMD64_REL32_5; ++type)
    {
        ByteArray bytes = makeCoffReaderObject(false);
        bytes.writeLe16(RELOC_DATA + offsetof(PE::Relocation, Type), type);
        std::vector<CoffObject> objects(1);
        Diagnostic              diag;
        LinkImage               image;
        if (!readCoffObject(objects.front(), diag, bytes) || !mergeCoffObjectsIntoImage(image, diag, std::move(objects)))
            return Result::Error;
        const LinkReloc& reloc = image.sections.front().relocs.front();
        if (reloc.kind != LinkRelocKind::Rel32 || reloc.addend != PE::REL_AMD64_REL32 - type ||
            reloc.offset != 1 || reloc.symbolName != "external" || image.sections.front().bytes.readLe32(0) != 0x12345678)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_MergesGroupedSectionsInSuffixOrder)
{
    const std::array        names{".text$mn", ".text$", ".text", ".text$a", ".text$mn"};
    std::vector<CoffObject> objects(names.size());
    for (size_t index = 0; index < names.size(); ++index)
    {
        CoffInputSection& section = objects[index].sections.emplace_back();
        section.name              = names[index];
        section.characteristics   = PE::SCN_CNT_CODE | PE::SCN_MEM_EXECUTE | PE::SCN_MEM_READ;
        section.bytes.pushBack(static_cast<std::byte>(index));
        objects[index].definedSymbols.push_back({.name = std::format("code_{}", index)});
    }

    LinkImage  image;
    Diagnostic diag;
    if (!mergeCoffObjectsIntoImage(image, diag, std::move(objects)) || image.sections.size() != 1 || image.symbols.size() != names.size())
        return Result::Error;
    const LinkSection&   text = image.sections.front();
    constexpr std::array expected{std::byte{2}, std::byte{1}, std::byte{3}, std::byte{0}, std::byte{4}};
    if (text.name != ".text" || !std::ranges::equal(text.bytes, expected))
        return Result::Error;
    for (size_t offset = 0; offset < expected.size(); ++offset)
        if (image.symbols[std::to_integer<size_t>(expected[offset])].value != offset)
            return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_DiscardsDuplicateComdatsWithTheirAssociativeSections)
{
    for (const bool retainLocalReference : {false, true})
    {
        std::vector<CoffObject> objects(2);
        for (size_t index = 0; index < objects.size(); ++index)
        {
            CoffObject& object = objects[index];
            object.sections.resize(3);

            CoffInputSection& text = object.sections[0];
            text.name              = ".text$mn";
            text.characteristics   = PE::SCN_LNK_COMDAT | PE::SCN_CNT_CODE | PE::SCN_MEM_EXECUTE | PE::SCN_MEM_READ;
            text.comdatSelection   = PE::COMDAT_SELECT_ANY;
            text.bytes.appendLe32(static_cast<uint32_t>(100 + index));
            object.definedSymbols.push_back({.name = "template_function"});

            CoffInputSection& unwind = object.sections[1];
            unwind.name              = ".xdata";
            unwind.characteristics   = PE::SCN_LNK_COMDAT | PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ;
            unwind.comdatSelection   = PE::COMDAT_ASSOCIATIVE;
            unwind.comdatParent      = 1;
            unwind.bytes.appendLe32(static_cast<uint32_t>(200 + index));
            const Utf8 unwindSymbol = std::format("unwind_{}", index);
            object.definedSymbols.push_back({.name = unwindSymbol, .sectionIndex = 1, .local = true});

            CoffInputSection& data = object.sections[2];
            data.name              = ".rdata";
            data.characteristics   = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ;
            data.bytes.appendLe32(0);
            data.relocs.push_back({.type = PE::REL_AMD64_ADDR32NB, .symbolName = retainLocalReference && index == 1 ? unwindSymbol : Utf8("template_function")});
        }

        LinkImage  image;
        Diagnostic diag;
        if (!mergeCoffObjectsIntoImage(image, diag, std::move(objects)))
            return Result::Error;
        const auto text   = std::ranges::find(image.sections, ".text", &LinkSection::name);
        const auto unwind = std::ranges::find(image.sections, ".xdata", &LinkSection::name);
        const auto data   = std::ranges::find(image.sections, ".rdata", &LinkSection::name);
        const auto symbol = std::ranges::find(image.symbols, "template_function", &LinkSymbol::name);
        if (text == image.sections.end() || unwind == image.sections.end() || data == image.sections.end() ||
            symbol == image.symbols.end() || symbol->value != 0 || data->relocs.size() != 2)
            return Result::Error;
        const size_t retained = retainLocalReference ? 8 : 4;
        if (text->bytes.size() != retained || unwind->bytes.size() != retained ||
            text->bytes.readLe32(0) != 100 || unwind->bytes.readLe32(0) != 200)
            return Result::Error;
        if (retainLocalReference && (text->bytes.readLe32(4) != 101 || unwind->bytes.readLe32(4) != 201))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_LeavesOutUnreachableComdats)
{
    constexpr uint32_t CODE = PE::SCN_CNT_CODE | PE::SCN_MEM_EXECUTE | PE::SCN_MEM_READ;
    constexpr uint32_t DATA = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ;
    struct Input
    {
        const char* name;
        const char* section;
        uint32_t    characteristics;
        uint8_t     selection;
        uint32_t    parent;
        const char* target;
        bool        kept;
    };
    constexpr Input inputs[] = {
        {"root", ".text$mn", CODE, 0, 0, "called", true},
        {"called", ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, "constant", true},
        {"called_unwind", ".xdata", DATA, PE::COMDAT_ASSOCIATIVE, 2, "handler", true},
        {"handler", ".text$mn", CODE, PE::COMDAT_NO_DUPLICATES, 0, nullptr, true},
        {"constant", ".rdata", DATA, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
        {"unused", ".text$mn", CODE, PE::COMDAT_NO_DUPLICATES, 0, "unused_constant", false},
        {"unused_unwind", ".xdata", DATA, PE::COMDAT_ASSOCIATIVE, 6, nullptr, false},
        {"unused_constant", ".rdata", DATA, PE::COMDAT_SELECT_ANY, 0, "unused", false},
        {"state", ".data", DATA | PE::SCN_MEM_WRITE, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
        {"initializer", ".CRT$XCU", DATA, PE::COMDAT_SELECT_ANY, 0, "initialize", true},
        {"initialize", ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
        {"forced", ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
        {"survivor", ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
        {"exported", ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
        {"image_target", ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, nullptr, true},
    };

    for (const bool prune : {false, true})
    {
        std::vector<CoffObject> objects(1);
        for (const Input& input : inputs)
        {
            CoffInputSection section;
            section.name            = input.section;
            section.characteristics = input.characteristics | (input.selection ? PE::SCN_LNK_COMDAT : 0);
            section.comdatSelection = input.selection;
            section.comdatParent    = input.parent;
            section.bytes.appendLe32(0);
            if (input.target)
                section.relocs.push_back({.type = PE::REL_AMD64_ADDR32NB, .symbolName = input.target});
            objects[0].definedSymbols.push_back({.name = input.name, .sectionIndex = static_cast<uint32_t>(objects[0].sections.size())});
            objects[0].sections.push_back(std::move(section));
        }

        LinkImage image;
        image.exports.push_back({.name = "public", .symbolName = "exported"});
        LinkSection own;
        own.name = ".own";
        own.bytes.resize(8, std::byte{0});
        own.relocs.push_back({.offset = 0, .kind = LinkRelocKind::Rva32, .symbolName = "image_target"});
        own.relocs.push_back({.offset = 4, .kind = LinkRelocKind::Rva32, .symbolName = "folded"});
        image.sections.push_back(std::move(own));

        const std::vector<Utf8>              forced = {"forced"};
        const std::unordered_map<Utf8, Utf8> aliases{{"folded", "survivor"}};
        const CoffLinkRoots                  roots{.forcedSymbols = forced, .aliases = &aliases};
        Diagnostic                           diag;
        if (!mergeCoffObjectsIntoImage(image, diag, std::move(objects), prune ? &roots : nullptr))
            return Result::Error;
        for (const Input& input : inputs)
            if (std::ranges::contains(image.symbols, Utf8(input.name), &LinkSymbol::name) != (input.kept || !prune))
                return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_FoldsIdenticalUnobservedFunctions)
{
    constexpr uint32_t CODE = PE::SCN_CNT_CODE | PE::SCN_MEM_EXECUTE | PE::SCN_MEM_READ;
    constexpr uint32_t DATA = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ;

    std::vector<CoffObject> objects(1);
    CoffObject&             object = objects[0];
    const auto              add    = [&](const char* name, const char* section, const uint32_t characteristics, const uint8_t selection, const uint32_t parent, const std::initializer_list<uint8_t> bytes) -> CoffInputSection& {
        object.definedSymbols.push_back({.name = name, .sectionIndex = static_cast<uint32_t>(object.sections.size())});
        CoffInputSection& result = object.sections.emplace_back();
        result.name              = section;
        result.characteristics   = characteristics | (selection ? PE::SCN_LNK_COMDAT : 0);
        result.comdatSelection   = selection;
        result.comdatParent      = parent;
        for (const uint8_t value : bytes)
            result.bytes.pushBack(std::byte{value});
        return result;
    };
    // A jump to 'target', with an unwind record that names the function and carries 'unwind'.
    const auto addFunction = [&](const char* name, const char* target, const uint8_t unwind) {
        add(name, ".text$mn", CODE, PE::COMDAT_SELECT_ANY, 0, {0xE9, 0, 0, 0, 0}).relocs.push_back({.offset = 1, .type = PE::REL_AMD64_REL32, .symbolName = target});
        const auto parent = static_cast<uint32_t>(object.sections.size());
        const Utf8 record = std::format("{}_unwind", name);
        add(record.c_str(), ".xdata", DATA, PE::COMDAT_ASSOCIATIVE, parent, {unwind, 0, 0, 0}).relocs.push_back({.type = PE::REL_AMD64_ADDR32NB, .symbolName = name});
    };

    add("root", ".text$mn", CODE, 0, 0, {});
    const auto rootCall = [&](const char* target) {
        CoffInputSection& caller = object.sections[0];
        caller.bytes.pushBack(std::byte{0xE8});
        caller.relocs.push_back({.offset = static_cast<uint32_t>(caller.bytes.size()), .type = PE::REL_AMD64_REL32, .symbolName = target});
        caller.bytes.appendLe32(0);
    };
    addFunction("leaf_a", "external", 1);
    addFunction("leaf_b", "external", 1);        // the same function
    addFunction("caller_a", "leaf_a", 1);
    addFunction("caller_b", "leaf_b", 1);        // the same once its callee folds
    addFunction("other_target", "root", 1);      // another callee
    addFunction("other_unwind", "external", 2);  // another unwind record
    addFunction("observed_a", "external", 1);    // its address is stored
    addFunction("observed_b", "external", 1);    // its address is computed
    addFunction("virtual_a", "external", 3);
    addFunction("virtual_b", "external", 3);     // both only fill virtual tables
    addFunction("recursive_a", "recursive_a", 1);
    addFunction("recursive_b", "recursive_b", 1);
    for (const char* target : {"leaf_a", "leaf_b", "caller_a", "caller_b", "other_target", "other_unwind", "observed_a", "observed_b", "recursive_a", "recursive_b"})
        rootCall(target);
    CoffInputSection& table = add("table", ".rdata", DATA, 0, 0, {0, 0, 0, 0, 0, 0, 0, 0});
    table.relocs.push_back({.type = PE::REL_AMD64_ADDR64, .symbolName = "observed_a"});
    CoffInputSection& virtualTable = add("??_7Shape@@6B@", ".rdata", DATA, 0, 0, {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0});
    virtualTable.relocs.push_back({.offset = 0, .type = PE::REL_AMD64_ADDR64, .symbolName = "virtual_a"});
    virtualTable.relocs.push_back({.offset = 8, .type = PE::REL_AMD64_ADDR64, .symbolName = "virtual_b"});
    // lea rax, [rip + observed_b]
    CoffInputSection& reader = add("reader", ".text$mn", CODE, 0, 0, {0x48, 0x8D, 0x05, 0, 0, 0, 0});
    reader.relocs.push_back({.offset = 3, .type = PE::REL_AMD64_REL32, .symbolName = "observed_b"});

    LinkImage           image;
    const CoffLinkRoots roots;
    Diagnostic          diag;
    if (!mergeCoffObjectsIntoImage(image, diag, std::move(objects), &roots))
        return Result::Error;
    const auto same = [&](const char* left, const char* right) {
        const auto first  = std::ranges::find(image.symbols, Utf8(left), &LinkSymbol::name);
        const auto second = std::ranges::find(image.symbols, Utf8(right), &LinkSymbol::name);
        return first != image.symbols.end() && second != image.symbols.end() && first->sectionIndex == second->sectionIndex && first->value == second->value;
    };
    if (!same("leaf_a", "leaf_b") || !same("leaf_a_unwind", "leaf_b_unwind") || !same("caller_a", "caller_b") ||
        !same("virtual_a", "virtual_b") || !same("recursive_a", "recursive_b"))
        return Result::Error;
    if (same("observed_a", "observed_b") || same("leaf_a", "other_unwind") || same("leaf_a", "other_target") || same("leaf_a", "caller_a"))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_ReadsWeakExternalFallbacks)
{
    for (const uint32_t mode : {PE::WEAK_SEARCH_NOLIBRARY, PE::WEAK_SEARCH_LIBRARY, PE::WEAK_SEARCH_ALIAS})
    {
        ByteArray    bytes   = makeCoffReaderObject(false);
        const size_t symbols = bytes.readLe32(offsetof(PE::FileHeader, PointerToSymbolTable));
        PE::Symbol   weak{};
        std::memcpy(weak.N.ShortName, "external", 8);
        weak.StorageClass       = PE::SYM_CLASS_WEAK_EXTERNAL;
        weak.NumberOfAuxSymbols = 1;
        writeRecord(bytes, symbols + 3 * sizeof(PE::Symbol), weak);
        const PE::WeakExternalAux aux{.TagIndex = 0, .Characteristics = mode};
        writeRecord(bytes, symbols + 4 * sizeof(PE::Symbol), aux);

        CoffObject object;
        Diagnostic diag;
        if (!readCoffObject(object, diag, bytes) || object.weakExternals.size() != 1)
            return Result::Error;
        const CoffWeakExternal& external = object.weakExternals.front();
        if (external.name != "external" || external.fallback != "defined_function_name" ||
            external.searchLibrary != (mode == PE::WEAK_SEARCH_LIBRARY) ||
            object.sections.front().relocs.front().symbolName != external.name)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_SeparatesLocalSymbolsWithTheSameName)
{
    ByteArray    bytes   = makeCoffReaderObject(false);
    const size_t symbols = bytes.readLe32(offsetof(PE::FileHeader, PointerToSymbolTable));
    PE::Symbol   local{};
    std::memcpy(local.N.ShortName, "local", 5);
    local.SectionNumber = 1;
    local.StorageClass  = PE::SYM_CLASS_LABEL;
    writeRecord(bytes, symbols + 3 * sizeof(PE::Symbol), local);
    bytes.writeLe32(RELOC_DATA + sizeof(PE::Relocation) + offsetof(PE::Relocation, SymbolTableIndex), 4);

    CoffObject object;
    Diagnostic diag;
    if (!readCoffObject(object, diag, bytes.span(), "archive_member_"))
        return Result::Error;
    const auto& relocs = object.sections.front().relocs;
    if (relocs[0].symbolName != "archive_member_3" || relocs[1].symbolName != "archive_member_4")
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_ReadsSymbolDirectives)
{
    ByteArray                  bytes = makeCoffReaderObject(false);
    constexpr std::string_view options{" /DEFAULTLIB:ignored \"/ALTERNATENAME:external=local\" /INCLUDE:initializer\n"};
    PE::SectionHeader          section{};
    std::memcpy(section.Name, ".drectve", PE::SIZEOF_SHORT_NAME);
    section.PointerToRawData = static_cast<uint32_t>(bytes.size());
    section.SizeOfRawData    = static_cast<uint32_t>(options.size());
    section.Characteristics  = PE::SCN_LNK_INFO | PE::SCN_LNK_REMOVE;
    writeRecord(bytes, TEXT_HEADER + sizeof(section), section);
    bytes.append(options);

    CoffObject object;
    Diagnostic diag;
    if (!readCoffObject(object, diag, bytes) || object.weakExternals.size() != 1)
        return Result::Error;
    const CoffWeakExternal& alternate = object.weakExternals.front();
    if (alternate.name != "external" || alternate.fallback != "local" || !alternate.searchLibrary)
        return Result::Error;
    if (object.forcedSymbols.size() != 1 || object.forcedSymbols.front() != "initializer")
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_ReadsLongSectionNames)
{
    ByteArray bytes = makeCoffReaderObject(false);
    std::memset(bytes.data() + TEXT_HEADER, 0, PE::SIZEOF_SHORT_NAME);
    std::memcpy(bytes.data() + TEXT_HEADER, "/4", 2);

    CoffObject object;
    Diagnostic diag;
    if (!readCoffObject(object, diag, bytes) || object.sections.front().name != "defined_function_name")
        return Result::Error;

    std::memcpy(bytes.data() + TEXT_HEADER, "/9999999", PE::SIZEOF_SHORT_NAME);
    if (readCoffObject(object, diag, bytes))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_FunctionObjectsRequireLocalRelocations)
{
    constexpr std::string_view function = "defined_function_name";
    for (const bool overflow : {false, true})
    {
        ByteArray bytes = makeCoffReaderObject(overflow);
        if (isSelfContainedCoffObject(bytes.span(), function))
            return Result::Error;

        const size_t reloc = RELOC_DATA + (overflow ? sizeof(PE::Relocation) : 0);
        bytes.writeLe32(reloc + offsetof(PE::Relocation, SymbolTableIndex), 4);
        if (!isSelfContainedCoffObject(bytes.span(), function) || isSelfContainedCoffObject(bytes.span(), "missing"))
            return Result::Error;

        // The apparent symbol in an auxiliary record does not define a target.
        bytes.writeLe32(reloc + offsetof(PE::Relocation, SymbolTableIndex), 1);
        if (isSelfContainedCoffObject(bytes.span(), function))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_SymbolViewsPreserveClassificationAndBounds)
{
    const ByteArray valid     = makeCoffReaderObject(false);
    const size_t    symbolsAt = valid.readLe32(offsetof(PE::FileHeader, PointerToSymbolTable));
    for (const int16_t sectionNumber : std::array<int16_t, 5>{-2, -1, 0, 3, 0x7FFF})
    {
        ByteArray bytes = valid;
        bytes.writeLe16(symbolsAt + offsetof(PE::Symbol, SectionNumber), static_cast<uint16_t>(sectionNumber));
        // An undefined record can reference the same long name as a non-section definition.
        bytes.writeLe32(symbolsAt + 3 * sizeof(PE::Symbol), 0);
        bytes.writeLe32(symbolsAt + 3 * sizeof(PE::Symbol) + 4, 4);
        CoffObject                   object;
        std::vector<CoffInputSymbol> symbols;
        Diagnostic                   diag;
        if (!readCoffObject(object, diag, bytes) || !readCoffDefinedSymbols(symbols, diag, bytes.span()))
            return Result::Error;
        std::ranges::fill(bytes, std::byte{0xCC});
        if (object.definedSymbols.size() != 2 || symbols.size() != 2 || symbols[0].name != "bss" || symbols[1].name != "local" ||
            object.sections[0].relocs[0].symbolName != "defined_function_name" || object.sections[0].relocs[1].symbolName != "defined_function_name")
            return Result::Error;
    }

    // Keep the reader's bounded handling of missing and unterminated long names.
    for (const bool missingName : {false, true})
    {
        ByteArray bytes = valid;
        if (missingName)
            bytes.writeLe32(symbolsAt + 4, static_cast<uint32_t>(bytes.size()));
        else
            bytes.resize(bytes.size() - 1);
        CoffObject                   object;
        std::vector<CoffInputSymbol> symbols;
        Diagnostic                   diag;
        if (!readCoffObject(object, diag, bytes) || !readCoffDefinedSymbols(symbols, diag, bytes.span()))
            return Result::Error;
        const size_t expectedCount = missingName ? 2 : 3;
        if (object.definedSymbols.size() != expectedCount || symbols.size() != expectedCount)
            return Result::Error;
        if (missingName)
        {
            if (!object.sections[0].relocs[1].symbolName.empty() || symbols[0].name != "bss")
                return Result::Error;
        }
        else if (object.sections[0].relocs[1].symbolName != "defined_function_name" || symbols[0].name != "defined_function_name")
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_DefinedSymbolsValidateDiscardedData)
{
    const ByteArray valid = makeCoffReaderObject(false);
    ByteArray       bytes(sizeof(PE::FileHeader) - 1);
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_truncated_header))
        return Result::Error;
    bytes = valid;
    bytes.writeLe16(offsetof(PE::FileHeader, Machine), PE::FILE_MACHINE_I386);
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_unsupported_machine))
        return Result::Error;
    bytes = valid;
    bytes.writeLe32(offsetof(PE::FileHeader, PointerToSymbolTable), static_cast<uint32_t>(bytes.size()));
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_truncated_symbols))
        return Result::Error;
    bytes = valid;
    bytes.writeLe16(offsetof(PE::FileHeader, SizeOfOptionalHeader), 0xFFFF);
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_truncated_section))
        return Result::Error;
    bytes = valid;
    bytes.writeLe32(TEXT_HEADER + offsetof(PE::SectionHeader, PointerToRawData), static_cast<uint32_t>(bytes.size() - 1));
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_section_out_of_bounds))
        return Result::Error;
    bytes.writeLe32(TEXT_HEADER + offsetof(PE::SectionHeader, PointerToRawData), 0xFFFFFFF0);
    bytes.writeLe32(TEXT_HEADER + offsetof(PE::SectionHeader, SizeOfRawData), 0x40);
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_section_out_of_bounds))
        return Result::Error;
    bytes = valid;
    bytes.writeLe32(TEXT_HEADER + offsetof(PE::SectionHeader, PointerToRelocations), static_cast<uint32_t>(bytes.size() - 1));
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_truncated_relocs))
        return Result::Error;
    bytes = valid;
    bytes.writeLe32(RELOC_DATA + offsetof(PE::Relocation, SymbolTableIndex), 5);
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_reloc_symbol_out_of_range))
        return Result::Error;
    bytes = makeCoffReaderObject(true);
    bytes.writeLe32(TEXT_HEADER + offsetof(PE::SectionHeader, PointerToRelocations), static_cast<uint32_t>(bytes.size() - 1));
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_truncated_reloc_overflow))
        return Result::Error;
    bytes                         = makeCoffReaderObject(true);
    const uint32_t overflowOffset = static_cast<uint32_t>(bytes.size() - sizeof(PE::Relocation));
    bytes.writeLe32(TEXT_HEADER + offsetof(PE::SectionHeader, PointerToRelocations), overflowOffset);
    bytes.writeLe32(overflowOffset, 2);
    if (!rejectsCoffObject(bytes, DiagnosticId::cmd_err_link_coff_truncated_relocs))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_ArchiveIndexesDefinitionsOnly)
{
    std::vector<LinkArchiveMember> members = {{.name = "symbols.obj", .bytes = makeCoffReaderObject(true)}};
    ByteArray                      bytes;
    Diagnostic                     diag;
    if (!buildCoffStaticArchive(bytes, diag, members))
        return Result::Error;
    Archive archive;
    if (!archive.load(diag, std::move(bytes)))
        return Result::Error;
    const uint32_t offset = archive.memberOffsetForSymbol("defined_function_name");
    if (!offset || archive.memberOffsetForSymbol("bss") != offset || archive.memberOffsetForSymbol("local") != offset || archive.memberOffsetForSymbol("external") ||
        !std::ranges::equal(archive.memberData(diag, offset), members[0].bytes))
        return Result::Error;
    members[0].bytes.writeLe32(RELOC_DATA + sizeof(PE::Relocation) + offsetof(PE::Relocation, SymbolTableIndex), 5);
    if (buildCoffStaticArchive(bytes, diag, members) || diag.elements().empty() || diag.elements().front()->id() != DiagnosticId::cmd_err_link_coff_reloc_symbol_out_of_range)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(CoffReader_MergeConsumesBuffersAndPreservesRebasedSymbols)
{
    const ByteArray         bytes = makeCoffReaderObject(false);
    std::vector<CoffObject> objects(1);
    Diagnostic              diag;
    LinkImage               image;
    if (!readCoffObject(objects[0], diag, bytes))
        return Result::Error;

    const std::byte* firstBytes = objects[0].sections[0].bytes.data();
    if (!mergeCoffObjectsIntoImage(image, diag, std::move(objects)))
        return Result::Error;
    if (image.sections.size() != 2 || image.sections[0].bytes.data() != firstBytes ||
        !objects[0].sections[0].bytes.empty() || !objects[0].sections[0].relocs.empty())
        return Result::Error;

    // Append an aligned object to a populated image. Duplicate definitions keep the first value.
    objects.clear();
    objects.resize(1);
    if (!readCoffObject(objects[0], diag, bytes))
        return Result::Error;
    objects[0].sections[0].characteristics |= PE::SCN_ALIGN_16BYTES;
    objects[0].definedSymbols.push_back({.name = "second_function_name", .sectionIndex = 0, .value = 2});
    if (!mergeCoffObjectsIntoImage(image, diag, std::move(objects)))
        return Result::Error;
    if (!objects[0].sections[0].bytes.empty() || !objects[0].sections[0].relocs.empty())
        return Result::Error;
    objects.clear();

    const LinkSection& text = image.sections[0];
    if (text.bytes.size() != 20 || text.align != 16 || text.bytes.readLe32(0) != 0x12345678 || text.bytes.readLe32(16) != 0x12345678)
        return Result::Error;
    for (size_t i = 4; i < 16; ++i)
    {
        if (text.bytes[i] != std::byte{0})
            return Result::Error;
    }
    if (text.relocs.size() != 4 || text.relocs[0].offset != 1 || text.relocs[2].offset != 17 ||
        text.relocs[2].symbolName != "external" || text.relocs[3].symbolName != "defined_function_name" ||
        text.relocs[2].kind != LinkRelocKind::Rel32 || image.sections[1].bssSize != 128)
        return Result::Error;
    if (image.symbols.size() != 4 || image.symbols[0].name != "defined_function_name" || image.symbols[0].value != 1 ||
        image.symbols[3].name != "second_function_name" || image.symbols[3].sectionIndex != 0 || image.symbols[3].value != 18)
        return Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
