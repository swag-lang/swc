#include "pch.h"
#include "Backend/Linker/Format.PE.h"

#if SWC_HAS_UNITTEST

#include "Backend/Debug/SymbolTable.h"
#include "Backend/Linker/ImageWriter.PE.h"
#include "Backend/Linker/Linker.PE.h"
#include "Backend/Linker/Linker.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Support/Math/Helpers.h"
#include "Support/Os/Os.h"
#include "Support/Report/Diagnostic.h"
#include "Unittest/Native/NativeTestBytes.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    uint16_t peSubsystem(const ByteArray& bytes)
    {
        if (!bytes.containsRange(0x3C, sizeof(uint32_t)))
            return 0;

        const uint32_t peOffset = bytes.readLe32(0x3C);
        if (!bytes.containsRange(peOffset, sizeof(uint32_t) + sizeof(PE::FileHeader) + sizeof(PE::OptionalHeader64)))
            return 0;
        if (bytes.readLe32(peOffset) != PE::NT_SIGNATURE)
            return 0;

        const size_t optionalOffset = peOffset + sizeof(uint32_t) + sizeof(PE::FileHeader);
        return bytes.readLe16(optionalOffset + offsetof(PE::OptionalHeader64, Subsystem));
    }

    struct PeSectionView
    {
        uint32_t virtualSize = 0;
        uint32_t rva         = 0;
        uint32_t rawSize     = 0;
        uint32_t rawOffset   = 0;
    };

    bool findPeSection(PeSectionView& outSection, const ByteArray& bytes, const std::string_view name)
    {
        outSection = {};
        if (!bytes.containsRange(0x3C, sizeof(uint32_t)))
            return false;

        const uint32_t peOffset         = bytes.readLe32(0x3C);
        const size_t   fileHeaderOffset = peOffset + sizeof(uint32_t);
        if (!bytes.containsRange(fileHeaderOffset, sizeof(PE::FileHeader)))
            return false;

        PE::FileHeader fileHeader;
        std::memcpy(&fileHeader, bytes.data() + fileHeaderOffset, sizeof(fileHeader));
        const size_t sectionTableOffset = fileHeaderOffset + sizeof(fileHeader) + fileHeader.SizeOfOptionalHeader;
        if (!bytes.containsRange(sectionTableOffset, static_cast<size_t>(fileHeader.NumberOfSections) * sizeof(PE::SectionHeader)))
            return false;

        for (uint32_t i = 0; i < fileHeader.NumberOfSections; ++i)
        {
            PE::SectionHeader header;
            std::memcpy(&header, bytes.data() + sectionTableOffset + static_cast<size_t>(i) * sizeof(header), sizeof(header));
            size_t nameLength = 0;
            while (nameLength < PE::SIZEOF_SHORT_NAME && header.Name[nameLength])
                ++nameLength;
            if (std::string_view{reinterpret_cast<const char*>(header.Name), nameLength} != name)
                continue;

            outSection.virtualSize = header.Misc.VirtualSize;
            outSection.rva         = header.VirtualAddress;
            outSection.rawSize     = header.SizeOfRawData;
            outSection.rawOffset   = header.PointerToRawData;
            return true;
        }

        return false;
    }

    ByteArray makeSingleImageIcon(const ByteArray& image)
    {
        ByteArray bytes;
        bytes.appendLe16(0);
        bytes.appendLe16(1);
        bytes.appendLe16(1);
        bytes.pushBack(std::byte{16});
        bytes.pushBack(std::byte{16});
        bytes.pushBack(std::byte{0});
        bytes.pushBack(std::byte{0});
        bytes.appendLe16(1);
        bytes.appendLe16(32);
        bytes.appendLe32(static_cast<uint32_t>(image.size()));
        bytes.appendLe32(22);
        bytes.append(image);
        return bytes;
    }
}

SWC_TEST_BEGIN(PeWriter_ImportTablesPreserveGroupedSlots)
{
    LinkSection textSection;
    textSection.name = ".text";
    textSection.bytes.pushBack(std::byte{0xC3});
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0, .value = 0});
    image.entrySymbol = "entry";
    // Interleave DLLs, normalize an omitted extension, and retain repeated names as separate slots.
    image.imports = {
        {.dll = "alpha", .importName = "Odd", .symbolName = "alpha_odd"},
        {.dll = "beta.dll", .symbolName = "beta_ordinal", .ordinal = 7, .byOrdinal = true},
        {.dll = "alpha.dll", .symbolName = "alpha_ordinal", .ordinal = 42, .byOrdinal = true},
        {.dll = "beta.dll", .importName = "Even", .symbolName = "beta_even"},
        {.dll = "alpha", .importName = "Odd", .symbolName = "alpha_alias"},
    };

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}))
        return Result::Error;
    PeSectionView idata;
    PeSectionView text;
    if (!findPeSection(idata, peBytes, ".idata") || !findPeSection(text, peBytes, ".text"))
        return Result::Error;

    // Three descriptors, then two ILTs and two IATs including their null terminators.
    ByteArray expected(172);
    expected.writeLe32(0, idata.rva + 60);
    expected.writeLe32(12, idata.rva + 192);
    expected.writeLe32(16, idata.rva + 116);
    expected.writeLe32(20, idata.rva + 92);
    expected.writeLe32(32, idata.rva + 202);
    expected.writeLe32(36, idata.rva + 148);
    for (const uint32_t offset : {60u, 116u})
    {
        expected.writeLe64(offset, idata.rva + 172);
        expected.writeLe64(offset + 8, 0x800000000000002Aull);
        expected.writeLe64(offset + 16, idata.rva + 178);
    }
    for (const uint32_t offset : {92u, 148u})
    {
        expected.writeLe64(offset, 0x8000000000000007ull);
        expected.writeLe64(offset + 8, idata.rva + 184);
    }
    for (const std::string_view name : {"Odd", "Odd", "Even"})
    {
        expected.appendLe16(0);
        expected.appendCString(name);
        if (expected.size() % 2)
            expected.pushBack(std::byte{0});
    }
    expected.appendCString("alpha.dll");
    expected.appendCString("beta.dll");
    expected.pushBack(std::byte{0});
    if (idata.virtualSize != expected.size() || !peBytes.containsRange(idata.rawOffset, expected.size()) ||
        std::memcmp(peBytes.data() + idata.rawOffset, expected.data(), expected.size()) != 0)
        return Result::Error;

    // Every aligned jump thunk must reference its own IAT slot, including both aliases.
    uint32_t textOffset = 16;
    for (const uint32_t iatOffset : {116u, 124u, 132u, 148u, 156u})
    {
        const size_t fileOffset = text.rawOffset + textOffset;
        if (!peBytes.containsRange(fileOffset, 6) || peBytes[fileOffset] != std::byte{0xFF} || peBytes[fileOffset + 1] != std::byte{0x25})
            return Result::Error;
        const int32_t displacement = static_cast<int32_t>(peBytes.readLe32(fileOffset + 2));
        if (static_cast<int64_t>(text.rva) + textOffset + 6 + displacement != static_cast<int64_t>(idata.rva) + iatOffset)
            return Result::Error;
        textOffset += 16;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_FoldsCallGraphsAfterTheirCalleesAndResolvesEveryCall)
{
    constexpr size_t        depth = 48;
    std::vector<CoffObject> objects;
    for (size_t level = 0; level < depth; ++level)
        for (const char branch : {'a', 'b'})
        {
            CoffObject       object;
            CoffInputSection code;
            code.name            = ".text";
            code.characteristics = PE::SCN_CNT_CODE | PE::SCN_MEM_READ | PE::SCN_MEM_EXECUTE | PE::SCN_ALIGN_16BYTES;
            if (level + 1 < depth)
            {
                NativeTest::emit(code.bytes, {0xe8, 0, 0, 0, 0, 0xc3});
                code.relocs.push_back({.offset = 1, .type = PE::REL_AMD64_REL32, .symbolName = std::format("__swc_fn_{}{}", branch, level + 1)});
            }
            else
                NativeTest::emit(code.bytes, {0xb8, 42, 0, 0, 0, 0xc3});
            object.sections.push_back(std::move(code));
            object.definedSymbols.push_back({.name = std::format("__swc_fn_{}{}", branch, level)});
            objects.push_back(std::move(object));
        }
    LinkImage image;
    image.entrySymbol = "__swc_fn_a0";
    image.imageBase   = 0x140000000;
    std::unordered_map<Utf8, Utf8> aliases;
    PELinker::foldIdenticalContentForTest(objects, aliases, image);
    if (std::ranges::count_if(objects, [](const CoffObject& object) { return !object.sections.empty(); }) != static_cast<ptrdiff_t>(depth) || aliases.size() != depth)
        return Result::Error;
    Diagnostic diagnostic;
    if (!mergeCoffObjectsIntoImage(image, diagnostic, std::move(objects)))
        return Result::Error;
    for (const auto& [name, target] : aliases)
    {
        if (aliases.contains(target))
            return Result::Error;
        const auto found = std::ranges::find(image.symbols, target, &LinkSymbol::name);
        if (found == image.symbols.end())
            return Result::Error;
        image.symbols.push_back({.name = name, .sectionIndex = found->sectionIndex, .value = found->value});
    }
    PEWriter      writer;
    ByteArray     bytes, pdb;
    LinkDebugInfo debug;
    if (!writer.writeImage(bytes, pdb, diagnostic, image, debug, {}))
        return Result::Error;
    PeSectionView code;
    if (!findPeSection(code, bytes, ".text") || code.virtualSize != (depth - 1) * 16 + 6)
        return Result::Error;
    for (size_t level = 0; level < depth; ++level)
    {
        const auto a = std::ranges::find(image.symbols, Utf8{std::format("__swc_fn_a{}", level)}, &LinkSymbol::name);
        const auto b = std::ranges::find(image.symbols, Utf8{std::format("__swc_fn_b{}", level)}, &LinkSymbol::name);
        if (a == image.symbols.end() || b == image.symbols.end() || a->value != b->value)
            return Result::Error;
        if (level + 1 == depth)
            continue;
        const auto child = std::ranges::find(image.symbols, Utf8{std::format("__swc_fn_a{}", level + 1)}, &LinkSymbol::name);
        if (child == image.symbols.end() || a->value + 5 + static_cast<int32_t>(bytes.readLe32(code.rawOffset + a->value + 1)) != child->value)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_FoldedReadOnlyGraphsKeepCodeAndResolveAliases)
{
    std::vector<CoffObject> objects;
    constexpr size_t        depth = 32;
    for (size_t level = 0; level < depth; ++level)
    {
        for (const char branch : {'a', 'b'})
        {
            CoffObject       object;
            CoffInputSection section;
            section.name            = ".rdata";
            section.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_ALIGN_8BYTES;
            section.bytes.resize(256);
            section.bytes.writeLe64(8, level);
            if (level + 1 < depth)
                section.relocs.push_back({.offset = 0, .type = PE::REL_AMD64_ADDR64, .symbolName = std::format("__swc_rdata_{}{}", branch, level + 1)});
            object.sections.push_back(std::move(section));
            object.definedSymbols.push_back({.name = std::format("__swc_rdata_{}{}", branch, level)});
            objects.push_back(std::move(object));
        }
    }

    std::array<ByteArray, 2> binaries;
    for (size_t pass = 0; pass < binaries.size(); ++pass)
    {
        std::vector<CoffObject>        inputs = objects;
        std::unordered_map<Utf8, Utf8> aliases;
        if (pass)
            PELinker::foldReadOnlyData(inputs, aliases);
        LinkImage image;
        image.entrySymbol = "entry";
        image.imageBase   = 0x140000000;
        LinkSection code;
        code.name  = ".text";
        code.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Read | LinkSectionFlagsE::Execute;
        NativeTest::emit(code.bytes, {0xb8, 42, 0, 0, 0, 0xc3});
        image.sections.push_back(std::move(code));
        image.symbols.push_back({.name = "entry"});
        Diagnostic diagnostic;
        if (!mergeCoffObjectsIntoImage(image, diagnostic, std::move(inputs)))
            return Result::Error;
        for (const auto& [name, target] : aliases)
        {
            const auto found = std::ranges::find(image.symbols, target, &LinkSymbol::name);
            if (found == image.symbols.end())
                return Result::Error;
            image.symbols.push_back({.name = name, .sectionIndex = found->sectionIndex, .value = found->value});
        }
        PEWriter      writer;
        ByteArray     pdb;
        LinkDebugInfo debug;
        if (!writer.writeImage(binaries[pass], pdb, diagnostic, image, debug, {}))
            return Result::Error;
    }

    PeSectionView originalCode, foldedCode, originalData, foldedData;
    if (!findPeSection(originalCode, binaries[0], ".text") || !findPeSection(foldedCode, binaries[1], ".text") ||
        !findPeSection(originalData, binaries[0], ".rdata") || !findPeSection(foldedData, binaries[1], ".rdata"))
        return Result::Error;
    if (binaries[1].size() >= binaries[0].size() || originalData.virtualSize != depth * 512 || foldedData.virtualSize != depth * 256 ||
        originalCode.rva != foldedCode.rva || originalCode.rawSize != foldedCode.rawSize ||
        !std::ranges::equal(binaries[0].span().subspan(originalCode.rawOffset, originalCode.rawSize), binaries[1].span().subspan(foldedCode.rawOffset, foldedCode.rawSize)))
        return Result::Error;
    for (size_t level = 0; level + 1 < depth; ++level)
    {
        const uint64_t expected = uint64_t{0x140000000} + foldedData.rva + (level + 1) * 256;
        if (binaries[1].readLe64(foldedData.rawOffset + level * 256) != expected)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_ExportTablesPreserveSortedNamesAndAliases)
{
    LinkSection textSection;
    textSection.name = ".text";
    textSection.bytes.resize(3, std::byte{0xC3});
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;

    LinkImage image;
    image.kind       = LinkImageKind::SharedLibrary;
    image.moduleName = "exports.dll";
    image.sections.push_back(std::move(textSection));
    image.symbols = {
        {.name = "first", .sectionIndex = 0, .value = 0},
        {.name = "second", .sectionIndex = 0, .value = 1},
        {.name = "third", .sectionIndex = 0, .value = 2},
    };
    image.exports = {
        {.name = "Z", .symbolName = "third"},
        {.name = "Beta", .symbolName = "first"},
        {.name = "Omega", .symbolName = "third"},
        {.name = "Alpha", .symbolName = "second"},
    };

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}))
        return Result::Error;
    PeSectionView edata;
    PeSectionView text;
    if (!findPeSection(edata, peBytes, ".edata") || !findPeSection(text, peBytes, ".text"))
        return Result::Error;

    // Directory, address table, name table and ordinals, followed by the sorted strings.
    ByteArray expected(80);
    expected.writeLe32(12, edata.rva + 99);
    expected.writeLe32(16, 1);
    expected.writeLe32(20, 4);
    expected.writeLe32(24, 4);
    expected.writeLe32(28, edata.rva + 40);
    expected.writeLe32(32, edata.rva + 56);
    expected.writeLe32(36, edata.rva + 72);
    expected.writeLe32(40, text.rva + 1);
    expected.writeLe32(44, text.rva);
    expected.writeLe32(48, text.rva + 2);
    expected.writeLe32(52, text.rva + 2);
    expected.writeLe32(56, edata.rva + 80);
    expected.writeLe32(60, edata.rva + 86);
    expected.writeLe32(64, edata.rva + 91);
    expected.writeLe32(68, edata.rva + 97);
    expected.writeLe16(74, 1);
    expected.writeLe16(76, 2);
    expected.writeLe16(78, 3);
    for (const std::string_view name : {"Alpha", "Beta", "Omega", "Z", "exports.dll"})
        expected.appendCString(name);
    if (edata.virtualSize != expected.size() || !peBytes.containsRange(edata.rawOffset, expected.size()) ||
        std::memcmp(peBytes.data() + edata.rawOffset, expected.data(), expected.size()) != 0)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_PreservesEmbeddedDebugTable)
{
    ByteArray text;
    NativeTest::emit(text, {0xC3});

    LinkSection textSection;
    textSection.name  = ".text";
    textSection.bytes = std::move(text);
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;

    ByteArray debugBytes;
    debugBytes.appendLe32(SymbolTable::MAGIC);
    debugBytes.appendLe32(SymbolTable::VERSION_PLAIN);
    debugBytes.appendLe32(0);
    debugBytes.appendLe32(SymbolTable::HEADER_SIZE);
    debugBytes.resize(200'000, std::byte{'A'});
    const uint32_t originalDebugSize = static_cast<uint32_t>(debugBytes.size());

    LinkSection debugSection;
    debugSection.name  = ".swagdbg";
    debugSection.bytes = std::move(debugBytes);
    debugSection.align = 4;

    LinkSection dataSection;
    dataSection.name = ".data";
    dataSection.bytes.resize(64, std::byte{0x5A});

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.sections.push_back(std::move(debugSection));
    image.sections.push_back(std::move(dataSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0, .value = 0});
    image.entrySymbol  = "entry";
    image.kind         = LinkImageKind::Executable;
    image.imageBase    = 0x140000000ull;
    image.stackReserve = 0x100000;

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, fs::path{}))
        return Result::Error;

    PeSectionView debugView;
    PeSectionView dataView;
    if (!findPeSection(debugView, peBytes, ".swagdbg") || !findPeSection(dataView, peBytes, ".data"))
        return Result::Error;
    if (debugView.virtualSize != originalDebugSize ||
        debugView.rawSize >= Math::alignUpU32(originalDebugSize, 0x200) ||
        !peBytes.containsRange(debugView.rawOffset, debugView.rawSize) ||
        debugView.rawSize < SymbolTable::HEADER_SIZE)
        return Result::Error;

    if (peBytes.readLe32(debugView.rawOffset) != SymbolTable::MAGIC ||
        peBytes.readLe32(debugView.rawOffset + 4) != SymbolTable::VERSION_LZ4 ||
        peBytes.readLe32(debugView.rawOffset + 8) != originalDebugSize)
        return Result::Error;

    const uint32_t packedSize = peBytes.readLe32(debugView.rawOffset + 12);
    if (!packedSize || packedSize > debugView.rawSize - SymbolTable::HEADER_SIZE ||
        Math::alignUpU32(SymbolTable::HEADER_SIZE + packedSize, 0x200) != debugView.rawSize)
        return Result::Error;

    // Skip table compression for the control image, keeping the same section layout inputs.
    image.sections[1].bytes.writeLe32(0, 0);
    ByteArray unpackedPe;
    PEWriter  unpackedWriter;
    if (!unpackedWriter.writeImage(unpackedPe, pdbBytes, diag, image, noDebugInfo, fs::path{}))
        return Result::Error;

    PeSectionView  unpackedData;
    const uint32_t savedBytes = Math::alignUpU32(originalDebugSize, 0x200) - debugView.rawSize;
    if (!findPeSection(unpackedData, unpackedPe, ".data") ||
        dataView.rva != unpackedData.rva ||
        dataView.rawOffset + savedBytes != unpackedData.rawOffset ||
        !peBytes.containsRange(dataView.rawOffset, 64) ||
        !std::ranges::all_of(peBytes.span().subspan(dataView.rawOffset, 64), [](const std::byte byte) { return byte == std::byte{0x5A}; }))
        return Result::Error;
}
SWC_TEST_END()

#ifdef _WIN32
// Hand-builds the smallest meaningful program -- one that calls kernel32!ExitProcess(42) through an
// imported thunk -- writes it to a PE with the internal writer, runs it, and checks the exit code.
// This exercises section layout and the import table/IAT/thunk path with a direct relative call,
// independently of the rest of the compiler.
SWC_FILESYSTEM_TEST_BEGIN(PeWriter_MinimalExecutableCallsExitProcess)
{
    SWC_UNUSED(ctx);

    ByteArray text;
    NativeTest::emit(text, {0x48, 0x83, 0xEC, 0x28});       // sub rsp, 0x28
    NativeTest::emit(text, {0xB9, 0x2A, 0x00, 0x00, 0x00}); // mov ecx, 42
    NativeTest::emit(text, {0xE8});                         // call <ExitProcess thunk>
    const uint32_t relocOffset = static_cast<uint32_t>(text.size());
    NativeTest::emit(text, {0, 0, 0, 0}); // rel32 (addend 0, patched by the linker)
    NativeTest::emit(text, {0xC3});       // ret

    LinkSection textSection;
    textSection.name  = ".text";
    textSection.bytes = std::move(text);
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.relocs.push_back({.offset = relocOffset, .kind = LinkRelocKind::Rel32, .symbolName = "ExitProcess", .addend = 0});

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0, .value = 0});
    image.imports.push_back({.dll = "kernel32", .importName = "ExitProcess", .symbolName = "ExitProcess", .isData = false});
    image.entrySymbol  = "entry";
    image.kind         = LinkImageKind::Executable;
    image.imageBase    = 0x140000000ull;
    image.stackReserve = 0x100000;

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, fs::path{}))
    {
        const std::string_view reason = diag.elements().empty() ? std::string_view{"unknown error"} : diag.elements().front()->idName();
        std::println(stderr, "[pe-writer] cannot write image: {}", reason);
        return Result::Error;
    }

    const fs::path  dir = fs::temp_directory_path() / "swc_pewriter_test";
    std::error_code ec;
    fs::create_directories(dir, ec);
    const fs::path exePath = dir / "pewriter_minimal.exe";

    {
        std::ofstream file(exePath, std::ios::binary | std::ios::trunc);
        if (!file.is_open())
            return Result::Error;
        file.write(reinterpret_cast<const char*>(peBytes.data()), static_cast<std::streamsize>(peBytes.size()));
        if (!file.good())
            return Result::Error;
    }

    uint32_t                    exitCode = 0;
    constexpr std::vector<Utf8> args;
    const Os::ProcessRunResult  runResult = Os::runProcess(exitCode, exePath, args, dir, nullptr);

    fs::remove(exePath, ec);

    if (runResult != Os::ProcessRunResult::Ok)
    {
        std::println(stderr, "[pe-writer] generated process did not run (result {})", static_cast<int>(runResult));
        return Result::Error;
    }
    if (exitCode != 42)
    {
        std::println(stderr, "[pe-writer] generated process exited with code {}, expected 42", exitCode);
        return Result::Error;
    }
}
SWC_TEST_END()

#endif

SWC_TEST_BEGIN(PeWriter_FoldsIdenticalUnwindInfo)
{
    ByteArray text;
    NativeTest::emit(text, {0xC3, 0xC3, 0xC3});

    LinkSection textSection;
    textSection.name  = ".text";
    textSection.bytes = std::move(text);
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;

    ByteArray xdata;
    NativeTest::emit(xdata, {1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0});

    LinkSection xdataSection;
    xdataSection.name  = ".xdata";
    xdataSection.bytes = std::move(xdata);
    xdataSection.align = 4;
    xdataSection.flags = LinkSectionFlagsE::Read;

    LinkSection pdataSection;
    pdataSection.name  = ".pdata";
    pdataSection.align = 4;
    pdataSection.flags = LinkSectionFlagsE::Read | LinkSectionFlagsE::Exception;
    pdataSection.bytes.resize(36, std::byte{0});
    for (uint32_t i = 0; i < 3; ++i)
    {
        const uint32_t offset       = i * 12;
        const Utf8     functionName = std::format("function{}", i);
        const Utf8     unwindName   = std::format("unwind{}", i);
        pdataSection.relocs.push_back({.offset = offset, .kind = LinkRelocKind::Rva32, .symbolName = functionName});
        pdataSection.relocs.push_back({.offset = offset + 4, .kind = LinkRelocKind::Rva32, .symbolName = functionName, .addend = 1});
        pdataSection.relocs.push_back({.offset = offset + 8, .kind = LinkRelocKind::Rva32, .symbolName = unwindName});
#if SWC_DEBUG_MODE
        for (size_t relocIndex = pdataSection.relocs.size() - 3; relocIndex < pdataSection.relocs.size(); ++relocIndex)
            pdataSection.relocs[relocIndex].sectionIndex = 2;
#endif
    }

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.sections.push_back(std::move(xdataSection));
    image.sections.push_back(std::move(pdataSection));
    image.symbols.push_back({.name = "function0", .sectionIndex = 0, .value = 0});
    image.symbols.push_back({.name = "function1", .sectionIndex = 0, .value = 1});
    image.symbols.push_back({.name = "function2", .sectionIndex = 0, .value = 2});
    image.symbols.push_back({.name = "unwind0", .sectionIndex = 1, .value = 0});
    image.symbols.push_back({.name = "unwind1", .sectionIndex = 1, .value = 4});
    image.symbols.push_back({.name = "unwind2", .sectionIndex = 1, .value = 8});
    image.entrySymbol  = "function0";
    image.kind         = LinkImageKind::Executable;
    image.imageBase    = 0x140000000ull;
    image.stackReserve = 0x100000;

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, fs::path{}))
        return Result::Error;

    PeSectionView emittedXdata;
    PeSectionView emittedPdata;
    if (!findPeSection(emittedXdata, peBytes, ".xdata") || !findPeSection(emittedPdata, peBytes, ".pdata"))
        return Result::Error;
    if (emittedXdata.virtualSize != 8 || emittedPdata.virtualSize != 36)
        return Result::Error;

    const uint32_t firstUnwind  = peBytes.readLe32(emittedPdata.rawOffset + 8);
    const uint32_t secondUnwind = peBytes.readLe32(emittedPdata.rawOffset + 20);
    const uint32_t thirdUnwind  = peBytes.readLe32(emittedPdata.rawOffset + 32);
    if (firstUnwind != emittedXdata.rva || secondUnwind != firstUnwind || thirdUnwind != emittedXdata.rva + 4)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Linker_NonDebugImageRemovesStalePdb)
{
    SWC_UNUSED(ctx);

    ByteArray text;
    NativeTest::emit(text, {0xC3});

    LinkSection textSection;
    textSection.name  = ".text";
    textSection.bytes = std::move(text);
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;

    const fs::path  dir = fs::temp_directory_path() / "swc_linker_no_debug_test" / std::to_string(Os::currentProcessId());
    std::error_code ec;
    fs::create_directories(dir, ec);
    if (ec)
        return Result::Error;

    LinkJob job;
    job.outputPath = dir / "no_debug.exe";
    job.output     = LinkJob::Output::Executable;
    job.targetOs   = Runtime::TargetOs::Windows;
    job.image.sections.push_back(std::move(textSection));
    job.image.symbols.push_back({.name = "entry", .sectionIndex = 0, .value = 0});
    job.image.entrySymbol  = "entry";
    job.image.kind         = LinkImageKind::Executable;
    job.image.imageBase    = 0x140000000ull;
    job.image.stackReserve = 0x100000;

    fs::path stalePdbPath = job.outputPath;
    stalePdbPath.replace_extension(".pdb");
    {
        std::ofstream stalePdb(stalePdbPath, std::ios::binary | std::ios::trunc);
        if (!stalePdb.is_open())
            return Result::Error;
        stalePdb << "stale";
    }

    Linker::executeLink(job);
    const bool passed = job.ok && fs::exists(job.outputPath, ec) && !ec && !fs::exists(stalePdbPath, ec) && !ec;

    fs::remove(job.outputPath, ec);
    fs::remove(stalePdbPath, ec);
    fs::remove(dir, ec);
    if (!passed)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_Win32ApplicationResourcesUseConfig)
{
    ByteArray text;
    NativeTest::emit(text, {0xC3});

    LinkSection textSection;
    textSection.name  = ".text";
    textSection.bytes = std::move(text);
    textSection.align = 16;
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;

    ByteArray iconPayload;
    NativeTest::emit(iconPayload, {0x11, 0x22, 0x33, 0x44, 0x55});

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0, .value = 0});
    image.entrySymbol          = "entry";
    image.kind                 = LinkImageKind::Executable;
    image.imageBase            = 0x140000000ull;
    image.stackReserve         = 0x100000;
    image.moduleName           = "patchapp.exe";
    image.win32.subsystem      = LinkWin32Subsystem::Windows;
    image.win32.appName        = "Patch App";
    image.win32.appDescription = "Patch Description";
    image.win32.appCompany     = "Patch Company";
    image.win32.appCopyright   = "Patch Copyright";
    image.win32.version        = 1;
    image.win32.revision       = 2;
    image.win32.buildNum       = 3;
    image.win32.iconPath       = "patch.ico";
    image.win32.iconBytes      = makeSingleImageIcon(iconPayload);

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, fs::path{}))
    {
        const std::string_view reason = diag.elements().empty() ? std::string_view{"unknown error"} : diag.elements().front()->idName();
        std::println(stderr, "[pe-writer-resource] cannot write image: {}", reason);
        return Result::Error;
    }

    if (peSubsystem(peBytes) != PE::SUBSYSTEM_WINDOWS_GUI)
        return Result::Error;
    if (!peBytes.containsUtf16Le("Patch App"))
        return Result::Error;
    if (!peBytes.containsUtf16Le("Patch Description"))
        return Result::Error;
    if (!peBytes.containsUtf16Le("Patch Company"))
        return Result::Error;
    if (!peBytes.containsUtf16Le("Patch Copyright"))
        return Result::Error;
    if (!peBytes.containsUtf16Le("1.2.3.0"))
        return Result::Error;
    if (!peBytes.contains(iconPayload))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_PatchesSectionRelativeRelocation)
{
    LinkSection textSection;
    textSection.name  = ".text";
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.bytes.appendLe32(3);
    textSection.relocs.push_back({.kind = LinkRelocKind::SecRel32, .symbolName = "variable", .addend = -1});

    LinkSection dataSection;
    dataSection.name  = ".data";
    dataSection.flags = LinkSectionFlagsE::Read | LinkSectionFlagsE::Write;
    dataSection.bytes.resize(16);

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.sections.push_back(std::move(dataSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0});
    image.symbols.push_back({.name = "variable", .sectionIndex = 1, .value = 8});
    image.entrySymbol = "entry";

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    PeSectionView       text;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) ||
        !findPeSection(text, peBytes, ".text") || peBytes.readLe32(text.rawOffset) != 10)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_LocatesTheCrtTlsDirectory)
{
    LinkSection textSection;
    textSection.name  = ".text";
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.bytes.pushBack(std::byte{0xC3});

    LinkSection readOnlySection;
    readOnlySection.name               = ".rdata";
    readOnlySection.flags              = LinkSectionFlagsE::Read;
    constexpr uint32_t directoryOffset = 8;
    readOnlySection.bytes.resize(directoryOffset + sizeof(PE::TlsDirectory64));

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.sections.push_back(std::move(readOnlySection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0});
    image.symbols.push_back({.name = "_tls_used", .sectionIndex = 1, .value = directoryOffset});
    image.entrySymbol = "entry";

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    PeSectionView       rdata;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) ||
        !findPeSection(rdata, peBytes, ".rdata"))
        return Result::Error;

    const size_t optionalOffset = peBytes.readLe32(0x3C) + sizeof(uint32_t) + sizeof(PE::FileHeader);
    const size_t directory      = optionalOffset + offsetof(PE::OptionalHeader64, DataDirectory) + PE::DIRECTORY_ENTRY_TLS * sizeof(PE::DataDirectory);
    if (peBytes.readLe32(directory) != rdata.rva + directoryOffset ||
        peBytes.readLe32(directory + sizeof(uint32_t)) != sizeof(PE::TlsDirectory64))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_LinksTheImageBaseSymbol)
{
    LinkSection textSection;
    textSection.name  = ".text";
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.bytes.resize(8);
    textSection.relocs.push_back({.kind = LinkRelocKind::Abs64, .symbolName = "__ImageBase"});

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0});
    image.entrySymbol = "entry";

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    PeSectionView       text;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) ||
        !findPeSection(text, peBytes, ".text") || peBytes.readLe64(text.rawOffset) != image.imageBase)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_AssignsDistinctAddressesToEmptySections)
{
    LinkSection textSection;
    textSection.name  = ".text";
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.bytes.pushBack(std::byte{0xC3});

    LinkSection emptySection;
    emptySection.name  = ".empty";
    emptySection.flags = LinkSectionFlagsE::Read;

    LinkSection dataSection;
    dataSection.name  = ".data";
    dataSection.flags = LinkSectionFlagsE::Read | LinkSectionFlagsE::Write;
    dataSection.bytes.resize(8);

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.sections.push_back(std::move(emptySection));
    image.sections.push_back(std::move(dataSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0});
    image.entrySymbol = "entry";

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    PeSectionView       empty;
    PeSectionView       data;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) ||
        !findPeSection(empty, peBytes, ".empty") || !findPeSection(data, peBytes, ".data") ||
        empty.virtualSize != 1 || empty.rawSize != 0 || empty.rva >= data.rva)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_LinksIndirectImportSymbolsToTheIat)
{
    LinkSection textSection;
    textSection.name         = ".text";
    textSection.flags        = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    constexpr uint8_t call[] = {0xFF, 0x15, 0, 0, 0, 0};
    textSection.bytes.append(std::as_bytes(std::span(call)));
    textSection.relocs.push_back({.offset = 2, .kind = LinkRelocKind::Rel32, .symbolName = "__imp_QueryPerformanceCounter"});

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0});
    image.entrySymbol = "entry";
    image.imports.push_back({.dll = "kernel32.dll", .importName = "QueryPerformanceCounter", .symbolName = "__imp_QueryPerformanceCounter"});

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    PeSectionView       text;
    PeSectionView       idata;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) ||
        !findPeSection(text, peBytes, ".text") || !findPeSection(idata, peBytes, ".idata"))
        return Result::Error;

    const uint32_t iat    = peBytes.readLe32(idata.rawOffset + offsetof(PE::ImportDescriptor, FirstThunk));
    const uint32_t target = text.rva + sizeof(call) + peBytes.readLe32(text.rawOffset + 2);
    if (target != iat || text.virtualSize != sizeof(call))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_SortsTheExceptionDirectoryByCodeAddress)
{
    LinkSection textSection;
    textSection.name  = ".text";
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.bytes.resize(16);

    LinkSection exceptionSection;
    exceptionSection.name  = ".pdata";
    exceptionSection.flags = LinkSectionFlagsE::Read | LinkSectionFlagsE::Exception;
    const std::array<PE::RuntimeFunction, 2> records{{{0x1008, 0x1010, 0x2008}, {0x1000, 0x1008, 0x2000}}};
    exceptionSection.bytes.append(std::as_bytes(std::span(records)));

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.sections.push_back(std::move(exceptionSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0});
    image.entrySymbol = "entry";

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    PeSectionView       pdata;
    if (!writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) ||
        !findPeSection(pdata, peBytes, ".pdata"))
        return Result::Error;
    if (peBytes.readLe32(pdata.rawOffset) != 0x1000 ||
        peBytes.readLe32(pdata.rawOffset + offsetof(PE::RuntimeFunction, UnwindInfoAddress)) != 0x2000 ||
        peBytes.readLe32(pdata.rawOffset + sizeof(PE::RuntimeFunction)) != 0x1008)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PeWriter_RejectsGotRelativeRelocation)
{
    LinkSection textSection;
    textSection.name = ".text";
    textSection.bytes.resize(4);
    textSection.flags = LinkSectionFlagsE::Code | LinkSectionFlagsE::Execute | LinkSectionFlagsE::Read;
    textSection.relocs.push_back({.kind = LinkRelocKind::GotRel32, .symbolName = "entry"});

    LinkImage image;
    image.sections.push_back(std::move(textSection));
    image.symbols.push_back({.name = "entry", .sectionIndex = 0, .value = 0});
    image.entrySymbol = "entry";

    ByteArray           peBytes;
    ByteArray           pdbBytes;
    Diagnostic          diag;
    PEWriter            writer;
    const LinkDebugInfo noDebugInfo;
    if (writer.writeImage(peBytes, pdbBytes, diag, image, noDebugInfo, {}) || diag.elements().empty() ||
        diag.elements().front()->id() != DiagnosticId::cmd_err_link_coff_unsupported_reloc)
        return Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
