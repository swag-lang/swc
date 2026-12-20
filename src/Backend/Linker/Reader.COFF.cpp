#include "pch.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Backend/Debug/SymbolTable.h"
#include "Backend/Linker/Format.COFF.h"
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
    };

    bool readCoffContent(std::vector<CoffInputSymbol>& outSymbols, std::vector<CoffInputSection>* outSections, Diagnostic& outDiag, const std::span<const std::byte> bytes, const bool requireLocalRelocations = false)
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
        std::vector<CoffSymbolRecordView> records(symbolCount);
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

            const size_t step = 1 + record.NumberOfAuxSymbols;
            i += step;
        }

        // Validate every section and relocation, even when the caller only needs defined symbols.
        if (outSections)
            outSections->resize(sectionCount);

        for (size_t s = 0; s < sectionCount; ++s)
        {
            PE::SectionHeader header{};
            if (!tryReadValue(header, bytes, sectionTableOffset + s * sizeof(PE::SectionHeader)))
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_truncated_section);
                return false;
            }

            CoffInputSection* section = outSections ? &(*outSections)[s] : nullptr;
            if (section)
            {
                char nameBuffer[PE::SIZEOF_SHORT_NAME + 1] = {};
                std::memcpy(nameBuffer, header.Name, PE::SIZEOF_SHORT_NAME);
                section->name            = Utf8{std::string_view{nameBuffer}};
                section->characteristics = header.Characteristics;
                section->isBss           = (header.Characteristics & PE::SCN_CNT_UNINITIALIZED_DATA) != 0;
                section->bssSize         = section->isBss ? header.SizeOfRawData : 0;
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
            outSymbols.push_back(std::move(symbol));
        }

        return true;
    }
}

bool readCoffObject(CoffObject& outObject, Diagnostic& outDiag, const ByteArray& bytes)
{
    return readCoffObject(outObject, outDiag, bytes.span());
}

bool readCoffObject(CoffObject& outObject, Diagnostic& outDiag, const std::span<const std::byte> bytes)
{
    outObject = {};
    return readCoffContent(outObject.definedSymbols, &outObject.sections, outDiag, bytes);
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

bool mergeCoffObjectsIntoImage(LinkImage& outImage, Diagnostic& outDiag, std::vector<CoffObject>&& objects)
{
    struct CoffSectionPlacement
    {
        uint32_t base        = 0;
        uint32_t mergedIndex = std::numeric_limits<uint32_t>::max();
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

    for (CoffObject& object : objects)
    {
        std::vector<CoffSectionPlacement> placements(object.sections.size());

        for (size_t s = 0; s < object.sections.size(); ++s)
        {
            CoffInputSection& section = object.sections[s];

            // CodeView goes to the PDB and the symbol fragment to the image's own table, both through
            // the linker; neither is a section of the image.
            if (section.name.view().starts_with(".debug") || section.name.view() == SymbolTable::OBJECT_SECTION)
                continue;

            uint32_t   mergedIdx = 0;
            const auto it        = sectionByName.find(section.name);
            if (it == sectionByName.end())
            {
                LinkSection merged;
                merged.name  = section.name;
                merged.align = 1;
                mergedIdx    = static_cast<uint32_t>(outImage.sections.size());
                outImage.sections.push_back(std::move(merged));
                sectionByName.emplace(section.name, mergedIdx);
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

            placements[s] = {.base = base, .mergedIndex = mergedIdx};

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

        for (const CoffInputSymbol& symbol : object.definedSymbols)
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
