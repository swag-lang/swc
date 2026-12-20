#include "pch.h"
#include "Backend/Linker/ImageWriter.PE.h"
#include "Backend/Debug/SymbolTable.h"
#include "Backend/Linker/Archive.COFF.h"
#include "Backend/Linker/Format.PE.h"
#include "Backend/Linker/Writer.PDB.h"
#include "Main/Version.h"
#include "Support/Math/Helpers.h"
#include "Support/Os/Os.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t SECTION_ALIGNMENT = 0x1000;
    constexpr uint32_t FILE_ALIGNMENT    = 0x200;

    // The PDB path is embedded both in the exe's RSDS debug-directory record and in the PDB header.
    // Emit it with native (backslash) separators: a forward-slash path built from a
    // forward-slash workspace argument can stop Visual Studio from loading the module's symbols.
    // (Utf8(fs::path) goes through generic_string(), which forces forward slashes, so convert here.)
    Utf8 nativePdbPathString(const fs::path& pdbPath)
    {
        auto result = Utf8(pdbPath);
        std::ranges::replace(result, '/', '\\');
        return result;
    }

    uint32_t sectionCharacteristics(std::string_view name)
    {
        if (name == ".text")
            return PE::SCN_CNT_CODE | PE::SCN_MEM_EXECUTE | PE::SCN_MEM_READ;
        if (name == ".data")
            return PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_WRITE;
        if (name == ".bss")
            return PE::SCN_CNT_UNINITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_WRITE;
        if (name == ".reloc")
            return PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_DISCARDABLE;
        return PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ;
    }

    uint32_t peHeadersSize(uint32_t sectionCount)
    {
        const size_t headersSize = sizeof(PE::DosHeader) + sizeof(uint32_t) + sizeof(PE::FileHeader) + sizeof(PE::OptionalHeader64) + sectionCount * sizeof(PE::SectionHeader);
        return Math::alignUpU32(static_cast<uint32_t>(headersSize), FILE_ALIGNMENT);
    }

    int sectionLayoutRank(std::string_view name)
    {
        if (name == ".text")
            return 0;
        if (name == ".data")
            return 3;
        if (name == ".bss")
            return 4;
        if (name == ".reloc")
            return 5;
        return 2;
    }

    Utf8 normalizedDllName(const Utf8& dll)
    {
        if (dll.view().find('.') != std::string_view::npos)
            return dll;
        Utf8 out = dll;
        out += ".dll";
        return out;
    }

    bool exportNameLess(const LinkExport* left, const LinkExport* right)
    {
        return left->name.view() < right->name.view();
    }

    // Writes a section-relative RVA placeholder and records its position so applyRelocations can rebase
    // it to an image RVA once the owning section's RVA is known.
    void writeRvaFixup(ByteArray& bytes, std::vector<uint32_t>& fixups, uint32_t offset, uint32_t value)
    {
        bytes.writeLe32(offset, value);
        fixups.push_back(offset);
    }

    // Adds the section RVA to every recorded fixup site, turning section-relative offsets into image RVAs.
    void rebaseRvaFixups(ByteArray& bytes, const std::vector<uint32_t>& fixups, uint32_t rva)
    {
        for (const uint32_t fixup : fixups)
            bytes.writeLe32(fixup, bytes.readLe32(fixup) + rva);
    }
}

uint32_t PEWriter::resolveSymbolRva(bool& outFound, const Utf8& name) const
{
    const auto it = symbols_.find(name);
    if (it == symbols_.end())
    {
        // The Windows CRT refers to the image's DOS header through this symbol.
        outFound = name == "__ImageBase";
        return 0;
    }
    outFound = true;
    return sections_[it->second.sectionIndex].rva + it->second.value;
}

void PEWriter::buildImports()
{
    if (image_->imports.empty())
        return;

    // Import construction is split in two layers: a stable symbol-visible thunk in
    // .text, and the loader-visible import tables in .idata. User code references the
    // thunk symbol; the OS loader patches only the IAT slot it jumps through.
    // Group imports by DLL, preserving first-seen order.
    using ImportsByDll = std::unordered_map<Utf8, std::vector<const LinkImport*>>;
    ImportsByDll                                 byDll;
    std::vector<const ImportsByDll::value_type*> dllOrder;
    for (const LinkImport& imp : image_->imports)
    {
        const Utf8 dll            = normalizedDllName(imp.dll);
        const auto [it, inserted] = byDll.try_emplace(dll);
        if (inserted)
            dllOrder.push_back(&*it);
        it->second.push_back(&imp);
    }

    // Build the .idata section: import descriptors, ILTs, IATs, hint/name table and DLL names.
    ByteArray      idata;
    const uint32_t descCount = static_cast<uint32_t>(dllOrder.size());

    // Reserve the import directory table (+1 null terminator).
    constexpr uint32_t descTableOffset = 0;
    idata.resize(static_cast<size_t>(descCount + 1) * sizeof(PE::ImportDescriptor), std::byte{0});

    struct DllLayout
    {
        uint32_t iltOffset  = 0;
        uint32_t iatOffset  = 0;
        uint32_t nameOffset = 0;
    };
    std::vector<DllLayout> dllLayouts(descCount);

    // ILTs.
    for (uint32_t d = 0; d < descCount; ++d)
    {
        dllLayouts[d].iltOffset = static_cast<uint32_t>(idata.size());
        idata.resize(idata.size() + (dllOrder[d]->second.size() + 1) * sizeof(uint64_t), std::byte{0});
    }

    // IATs (the loader patches these in place; they start as a copy of the ILT contents).
    iatRva_                          = 0; // resolved to an RVA after layout
    const uint32_t iatStartOffset    = static_cast<uint32_t>(idata.size());
    const uint32_t idataSectionIndex = static_cast<uint32_t>(sections_.size());
    OutSection&    text              = sections_[textIndex_];
    thunks_.reserve(image_->imports.size());
    for (uint32_t d = 0; d < descCount; ++d)
    {
        dllLayouts[d].iatOffset = static_cast<uint32_t>(idata.size());
        for (const LinkImport* imp : dllOrder[d]->second)
        {
            const uint32_t iatOffset = static_cast<uint32_t>(idata.size());
            if (imp->symbolName.view().starts_with("__imp_"))
            {
                // Native objects load through the IAT for explicitly imported
                // addresses. Only direct calls need an executable thunk.
                symbols_[imp->symbolName] = {idataSectionIndex, iatOffset};
                idata.resize(idata.size() + sizeof(uint64_t), std::byte{0});
                continue;
            }

            // Emit each thunk with its IAT slot while both offsets are available.
            if (text.bytes.size() % 16 != 0)
                text.bytes.resize(Math::alignUpU32(static_cast<uint32_t>(text.bytes.size()), 16), std::byte{0});
            ImportThunk thunk;
            thunk.textOffset     = static_cast<uint32_t>(text.bytes.size());
            thunk.iatSlotInIdata = iatOffset;
            text.bytes.insert(text.bytes.end(), 6, std::byte{0}); // FF 25 <disp32>, filled after layout
            thunks_.push_back(thunk);
            symbols_[imp->symbolName] = {static_cast<uint32_t>(textIndex_), thunk.textOffset};
            idata.resize(idata.size() + sizeof(uint64_t), std::byte{0});
        }
        idata.resize(idata.size() + sizeof(uint64_t), std::byte{0}); // null terminator
    }
    const uint32_t iatEndOffset = static_cast<uint32_t>(idata.size());

    // Emit hint/name entries and fill their ILT/IAT slots in the same pass.
    for (uint32_t d = 0; d < descCount; ++d)
    {
        uint32_t iltCursor = dllLayouts[d].iltOffset;
        uint32_t iatCursor = dllLayouts[d].iatOffset;
        for (const LinkImport* imp : dllOrder[d]->second)
        {
            if (imp->byOrdinal)
            {
                const uint64_t entry = 0x8000000000000000ull | imp->ordinal;
                idata.writeLe64(iltCursor, entry);
                idata.writeLe64(iatCursor, entry);
            }
            else
            {
                const uint32_t hintNameOffset = static_cast<uint32_t>(idata.size());
                idata.appendLe16(0); // hint
                idata.appendCString(imp->importName.view());
                if (idata.size() % 2 != 0)
                    idata.pushBack(std::byte{0});
                idata.writeLe64(iltCursor, hintNameOffset);
                idataRvaFixups_.push_back(iltCursor);
                idata.writeLe64(iatCursor, hintNameOffset);
                idataRvaFixups_.push_back(iatCursor);
            }
            iltCursor += sizeof(uint64_t);
            iatCursor += sizeof(uint64_t);
        }
    }

    // DLL name strings.
    for (uint32_t d = 0; d < descCount; ++d)
    {
        dllLayouts[d].nameOffset = static_cast<uint32_t>(idata.size());
        idata.appendCString(dllOrder[d]->first.view());
        if (idata.size() % 2 != 0)
            idata.pushBack(std::byte{0});
    }

    // Fill the import descriptors.
    for (uint32_t d = 0; d < descCount; ++d)
    {
        const uint32_t base = descTableOffset + d * sizeof(PE::ImportDescriptor);
        writeRvaFixup(idata, idataRvaFixups_, base + 0, dllLayouts[d].iltOffset);   // OriginalFirstThunk
        writeRvaFixup(idata, idataRvaFixups_, base + 12, dllLayouts[d].nameOffset); // Name
        writeRvaFixup(idata, idataRvaFixups_, base + 16, dllLayouts[d].iatOffset);  // FirstThunk
    }

    OutSection idataSection;
    idataSection.name        = ".idata";
    idataSection.bytes       = std::move(idata);
    idataSection.virtualSize = static_cast<uint32_t>(idataSection.bytes.size());
    idataSection.align       = 4;
    idataIndex_              = static_cast<int32_t>(sections_.size());
    sections_.push_back(std::move(idataSection));

    importDirRva_  = 0; // resolved after layout
    importDirSize_ = (descCount + 1) * sizeof(PE::ImportDescriptor);
    iatSize_       = iatEndOffset - iatStartOffset;
    // iatStartOffset is the offset of the first IAT within .idata.
    iatRva_       = iatStartOffset; // becomes an RVA after layout (add idata rva)
    importDirRva_ = descTableOffset;
}

void PEWriter::buildExports()
{
    if (image_->kind != LinkImageKind::SharedLibrary || image_->exports.empty())
        return;

    // Export names must be sorted for the name-pointer table (the loader binary-searches it).
    std::vector<const LinkExport*> sorted;
    sorted.reserve(image_->exports.size());
    for (const LinkExport& e : image_->exports)
        sorted.push_back(&e);
    std::ranges::sort(sorted, exportNameLess);

    const uint32_t count = static_cast<uint32_t>(sorted.size());

    ByteArray edata;
    edata.resize(40, std::byte{0}); // IMAGE_EXPORT_DIRECTORY

    const uint32_t eatOffset = static_cast<uint32_t>(edata.size());
    for (uint32_t i = 0; i < count; ++i)
    {
        eatSymbolFixups_.emplace_back(static_cast<uint32_t>(edata.size()), sorted[i]->symbolName);
        edata.appendLe32(0); // filled with the exported symbol RVA after layout
    }

    const uint32_t nptOffset = static_cast<uint32_t>(edata.size());
    edata.resize(edata.size() + static_cast<size_t>(count) * sizeof(uint32_t), std::byte{0});

    const uint32_t ordinalOffset = static_cast<uint32_t>(edata.size());
    for (uint32_t i = 0; i < count; ++i)
        edata.appendLe16(static_cast<uint16_t>(i));

    // Fill the name-pointer table while emitting its strings, then the module name.
    for (uint32_t i = 0; i < count; ++i)
    {
        writeRvaFixup(edata, edataRvaFixups_, nptOffset + i * sizeof(uint32_t), static_cast<uint32_t>(edata.size()));
        edata.appendCString(sorted[i]->name.view());
    }
    const uint32_t         dllNameOffset = static_cast<uint32_t>(edata.size());
    const std::string_view exportModule  = image_->moduleName.empty() ? std::string_view{"module.dll"} : image_->moduleName.view();
    edata.appendCString(exportModule);

    // Fill IMAGE_EXPORT_DIRECTORY.
    writeRvaFixup(edata, edataRvaFixups_, 12, dllNameOffset);
    edata.writeLe32(16, 1);     // Base ordinal
    edata.writeLe32(20, count); // NumberOfFunctions
    edata.writeLe32(24, count); // NumberOfNames
    writeRvaFixup(edata, edataRvaFixups_, 28, eatOffset);
    writeRvaFixup(edata, edataRvaFixups_, 32, nptOffset);
    writeRvaFixup(edata, edataRvaFixups_, 36, ordinalOffset);

    OutSection section;
    section.name        = ".edata";
    section.bytes       = std::move(edata);
    section.virtualSize = static_cast<uint32_t>(section.bytes.size());
    section.align       = 4;
    edataIndex_         = static_cast<int32_t>(sections_.size());
    sections_.push_back(std::move(section));
}

void PEWriter::foldIdenticalUnwindInfo()
{
    std::optional<uint32_t> xdataImageIndex;
    std::optional<uint32_t> pdataImageIndex;
    for (uint32_t i = 0; i < image_->sections.size(); ++i)
    {
        if (image_->sections[i].name == ".xdata")
            xdataImageIndex = i;
        else if (image_->sections[i].name == ".pdata")
            pdataImageIndex = i;
    }

    if (!xdataImageIndex || !pdataImageIndex)
        return;

    const LinkSection& sourceXdata = image_->sections[*xdataImageIndex];
    if (sourceXdata.isUninit() || sourceXdata.bytes.empty() || !sourceXdata.relocs.empty())
        return;

    std::unordered_map<Utf8, uint32_t> xdataSymbols;
    for (const LinkSymbol& symbol : image_->symbols)
        if (symbol.sectionIndex == *xdataImageIndex)
            xdataSymbols.emplace(symbol.name, symbol.value);
    if (xdataSymbols.empty())
        return;

    std::vector<uint32_t> recordOffsets;
    for (const LinkReloc& relocation : image_->sections[*pdataImageIndex].relocs)
    {
        if (relocation.kind != LinkRelocKind::Rva32 || relocation.addend != 0)
            continue;

        const auto symbolIt = xdataSymbols.find(relocation.symbolName);
        if (symbolIt != xdataSymbols.end())
            recordOffsets.push_back(symbolIt->second);
    }

    std::ranges::sort(recordOffsets);
    recordOffsets.erase(std::unique(recordOffsets.begin(), recordOffsets.end()), recordOffsets.end());
    if (recordOffsets.empty() || recordOffsets.front() != 0)
        return;

    struct UnwindRecord
    {
        uint32_t offset = 0;
        uint32_t size   = 0;
    };

    std::vector<UnwindRecord> records;
    records.reserve(recordOffsets.size());
    uint32_t coveredSize = 0;
    for (const uint32_t offset : recordOffsets)
    {
        if (offset != coveredSize || !sourceXdata.bytes.containsRange(offset, 4))
            return;

        const uint8_t versionAndFlags = static_cast<uint8_t>(sourceXdata.bytes[offset]);
        const uint8_t version         = versionAndFlags & 0x07;
        const uint8_t flags           = versionAndFlags >> 3;
        if (version != 1 || flags != 0)
            return;

        const uint32_t slotCount        = static_cast<uint8_t>(sourceXdata.bytes[offset + 2]);
        const uint32_t alignedSlotCount = (slotCount + 1u) & ~1u;
        const uint32_t recordSize       = 4 + alignedSlotCount * sizeof(uint16_t);
        if (!sourceXdata.bytes.containsRange(offset, recordSize))
            return;

        records.push_back({.offset = offset, .size = recordSize});
        coveredSize += recordSize;
    }

    if (coveredSize != sourceXdata.bytes.size())
        return;

    std::unordered_set<uint32_t> recordStarts(recordOffsets.begin(), recordOffsets.end());
    for (const auto& [name, offset] : xdataSymbols)
    {
        SWC_UNUSED(name);
        if (!recordStarts.contains(offset))
            return;
    }

    ByteArray                                      folded;
    std::unordered_map<std::string_view, uint32_t> canonicalOffsets;
    std::unordered_map<uint32_t, uint32_t>         remappedOffsets;
    folded.reserve(sourceXdata.bytes.size());
    canonicalOffsets.reserve(records.size());
    remappedOffsets.reserve(records.size());
    for (const UnwindRecord& record : records)
    {
        const auto recordBytes             = std::string_view{reinterpret_cast<const char*>(sourceXdata.bytes.data() + record.offset), record.size};
        const auto [canonicalIt, inserted] = canonicalOffsets.try_emplace(recordBytes, static_cast<uint32_t>(folded.size()));
        if (inserted)
            folded.append(std::span{sourceXdata.bytes.data() + record.offset, record.size});
        remappedOffsets.emplace(record.offset, canonicalIt->second);
    }

    if (folded.size() == sourceXdata.bytes.size())
        return;

    const uint32_t outSectionIndex = imageToOut_[*xdataImageIndex];
    for (const auto& [name, oldOffset] : xdataSymbols)
    {
        const auto symbolIt = symbols_.find(name);
        SWC_ASSERT(symbolIt != symbols_.end());
        if (symbolIt == symbols_.end())
            return;
        symbolIt->second.sectionIndex = outSectionIndex;
        symbolIt->second.value        = remappedOffsets.at(oldOffset);
    }

    OutSection& xdata = sections_[outSectionIndex];
    xdata.bytes       = std::move(folded);
    xdata.virtualSize = static_cast<uint32_t>(xdata.bytes.size());
}

void PEWriter::assignLayout()
{
    // Non-bss sections grow up to here (e.g. .text gained import thunks); keep virtual sizes current.
    for (OutSection& section : sections_)
    {
        if (!section.isBss)
            section.virtualSize = static_cast<uint32_t>(section.bytes.size());
        // A zero-size output section would share the next section's RVA.
        // The image loader requires separate mapped ranges.
        section.virtualSize = std::max(section.virtualSize, 1u);
    }

    // A .reloc section is appended after this layout pass whenever absolute relocations exist; it
    // must be counted now so the header size (and therefore every section RVA) stays stable.
    bool willHaveReloc = false;
    for (const LinkSection& src : image_->sections)
    {
        for (const LinkReloc& reloc : src.relocs)
        {
            if (reloc.kind == LinkRelocKind::Abs64)
            {
                willHaveReloc = true;
                break;
            }
        }
        if (willHaveReloc)
            break;
    }

    // Header size (DOS header + PE signature + file header + optional header + section table).
    const uint32_t sectionCount = static_cast<uint32_t>(sections_.size()) + (willHaveReloc ? 1u : 0u);
    const uint32_t headersSize  = peHeadersSize(sectionCount);
    headersSize_                = headersSize;

    const auto          orderStorage = sections_.empty() ? nullptr : std::make_unique_for_overwrite<uint32_t[]>(sections_.size());
    std::span<uint32_t> order(orderStorage.get(), sections_.size());
    std::ranges::iota(order, 0u);
    std::ranges::stable_sort(order, [this](uint32_t left, uint32_t right) {
        return sectionLayoutRank(sections_[left].name.view()) < sectionLayoutRank(sections_[right].name.view());
    });

    uint32_t rva        = Math::alignUpU32(headersSize, SECTION_ALIGNMENT);
    uint32_t fileOffset = headersSize;

    for (const uint32_t idx : order)
    {
        OutSection& section = sections_[idx];
        section.rva         = rva;
        if (section.isBss)
        {
            section.fileOffset = 0;
            section.rawSize    = 0;
        }
        else
        {
            section.fileOffset = fileOffset;
            section.rawSize    = Math::alignUpU32(static_cast<uint32_t>(section.bytes.size()), FILE_ALIGNMENT);
            fileOffset += section.rawSize;
        }

        rva += Math::alignUpU32(section.virtualSize, SECTION_ALIGNMENT);
    }
}

bool PEWriter::applyRelocations(Diagnostic& outDiag)
{
    // At this point every output section has a final RVA, but directory-local tables
    // may still contain offsets relative to their own section. Resolve object relocations
    // first, then rebase those internal directory fixups.
    for (size_t imageIdx = 0; imageIdx < image_->sections.size(); ++imageIdx)
    {
        const LinkSection& src = image_->sections[imageIdx];
        OutSection&        out = sections_[imageToOut_[imageIdx]];

        for (const LinkReloc& reloc : src.relocs)
        {
            bool           found     = false;
            const uint32_t targetRva = resolveSymbolRva(found, reloc.symbolName);
            if (!found)
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_unresolved_symbol);
                outDiag.addArgument(Diagnostic::ARG_SYM, reloc.symbolName);
                return false;
            }

            switch (reloc.kind)
            {
                case LinkRelocKind::Abs64:
                {
                    if (reloc.offset + sizeof(uint64_t) > out.bytes.size())
                    {
                        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_reloc_out_of_bounds);
                        return false;
                    }

                    const uint64_t inPlace = out.bytes.readLe64(reloc.offset);
                    const uint64_t value   = image_->imageBase + targetRva + inPlace + static_cast<uint64_t>(reloc.addend);
                    out.bytes.writeLe64(reloc.offset, value);
                    baseRelocSites_.push_back(out.rva + reloc.offset);
                    break;
                }

                case LinkRelocKind::Rva32:
                {
                    if (reloc.offset + sizeof(uint32_t) > out.bytes.size())
                    {
                        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_reloc_out_of_bounds);
                        return false;
                    }

                    const uint32_t inPlace = out.bytes.readLe32(reloc.offset);
                    const uint32_t value   = targetRva + inPlace + static_cast<uint32_t>(reloc.addend);
                    out.bytes.writeLe32(reloc.offset, value);
                    break;
                }

                case LinkRelocKind::Rel32:
                {
                    if (reloc.offset + sizeof(uint32_t) > out.bytes.size())
                    {
                        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_reloc_out_of_bounds);
                        return false;
                    }

                    // The relocation addend includes the distance from the patched
                    // field to any trailing instruction bytes.
                    const int64_t inPlace = static_cast<int32_t>(out.bytes.readLe32(reloc.offset));
                    const int64_t site    = static_cast<int64_t>(out.rva) + reloc.offset + static_cast<int64_t>(sizeof(uint32_t));
                    const int64_t value   = static_cast<int64_t>(targetRva) + inPlace + reloc.addend - site;
                    if (value < std::numeric_limits<int32_t>::min() || value > std::numeric_limits<int32_t>::max())
                    {
                        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_reloc_out_of_bounds);
                        return false;
                    }

                    out.bytes.writeLe32(reloc.offset, static_cast<uint32_t>(static_cast<int32_t>(value)));
                    break;
                }

                case LinkRelocKind::SecRel32:
                {
                    const auto target = symbols_.find(reloc.symbolName);
                    if (target == symbols_.end() || !out.bytes.containsRange(reloc.offset, sizeof(uint32_t)))
                    {
                        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_reloc_out_of_bounds);
                        return false;
                    }

                    const int64_t inPlace = std::bit_cast<int32_t>(out.bytes.readLe32(reloc.offset));
                    const int64_t value   = target->second.value + inPlace + reloc.addend;
                    if (value < 0 || value > UINT32_MAX)
                    {
                        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_reloc_out_of_bounds);
                        return false;
                    }

                    out.bytes.writeLe32(reloc.offset, static_cast<uint32_t>(value));
                    break;
                }

                case LinkRelocKind::GotRel32:
                    outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_coff_unsupported_reloc);
                    outDiag.addArgument(Diagnostic::ARG_VALUE, "GOT-relative");
                    outDiag.addArgument(Diagnostic::ARG_TARGET, src.name);
                    return false;
            }
        }
    }

    // Patch the import thunks now that .text and .idata RVAs are known.
    if (idataIndex_ >= 0)
    {
        const OutSection& text  = sections_[textIndex_];
        const OutSection& idata = sections_[idataIndex_];

        for (const ImportThunk& thunk : thunks_)
        {
            const uint32_t iatRva = idata.rva + thunk.iatSlotInIdata;
            const uint32_t site   = text.rva + thunk.textOffset;
            const int32_t  disp   = static_cast<int32_t>(iatRva) - static_cast<int32_t>(site + 6);

            sections_[textIndex_].bytes[thunk.textOffset + 0] = std::byte{0xFF};
            sections_[textIndex_].bytes[thunk.textOffset + 1] = std::byte{0x25};
            std::memcpy(sections_[textIndex_].bytes.data() + thunk.textOffset + 2, &disp, sizeof(disp));
        }

        // Fix up .idata internal RVAs.
        rebaseRvaFixups(sections_[idataIndex_].bytes, idataRvaFixups_, idata.rva);

        importDirRva_ += idata.rva;
        iatRva_ += idata.rva;
    }

    // Fix up the export directory: edata-internal RVAs and export-address-table symbol RVAs.
    if (edataIndex_ >= 0)
    {
        const OutSection& edata = sections_[edataIndex_];
        rebaseRvaFixups(sections_[edataIndex_].bytes, edataRvaFixups_, edata.rva);
        for (const auto& [offset, symbolName] : eatSymbolFixups_)
        {
            bool           found     = false;
            const uint32_t targetRva = resolveSymbolRva(found, symbolName);
            if (!found)
            {
                outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_export_symbol_not_found);
                outDiag.addArgument(Diagnostic::ARG_SYM, symbolName);
                return false;
            }
            sections_[edataIndex_].bytes.writeLe32(offset, targetRva);
        }
    }

    return true;
}

SWC_FORCE_INLINE void PEWriter::sortSectionsByRva(std::vector<uint32_t>& order) const
{
    std::ranges::iota(order, 0u);
    std::ranges::sort(order, [this](uint32_t left, uint32_t right) {
        return sections_[left].rva < sections_[right].rva;
    });
}

void PEWriter::compressEmbeddedDebugTable()
{
    for (OutSection& section : sections_)
    {
        if (section.name.view() != SymbolTable::IMAGE_SECTION || section.bytes.size() < SymbolTable::HEADER_SIZE)
            continue;
        if (section.bytes.readLe32(0) != SymbolTable::MAGIC || section.bytes.readLe32(4) != SymbolTable::VERSION_PLAIN)
            continue;

        ByteArray compressed = SymbolTable::packRuntimeSymbols(section.bytes);
        if (compressed.empty() || Math::alignUpU32(static_cast<uint32_t>(compressed.size()), FILE_ALIGNMENT) >= section.rawSize)
            continue;

        section.bytes = std::move(compressed);
        compactFileLayout();
        return;
    }
}

void PEWriter::compactFileLayout()
{
    std::vector<OutSection*> fileSections;
    fileSections.reserve(sections_.size());
    for (OutSection& section : sections_)
    {
        if (!section.isBss)
            fileSections.push_back(&section);
    }
    std::ranges::sort(fileSections, {}, &OutSection::fileOffset);

    uint32_t fileOffset = headersSize_;
    for (OutSection* section : fileSections)
    {
        section->fileOffset = fileOffset;
        section->rawSize    = Math::alignUpU32(static_cast<uint32_t>(section->bytes.size()), FILE_ALIGNMENT);
        fileOffset += section->rawSize;
    }
}

void PEWriter::buildBaseRelocations()
{
    if (baseRelocSites_.empty())
        return;

    // PE base relocations are grouped by 4 KiB page. Each entry stores the offset within
    // that page plus the relocation type; blocks are padded to an even uint16_t count.
    std::ranges::sort(baseRelocSites_);

    ByteArray reloc;
    size_t    i = 0;
    while (i < baseRelocSites_.size())
    {
        const uint32_t pageRva = baseRelocSites_[i] & ~0xFFFu;
        size_t         j       = i;
        while (j < baseRelocSites_.size() && (baseRelocSites_[j] & ~0xFFFu) == pageRva)
            ++j;

        const uint32_t entryCount = static_cast<uint32_t>(j - i);
        const bool     pad        = (entryCount % 2) != 0;
        const uint32_t blockSize  = sizeof(uint32_t) * 2 + (entryCount + (pad ? 1 : 0)) * sizeof(uint16_t);

        reloc.appendLe32(pageRva);
        reloc.appendLe32(blockSize);
        for (size_t k = i; k < j; ++k)
        {
            const uint16_t entry = static_cast<uint16_t>((PE::REL_BASED_DIR64 << 12) | (baseRelocSites_[k] & 0xFFF));
            reloc.appendLe16(entry);
        }
        if (pad)
            reloc.appendLe16(0);

        i = j;
    }

    OutSection relocSection;
    relocSection.name        = ".reloc";
    relocSection.bytes       = std::move(reloc);
    relocSection.virtualSize = static_cast<uint32_t>(relocSection.bytes.size());
    relocSection.align       = 4;
    relocIndex_              = static_cast<int32_t>(sections_.size());
    sections_.push_back(std::move(relocSection));
}

bool PEWriter::emit(ByteArray& outBytes, Diagnostic& outDiag)
{
    const bool isDll = image_->kind == LinkImageKind::SharedLibrary;

    // The .reloc section was appended after the initial layout; give it an RVA and file offset at
    // the very end of the image so it does not disturb the already-assigned sections. The header
    // size was reserved for it during assignLayout(), so RVAs remain stable.
    const uint32_t sectionCount = static_cast<uint32_t>(sections_.size());
    const uint32_t headersSize  = headersSize_;

    if (relocIndex_ >= 0)
    {
        uint32_t maxRvaEnd  = headersSize;
        uint32_t maxFileEnd = headersSize;
        for (int32_t i = 0; std::cmp_less(i, sections_.size()); ++i)
        {
            if (i == relocIndex_)
                continue;
            maxRvaEnd = std::max(maxRvaEnd, sections_[i].rva + Math::alignUpU32(sections_[i].virtualSize, SECTION_ALIGNMENT));
            if (!sections_[i].isBss)
                maxFileEnd = std::max(maxFileEnd, sections_[i].fileOffset + sections_[i].rawSize);
        }
        OutSection& relocSection = sections_[relocIndex_];
        relocSection.rva         = Math::alignUpU32(maxRvaEnd, SECTION_ALIGNMENT);
        relocSection.fileOffset  = maxFileEnd;
        relocSection.rawSize     = Math::alignUpU32(static_cast<uint32_t>(relocSection.bytes.size()), FILE_ALIGNMENT);
    }

    // Derive the image timestamp from the stable section content so identical rebuilds keep the
    // same runtime identity. The value is shared by the PE file header and debug-directory entry.
    uint32_t   imageHash = 2166136261u;
    const auto hashByte  = [&imageHash](const uint8_t value) {
        imageHash ^= value;
        imageHash *= 16777619u;
    };
    for (const OutSection& section : sections_)
    {
        for (const char value : section.name.view())
            hashByte(static_cast<uint8_t>(value));
        hashByte(0);
        for (const std::byte value : section.bytes)
            hashByte(std::to_integer<uint8_t>(value));
        for (int32_t shift = 0; shift < 32; shift += 8)
            hashByte(static_cast<uint8_t>(section.virtualSize >> shift));
    }
    timeDateStamp_ = imageHash;
    if (timeDateStamp_ == 0)
        timeDateStamp_ = 1;

    // Every section now has a final RVA/file offset: build the PDB and fill the debug-directory section.
    emitDebugInfo();

    // Patch resource payload RVAs now that the .rsrc section has an address.
    if (rsrcIndex_ >= 0)
    {
        OutSection& rs = sections_[rsrcIndex_];
        Win32OsPatcher::patchResourceSectionRvas(rs.bytes, rsrcRvaPatches_, rs.rva);
    }

    // Compute SizeOfImage and the entry point.
    uint32_t sizeOfImage = headersSize;
    for (const OutSection& section : sections_)
        sizeOfImage = std::max(sizeOfImage, section.rva + Math::alignUpU32(section.virtualSize, SECTION_ALIGNMENT));
    sizeOfImage = Math::alignUpU32(sizeOfImage, SECTION_ALIGNMENT);

    uint32_t entryRva = 0;
    if (!isDll)
    {
        bool found = false;
        entryRva   = resolveSymbolRva(found, image_->entrySymbol);
        if (!found)
        {
            outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_entry_point_not_found);
            outDiag.addArgument(Diagnostic::ARG_SYM, image_->entrySymbol);
            return false;
        }
    }

    // ---- Headers ----
    ByteArray file;
    file.resize(headersSize, std::byte{0});

    PE::DosHeader dos{};
    dos.e_magic  = PE::DOS_SIGNATURE;
    dos.e_lfanew = sizeof(PE::DosHeader);
    std::memcpy(file.data(), &dos, sizeof(dos));

    uint32_t           cursor      = sizeof(PE::DosHeader);
    constexpr uint32_t peSignature = PE::NT_SIGNATURE;
    std::memcpy(file.data() + cursor, &peSignature, sizeof(peSignature));
    cursor += sizeof(peSignature);

    PE::FileHeader fileHeader{};
    fileHeader.Machine              = PE::FILE_MACHINE_AMD64;
    fileHeader.NumberOfSections     = static_cast<uint16_t>(sectionCount);
    fileHeader.TimeDateStamp        = timeDateStamp_;
    fileHeader.SizeOfOptionalHeader = sizeof(PE::OptionalHeader64);
    fileHeader.Characteristics      = PE::FILE_EXECUTABLE_IMAGE | PE::FILE_LARGE_ADDRESS_AWARE;
    if (isDll)
        fileHeader.Characteristics |= PE::FILE_DLL;
    if (baseRelocSites_.empty())
        fileHeader.Characteristics |= PE::FILE_RELOCS_STRIPPED;
    std::memcpy(file.data() + cursor, &fileHeader, sizeof(fileHeader));
    cursor += sizeof(fileHeader);

    PE::OptionalHeader64 opt{};
    opt.Magic                       = PE::NT_OPTIONAL_HDR64_MAGIC;
    opt.MajorLinkerVersion          = static_cast<uint8_t>(SWC_VERSION); // the PE "linker version" is the producer/compiler version
    opt.MinorLinkerVersion          = static_cast<uint8_t>(SWC_REVISION);
    opt.AddressOfEntryPoint         = entryRva;
    opt.ImageBase                   = image_->imageBase;
    opt.SectionAlignment            = SECTION_ALIGNMENT;
    opt.FileAlignment               = FILE_ALIGNMENT;
    opt.MajorOperatingSystemVersion = 6;
    opt.MajorSubsystemVersion       = 6;
    opt.SizeOfImage                 = sizeOfImage;
    opt.SizeOfHeaders               = headersSize;
    opt.Subsystem                   = image_->win32.subsystem == LinkWin32Subsystem::Windows ? PE::SUBSYSTEM_WINDOWS_GUI : PE::SUBSYSTEM_WINDOWS_CUI;
    opt.DllCharacteristics          = PE::DLLCHARACTERISTICS_HIGH_ENTROPY_VA | PE::DLLCHARACTERISTICS_NX_COMPAT | PE::DLLCHARACTERISTICS_TERMINAL_SERVER_AWARE;
    if (!baseRelocSites_.empty())
        opt.DllCharacteristics |= PE::DLLCHARACTERISTICS_DYNAMIC_BASE;

    opt.SizeOfStackReserve  = image_->stackReserve ? image_->stackReserve : 0x100000;
    opt.SizeOfStackCommit   = image_->stackCommit ? image_->stackCommit : 0x1000;
    opt.SizeOfHeapReserve   = 0x100000;
    opt.SizeOfHeapCommit    = 0x1000;
    opt.NumberOfRvaAndSizes = PE::NUMBEROF_DIRECTORY_ENTRIES;

    // Compute sizes of code/initialized/uninitialized data for completeness.
    for (const OutSection& section : sections_)
    {
        const uint32_t vsize = Math::alignUpU32(section.virtualSize, SECTION_ALIGNMENT);
        if (section.name == ".text")
        {
            opt.SizeOfCode += section.rawSize;
            if (!opt.BaseOfCode)
                opt.BaseOfCode = section.rva;
        }
        else if (section.isBss)
            opt.SizeOfUninitializedData += vsize;
        else
            opt.SizeOfInitializedData += section.rawSize;
    }

    // Data directories.
    if (idataIndex_ >= 0)
    {
        opt.DataDirectory[PE::DIRECTORY_ENTRY_IMPORT].VirtualAddress = importDirRva_;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_IMPORT].Size           = importDirSize_;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_IAT].VirtualAddress    = iatRva_;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_IAT].Size              = iatSize_;
    }

    for (const OutSection& section : sections_)
    {
        if (section.name == ".pdata")
        {
            opt.DataDirectory[PE::DIRECTORY_ENTRY_EXCEPTION].VirtualAddress = section.rva;
            opt.DataDirectory[PE::DIRECTORY_ENTRY_EXCEPTION].Size           = section.virtualSize;
        }
        else if (section.name == ".edata")
        {
            opt.DataDirectory[PE::DIRECTORY_ENTRY_EXPORT].VirtualAddress = section.rva;
            opt.DataDirectory[PE::DIRECTORY_ENTRY_EXPORT].Size           = section.virtualSize;
        }
    }

    if (relocIndex_ >= 0)
    {
        opt.DataDirectory[PE::DIRECTORY_ENTRY_BASERELOC].VirtualAddress = sections_[relocIndex_].rva;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_BASERELOC].Size           = sections_[relocIndex_].virtualSize;
    }

    if (debugDirSize_ > 0)
    {
        opt.DataDirectory[PE::DIRECTORY_ENTRY_DEBUG].VirtualAddress = debugDirRva_;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_DEBUG].Size           = debugDirSize_;
    }

    // The MSVC runtime defines this symbol as the loader's TLS directory.
    if (const auto tls = symbols_.find("_tls_used"); tls != symbols_.end())
    {
        const OutSection& section = sections_[tls->second.sectionIndex];
        if (!section.bytes.containsRange(tls->second.value, sizeof(PE::TlsDirectory64)))
        {
            outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_external_failed);
            outDiag.addArgument(Diagnostic::ARG_PATH, image_->moduleName);
            outDiag.addArgument(Diagnostic::ARG_BECAUSE, "TLS directory '_tls_used' extends past its section");
            return false;
        }

        opt.DataDirectory[PE::DIRECTORY_ENTRY_TLS].VirtualAddress = section.rva + tls->second.value;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_TLS].Size           = sizeof(PE::TlsDirectory64);
    }

    if (rsrcIndex_ >= 0)
    {
        opt.DataDirectory[PE::DIRECTORY_ENTRY_RESOURCE].VirtualAddress = sections_[rsrcIndex_].rva;
        opt.DataDirectory[PE::DIRECTORY_ENTRY_RESOURCE].Size           = sections_[rsrcIndex_].virtualSize;
    }

    std::memcpy(file.data() + cursor, &opt, sizeof(opt));
    cursor += sizeof(opt);

    // Section table. The PE spec requires the section headers to be sorted by ascending virtual
    // address; the working set is kept in resolution order, so emit a virtual-address-sorted view.
    std::vector<uint32_t> headerOrder(sections_.size());
    sortSectionsByRva(headerOrder);
    for (const uint32_t sectionIdx : headerOrder)
    {
        const OutSection& section = sections_[sectionIdx];
        PE::SectionHeader header{};
        std::memcpy(header.Name, section.name.data(), std::min<size_t>(section.name.size(), PE::SIZEOF_SHORT_NAME));
        header.Misc.VirtualSize = section.virtualSize;
        header.VirtualAddress   = section.rva;
        header.SizeOfRawData    = section.rawSize;
        header.PointerToRawData = section.isBss ? 0 : section.fileOffset;
        header.Characteristics  = sectionCharacteristics(section.name.view());
        std::memcpy(file.data() + cursor, &header, sizeof(header));
        cursor += sizeof(header);
    }

    // ---- Section bodies ----
    uint32_t imageEnd = headersSize;
    for (const OutSection& section : sections_)
    {
        if (section.isBss || section.bytes.empty())
            continue;
        imageEnd = std::max(imageEnd, section.fileOffset + section.rawSize);
    }
    file.resize(imageEnd, std::byte{0});
    for (const OutSection& section : sections_)
    {
        if (section.isBss || section.bytes.empty())
            continue;
        std::memcpy(file.data() + section.fileOffset, section.bytes.data(), section.bytes.size());
    }

    outBytes = std::move(file);
    return true;
}

bool PEWriter::debugInfoEnabled() const
{
    return debugInfo_ != nullptr && debugInfo_->enabled && !debugInfo_->empty() && !pdbPath_.empty();
}

// Reserves a section large enough to hold the debug directory entry plus its RSDS CodeView record. The
// bytes are filled in by emitDebugInfo() once the image layout (and therefore the record's own RVA) is
// known, but the section must exist before layout so it is assigned an address.
void PEWriter::reserveDebugDirectorySection()
{
    if (!debugInfoEnabled())
        return;

    const Utf8         pdbPathStr        = nativePdbPathString(pdbPath_);
    const uint32_t     rsdsSize          = 4 + 16 + 4 + static_cast<uint32_t>(pdbPathStr.size()) + 1;
    constexpr uint32_t debugDirEntrySize = 28; // sizeof(IMAGE_DEBUG_DIRECTORY)
    constexpr uint32_t featDataSize      = 20; // IMAGE_DEBUG_TYPE_VC_FEATURE payload (5 x u32 counts)

    // Two directory entries (CodeView + VC_FEATURE) followed by their data blobs, matching MSVC layout.
    OutSection section;
    section.name = ".debug";
    section.bytes.assign(2 * debugDirEntrySize + rsdsSize + featDataSize, std::byte{0});
    section.virtualSize = static_cast<uint32_t>(section.bytes.size());
    section.align       = 4;
    debugDirIndex_      = static_cast<int32_t>(sections_.size());
    sections_.push_back(std::move(section));
}

// Reserves the Win32 resource directory. Payload RVAs are patched in emit() once the section's address is known.
bool PEWriter::reserveResourceSection(Diagnostic& outDiag)
{
    Win32ResourceSection resourceSection;
    if (!Win32OsPatcher::buildResourceSection(resourceSection, outDiag, *image_))
        return false;
    if (resourceSection.bytes.empty())
        return true;

    OutSection section;
    section.name        = ".rsrc";
    section.bytes       = std::move(resourceSection.bytes);
    section.virtualSize = static_cast<uint32_t>(section.bytes.size());
    section.align       = 4;
    rsrcIndex_          = static_cast<int32_t>(sections_.size());
    rsrcRvaPatches_     = std::move(resourceSection.rvaPatches);
    sections_.push_back(std::move(section));
    return true;
}

namespace
{
    // Looks up each symbol's final placement in the writer's own symbol map, and places it with the
    // segment and RVA of its section; resolves global data by its section name + offset.
    template<typename SymbolLocMap>
    struct PeSymbolResolver final : PdbWriter::SymbolResolver
    {
        const SymbolLocMap*                               symbols = nullptr;
        std::span<const uint32_t>                         segmentOf;
        std::span<const uint32_t>                         sectionRva;
        const std::unordered_map<Utf8, PdbSymbolAddress>* sections = nullptr;

        PdbSymbolAddress resolve(const Utf8& name) const override
        {
            const auto it = symbols->find(name);
            if (it == symbols->end())
                return {};

            PdbSymbolAddress addr;
            addr.found   = true;
            addr.segment = static_cast<uint16_t>(segmentOf[it->second.sectionIndex]);
            addr.offset  = it->second.value;
            addr.rva     = sectionRva[it->second.sectionIndex] + it->second.value;
            return addr;
        }

        PdbSymbolAddress resolveSection(const Utf8& sectionName, const uint32_t offset) const override
        {
            const auto it = sections->find(sectionName);
            if (it == sections->end())
                return {};
            PdbSymbolAddress addr = it->second;
            addr.offset += offset;
            addr.rva += offset;
            return addr;
        }
    };
}

void PEWriter::emitDebugInfo()
{
    if (!debugInfoEnabled() || debugDirIndex_ < 0)
        return;

    // Build the section -> 1-based segment map in the same RVA-sorted order the PE section table uses, and
    // the matching PdbSectionInfo list so the PDB's section headers match the image exactly.
    std::vector<uint32_t> order(sections_.size());
    sortSectionsByRva(order);

    std::vector<uint32_t>       segmentOf(sections_.size(), 0);
    std::vector<uint32_t>       sectionRva(sections_.size(), 0);
    std::vector<PdbSectionInfo> pdbSections;
    pdbSections.reserve(sections_.size());
    for (size_t pos = 0; pos < order.size(); ++pos)
    {
        const uint32_t    idx = order[pos];
        const OutSection& s   = sections_[idx];
        segmentOf[idx]        = static_cast<uint32_t>(pos + 1);
        sectionRva[idx]       = s.rva;

        PdbSectionInfo info;
        info.name            = s.name;
        info.rva             = s.rva;
        info.virtualSize     = s.virtualSize;
        info.rawSize         = s.rawSize;
        info.fileOffset      = s.isBss ? 0 : s.fileOffset;
        info.characteristics = sectionCharacteristics(s.name.view());
        pdbSections.push_back(std::move(info));
    }

    std::unordered_map<Utf8, PdbSymbolAddress> sectionAddresses;
    for (size_t idx = 0; idx < sections_.size(); ++idx)
    {
        PdbSymbolAddress addr;
        addr.found   = true;
        addr.segment = static_cast<uint16_t>(segmentOf[idx]);
        addr.offset  = 0;
        addr.rva     = sectionRva[idx];
        sectionAddresses.emplace(sections_[idx].name, addr);
    }

    PeSymbolResolver<decltype(symbols_)> resolver;
    resolver.symbols    = &symbols_;
    resolver.segmentOf  = segmentOf;
    resolver.sectionRva = sectionRva;
    resolver.sections   = &sectionAddresses;

    std::array<uint8_t, 16> guid{};
    uint32_t                age        = 0;
    uint32_t                signature  = 0;
    const Utf8              pdbPathStr = nativePdbPathString(pdbPath_);
    PdbWriter::build(*outPdbBytes_, guid, age, signature, *debugInfo_, pdbSections, resolver, image_->moduleName, pdbPathStr);

    // Fill the reserved debug-directory section. Emit CodeView (the RSDS record pointing at the PDB)
    // and VC_FEATURE (feature counts) followed by their data blobs in the same section.
    OutSection&        section    = sections_[debugDirIndex_];
    constexpr uint32_t entrySize  = 28;
    constexpr uint32_t entryCount = 2;
    constexpr uint32_t dirSize    = entrySize * entryCount;

    ByteArray rsds;
    rsds.appendLe32(0x53445352u); // "RSDS"
    for (const uint8_t b : guid)
        rsds.pushBack(static_cast<std::byte>(b));
    rsds.appendLe32(age);
    for (const char ch : pdbPathStr.view())
        rsds.pushBack(static_cast<std::byte>(ch));
    rsds.pushBack(std::byte{0});

    // VC_FEATURE payload: Pre-VC++11 / C-C++ / GS / sdl / guardN counts. swc applies none of these
    // hardening passes, so the counts are zero: a valid, honest entry.
    constexpr uint32_t featDataSize = 20;
    ByteArray          feat(featDataSize, std::byte{0});

    const uint32_t rsdsRva  = section.rva + dirSize;
    const uint32_t rsdsFile = section.fileOffset + dirSize;
    const uint32_t featRva  = rsdsRva + static_cast<uint32_t>(rsds.size());
    const uint32_t featFile = rsdsFile + static_cast<uint32_t>(rsds.size());

    constexpr uint32_t kImageDebugTypeVcFeature = 12;

    const auto appendDirEntry = [&](ByteArray& out, uint32_t type, uint32_t size, uint32_t rva, uint32_t fileOff) {
        out.appendLe32(0);              // Characteristics
        out.appendLe32(timeDateStamp_); // TimeDateStamp (matches the PE file header)
        out.appendLe16(0);              // MajorVersion
        out.appendLe16(0);              // MinorVersion
        out.appendLe32(type);
        out.appendLe32(size);
        out.appendLe32(rva);
        out.appendLe32(fileOff);
    };

    ByteArray dir;
    appendDirEntry(dir, PE::DEBUG_TYPE_CODEVIEW, static_cast<uint32_t>(rsds.size()), rsdsRva, rsdsFile);
    appendDirEntry(dir, kImageDebugTypeVcFeature, featDataSize, featRva, featFile);

    SWC_ASSERT(section.bytes.size() >= dirSize + rsds.size() + feat.size());
    std::memcpy(section.bytes.data(), dir.data(), dir.size());
    std::memcpy(section.bytes.data() + dirSize, rsds.data(), rsds.size());
    std::memcpy(section.bytes.data() + dirSize + rsds.size(), feat.data(), feat.size());

    debugDirRva_  = section.rva;
    debugDirSize_ = dirSize;
}

bool PEWriter::writeImage(ByteArray& outBytes, ByteArray& outPdbBytes, Diagnostic& outDiag, const LinkImage& image, const LinkDebugInfo& debugInfo, const fs::path& pdbPath)
{
    image_       = &image;
    debugInfo_   = &debugInfo;
    pdbPath_     = pdbPath;
    outPdbBytes_ = &outPdbBytes;

    // Pipeline order is important: synthetic sections must exist before layout; base
    // relocations need absolute reloc sites collected by applyRelocations; debug/resource
    // records need their final RVAs and are filled during emit().
    // Copy image sections into the working set, recording the index map and special sections.
    sections_.reserve(image_->sections.size() + 4);
    imageToOut_.resize(image_->sections.size());
    for (size_t i = 0; i < image_->sections.size(); ++i)
    {
        const LinkSection& src = image_->sections[i];
        OutSection         out;
        out.name        = src.name;
        out.bytes       = src.bytes;
        out.isBss       = src.isUninit();
        out.virtualSize = src.virtualSize();
        out.align       = src.align;
        imageToOut_[i]  = static_cast<uint32_t>(sections_.size());
        if (src.name == ".text")
            textIndex_ = static_cast<int32_t>(sections_.size());
        sections_.push_back(std::move(out));
    }

    for (const LinkSymbol& symbol : image_->symbols)
        symbols_[symbol.name] = {imageToOut_[symbol.sectionIndex], symbol.value};

    if (textIndex_ < 0)
    {
        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_no_text_section);
        return false;
    }

    foldIdenticalUnwindInfo();

    buildImports();
    buildExports();
    reserveDebugDirectorySection();
    if (!reserveResourceSection(outDiag))
        return false;
    assignLayout();

    if (!applyRelocations(outDiag))
        return false;
    if (!sortExceptionDirectory(outDiag))
        return false;

    compressEmbeddedDebugTable();
    buildBaseRelocations();

    return emit(outBytes, outDiag);
}

bool PEWriter::sortExceptionDirectory(Diagnostic& outDiag)
{
    const auto table = std::ranges::find(sections_, ".pdata", &OutSection::name);
    if (table == sections_.end() || table->bytes.empty())
        return true;
    if (table->bytes.size() % sizeof(PE::RuntimeFunction))
    {
        outDiag = Diagnostic::get(DiagnosticId::cmd_err_link_external_failed);
        outDiag.addArgument(Diagnostic::ARG_PATH, image_->moduleName);
        outDiag.addArgument(Diagnostic::ARG_BECAUSE, "PE exception directory does not contain whole function records");
        return false;
    }

    // Archive member order need not match code address order. Windows searches
    // this table by the begin RVA after the relocations have been applied.
    std::vector<PE::RuntimeFunction> records(table->bytes.size() / sizeof(PE::RuntimeFunction));
    std::memcpy(records.data(), table->bytes.data(), table->bytes.size());
    if (!std::ranges::is_sorted(records, {}, &PE::RuntimeFunction::BeginAddress))
    {
        std::ranges::stable_sort(records, {}, &PE::RuntimeFunction::BeginAddress);
        std::memcpy(table->bytes.data(), records.data(), table->bytes.size());
    }
    return true;
}

bool PEWriter::buildStaticArchive(ByteArray& outBytes, Diagnostic& outDiag, const std::vector<LinkArchiveMember>& members)
{
    return buildCoffStaticArchive(outBytes, outDiag, members);
}

bool PEWriter::buildImportLibrary(ByteArray& outBytes, Diagnostic& outDiag, std::string_view dllFileName, const std::vector<Utf8>& exportNames)
{
    return buildCoffImportLibrary(outBytes, outDiag, dllFileName, exportNames);
}

SWC_END_NAMESPACE();
