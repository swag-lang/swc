#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

// Where the DOS header records the file offset of the PE signature.
const PeLfanewOffset = 0x3C_u64

// Size of the file header a PE signature is followed by.
const PeFileHeaderSize = 20_u64

// Size of one section header.
const PeSectionHeaderSize = 40_u64

// Size of one symbol table record in a COFF object.
private const PeSymbolSize = 18_u64

// One section, kept for the address translation every data directory needs.
struct PeSection
{
    name:        String
    virtualSize: u32
    virtualAddr: u32
    rawSize:     u32
    rawOffset:   u32
}

// Address translation for one PE image.
//
// Everything a directory points at is a load-time address, and every byte the report reads is at a
// file offset. Sections are the only thing relating the two, so they are collected first and every
// later structure is reached through this.
struct PeLayout
{
    sections:      Array!{PeSection}
    sizeOfHeaders: u32
    imageBase:     u64
    is64:          bool
    subsystem:     u16
}

impl PeLayout
{
    // Returns the file offset an address holds its bytes at, or `Swag.U64.Max` when nothing does.
    mtd const offsetOf(rva: u32)->u64
    {
        if not rva
        {
            return Swag.U64.Max
        }

        for section in .sections
        {
            let span = section.virtualSize ? section.virtualSize : section.rawSize
            if rva < section.virtualAddr or rva - section.virtualAddr >= span
            {
                continue
            }

            // A section can declare more memory than it stores, and the excess is zero-filled at
            // load time. There is no byte in the file to point at, so the caller is told.
            let delta = cast(u64, rva - section.virtualAddr)
            if delta >= cast(u64, section.rawSize)
            {
                return Swag.U64.Max
            }

            return cast(u64, section.rawOffset) + delta
        }

        // The headers are mapped where they are stored, which is how a directory can address them.
        if rva < .sizeOfHeaders
        {
            return cast(u64, rva)
        }

        return Swag.U64.Max
    }

    // Returns the name of the section an address falls in, or an empty name when it falls outside.
    mtd const sectionNameOf(rva: u32)->string
    {
        for section in .sections
        {
            let span = section.virtualSize ? section.virtualSize : section.rawSize
            if rva >= section.virtualAddr and rva - section.virtualAddr < span
            {
                return section.name
            }
        }

        return ""
    }

    // Returns the size of one address as it is stored in this image.
    mtd const pointerSize()->u64 => .is64 ? 8 : 4
}

// Returns the processor a COFF machine identifier names.
//
// These are proper names rather than prose, so they read the same in every language.
func peMachineName(value: u16)->string
{
    switch value
    {
    case 0x0000: return "any"
    case 0x014C: return "Intel 386"
    case 0x0162: return "MIPS R3000"
    case 0x0166: return "MIPS little endian"
    case 0x0169: return "MIPS WCE v2"
    case 0x01A2: return "Hitachi SH3"
    case 0x01A6: return "Hitachi SH4"
    case 0x01C0: return "ARM"
    case 0x01C2: return "ARM Thumb"
    case 0x01C4: return "ARM Thumb-2"
    case 0x01F0: return "PowerPC"
    case 0x0200: return "Intel Itanium"
    case 0x0266: return "MIPS16"
    case 0x0284: return "Alpha 64"
    case 0x5032: return "RISC-V 32"
    case 0x5064: return "RISC-V 64"
    case 0x6232: return "LoongArch 32"
    case 0x6264: return "LoongArch 64"
    case 0x8664: return "x64"
    case 0xA641: return "ARM64EC"
    case 0xA64E: return "ARM64X"
    case 0xAA64: return "ARM64"
    case 0xC0EE: return "CEE"
    }

    return "?"
}

// Returns the environment a subsystem identifier names.
func peSubsystemName(value: u16)->string
{
    switch value
    {
    case 1:  return "native"
    case 2:  return "Windows GUI"
    case 3:  return "Windows console"
    case 5:  return "OS/2 console"
    case 7:  return "POSIX console"
    case 8:  return "Windows 9x driver"
    case 9:  return "Windows CE GUI"
    case 10: return "EFI application"
    case 11: return "EFI boot service driver"
    case 12: return "EFI runtime driver"
    case 13: return "EFI ROM"
    case 14: return "Xbox"
    case 16: return "Windows boot application"
    }

    return "?"
}

// Returns the names of the image-wide properties a file header declares.
func peCharacteristicsText(value: u32)->String
{
    let names = [FlagName{0x0001, "RELOCS_STRIPPED"},
                 FlagName{0x0002, "EXECUTABLE_IMAGE"},
                 FlagName{0x0004, "LINE_NUMS_STRIPPED"},
                 FlagName{0x0008, "LOCAL_SYMS_STRIPPED"},
                 FlagName{0x0010, "AGGRESSIVE_WS_TRIM"},
                 FlagName{0x0020, "LARGE_ADDRESS_AWARE"},
                 FlagName{0x0080, "BYTES_REVERSED_LO"},
                 FlagName{0x0100, "32BIT_MACHINE"},
                 FlagName{0x0200, "DEBUG_STRIPPED"},
                 FlagName{0x0400, "REMOVABLE_RUN_FROM_SWAP"},
                 FlagName{0x0800, "NET_RUN_FROM_SWAP"},
                 FlagName{0x1000, "SYSTEM"},
                 FlagName{0x2000, "DLL"},
                 FlagName{0x4000, "UP_SYSTEM_ONLY"},
                 FlagName{0x8000, "BYTES_REVERSED_HI"}]
    return flagsText(cast(u64, value), names)
}

// Returns the names of the loader policies an optional header opts into.
func peDllCharacteristicsText(value: u16)->String
{
    let names = [FlagName{0x0020, "HIGH_ENTROPY_VA"},
                 FlagName{0x0040, "DYNAMIC_BASE"},
                 FlagName{0x0080, "FORCE_INTEGRITY"},
                 FlagName{0x0100, "NX_COMPAT"},
                 FlagName{0x0200, "NO_ISOLATION"},
                 FlagName{0x0400, "NO_SEH"},
                 FlagName{0x0800, "NO_BIND"},
                 FlagName{0x1000, "APPCONTAINER"},
                 FlagName{0x2000, "WDM_DRIVER"},
                 FlagName{0x4000, "GUARD_CF"},
                 FlagName{0x8000, "TERMINAL_SERVER_AWARE"}]
    return flagsText(cast(u64, value), names)
}

// Returns the names of the properties one section declares.
func peSectionFlagsText(value: u32)->String
{
    let names = [FlagName{0x00000008, "TYPE_NO_PAD"},
                 FlagName{0x00000020, "CNT_CODE"},
                 FlagName{0x00000040, "CNT_INITIALIZED_DATA"},
                 FlagName{0x00000080, "CNT_UNINITIALIZED_DATA"},
                 FlagName{0x00000200, "LNK_INFO"},
                 FlagName{0x00000800, "LNK_REMOVE"},
                 FlagName{0x00001000, "LNK_COMDAT"},
                 FlagName{0x00008000, "GPREL"},
                 FlagName{0x01000000, "LNK_NRELOC_OVFL"},
                 FlagName{0x02000000, "MEM_DISCARDABLE"},
                 FlagName{0x04000000, "MEM_NOT_CACHED"},
                 FlagName{0x08000000, "MEM_NOT_PAGED"},
                 FlagName{0x10000000, "MEM_SHARED"},
                 FlagName{0x20000000, "MEM_EXECUTE"},
                 FlagName{0x40000000, "MEM_READ"},
                 FlagName{0x80000000, "MEM_WRITE"}]

    // The alignment of a section is a small enumeration packed into four bits of the same field, so
    // it is read out before the rest is spelled as flags.
    var result = flagsText(cast(u64, value) & ~0x00F00000_u64, names)
    let align  = (value >> 20) & 0xF
    if align
    {
        if not result.isEmpty()
        {
            result += " | "
        }

        let text = Format.toString("ALIGN_%_BYTES", 1_u32 << (align - 1))
        result += text
    }

    return result
}

// Returns the name of the data directory stored at `index`, as the specification writes it.
func peDirectoryName(index: u64)->string
{
    const Names = ["Export", "Import", "Resource", "Exception", "Certificate", "BaseRelocation",
                   "Debug", "Architecture", "GlobalPtr", "TLS", "LoadConfig", "BoundImport",
                   "IAT", "DelayImport", "COMDescriptor", "Reserved"]
    if index >= Names.count
    {
        return "?"
    }

    return Names[index]
}

// Returns what a debug directory entry carries.
func peDebugTypeName(value: u32)->string
{
    switch value
    {
    case 1:  return "COFF"
    case 2:  return "CODEVIEW"
    case 3:  return "FPO"
    case 4:  return "MISC"
    case 5:  return "EXCEPTION"
    case 6:  return "FIXUP"
    case 7:  return "OMAP_TO_SRC"
    case 8:  return "OMAP_FROM_SRC"
    case 9:  return "BORLAND"
    case 11: return "CLSID"
    case 12: return "VC_FEATURE"
    case 13: return "POGO"
    case 14: return "ILTCG"
    case 16: return "REPRO"
    case 17: return "EMBEDDED_PORTABLE_PDB"
    case 19: return "PDBCHECKSUM"
    case 20: return "EX_DLLCHARACTERISTICS"
    }

    return "UNKNOWN"
}

// Returns the standard name of a resource type, or an empty name for an application-defined one.
func peResourceTypeName(value: u32)->string
{
    switch value
    {
    case 1:  return "CURSOR"
    case 2:  return "BITMAP"
    case 3:  return "ICON"
    case 4:  return "MENU"
    case 5:  return "DIALOG"
    case 6:  return "STRING"
    case 7:  return "FONTDIR"
    case 8:  return "FONT"
    case 9:  return "ACCELERATOR"
    case 10: return "RCDATA"
    case 11: return "MESSAGETABLE"
    case 12: return "GROUP_CURSOR"
    case 14: return "GROUP_ICON"
    case 16: return "VERSION"
    case 17: return "DLGINCLUDE"
    case 19: return "PLUGPLAY"
    case 20: return "VXD"
    case 21: return "ANICURSOR"
    case 22: return "ANIICON"
    case 23: return "HTML"
    case 24: return "MANIFEST"
    }

    return ""
}

// Returns whether the file begins with a DOS header that leads to a PE signature.
func isPeImage(image: *BinaryImage)->bool
{
    if not image.matches(0, "MZ")
    {
        return false
    }

    let peOffset = cast(u64, image.u32At(PeLfanewOffset))
    return image.matches(peOffset, "PE\0\0")
}

// Returns whether the file begins with a COFF file header rather than a complete image.
//
// An object file carries no signature, so it is recognized by a machine identifier its section
// count and header size agree with. Everything checked here is what a linker itself checks.
func isCoffObject(image: *BinaryImage)->bool
{
    if image.bytes.count < PeFileHeaderSize
    {
        return false
    }

    let machine = image.u16At(0)
    if machine != 0x014C and
       machine != 0x8664 and
       machine != 0xAA64 and
       machine != 0x01C0 and
       machine != 0x01C4 and
       machine != 0xA641
    {
        return false
    }

    if image.u16At(16) != 0
    {
        return false
    }

    let sections = cast(u64, image.u16At(2))
    return sections != 0 and PeFileHeaderSize + sections * PeSectionHeaderSize <= image.bytes.count
}

// The parts of a file header the rest of the report needs.
private struct PeFileHeaderInfo
{
    machine:         u16
    sectionCount:    u16
    optionalSize:    u64
    characteristics: u32
    symbolTable:     u64
    symbolCount:     u64
}

// Adds everything a PE image says about itself, from its DOS header to its last data directory.
func reportPeImage(image: *BinaryImage, report: *Report)
    where ends report.overview.sections
    where ends report.overview.identity
    where ends report.summary
    where ends report.formatName
    where ends report.rows
    where ends report.overview.libraries
{
    image.bigEndian = false

    let peOffset = cast(u64, image.u32At(PeLfanewOffset))
    reportPeDosHeader(image, report, peOffset)
    reportPeRichHeader(image, report, peOffset)

    let header   = reportPeFileHeader(image, report, peOffset + 4)
    let optional = peOffset + 4 + PeFileHeaderSize

    var layout: PeLayout
    reportPeOptionalHeader(image, report, optional, header.optionalSize, ref layout)
    reportPeSections(image, report, optional + header.optionalSize, header.sectionCount, ref layout)

    reportPeExports(image, report, ref layout)
    reportPeImports(image, report, ref layout)
    reportPeDelayImports(image, report, ref layout)
    reportPeResources(image, report, ref layout)
    reportPeDebug(image, report, ref layout)
    reportPeExceptions(image, report, ref layout)
    reportPeRelocations(image, report, ref layout)
    reportPeTls(image, report, ref layout)
    reportPeLoadConfig(image, report, ref layout)
    reportPeClr(image, report, ref layout)
    reportPeCertificates(image, report, ref layout)

    let texts = texts()
    var kind: string
    if header.characteristics & 0x2000
    {
        kind = "DLL"
    }
    else if header.characteristics & 0x1000
    {
        kind = "SYS"
    }
    else
    {
        kind = "EXE"
    }

    let sections = countText(cast(u64, header.sectionCount), texts.word_Section, texts.word_Sections)
    report.formatName = layout.is64 ? "PE32+" : "PE32"
    report.summary    = Format.toString("% · % · % · %", report.formatName, kind, peMachineName(header.machine), sections)

    // The page names a program by the interface it runs in, and a library by what it is.
    let signed        = peDirectory(image, ref layout, 4).size != 0
    with let overview = ref report.overview
    {
        .identity.add(report.formatName)
        .identity.add(peMachineName(header.machine))
        .identity.add(kind == "EXE" ? peSubsystemName(layout.subsystem) : kind)
        if signed
        {
            .identity.add(texts.pe_Signed)
        }

        for section in layout.sections where section.rawSize
        {
            .sections.add({section.name, cast(u64, section.rawSize)})
        }
    }
}

// Adds the sections and symbols of a COFF object, which carries no image header of its own.
func reportCoffObject(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    image.bigEndian = false

    let header = reportPeFileHeader(image, report, 0)

    var layout: PeLayout
    layout.is64 = header.machine == 0x8664 or header.machine == 0xAA64 or header.machine == 0xA641
    reportPeSections(image, report, PeFileHeaderSize + header.optionalSize, header.sectionCount, ref layout)
    reportCoffSymbols(image, report, header.symbolTable, header.symbolCount)

    let texts    = texts()
    let sections = countText(cast(u64, header.sectionCount), texts.word_Section, texts.word_Sections)
    report.formatName = "COFF"
    report.summary    = Format.toString("COFF · % · %", peMachineName(header.machine), sections)
}

// Reports the MS-DOS header and the message of the stub program between it and the PE signature at
// `peOffset`.
private func reportPeDosHeader(image: *BinaryImage, report: *Report, peOffset: u64)
{
    let texts = texts()
    let magic = image.fixedTextAt(0, 2)

    report.beginGroup(texts.pe_DosHeader, magic, texts.pe_DosSignature, offset: 0, length: 64, open: true)
    report.numField(2, 2, "e_cblp", cast(u64, image.u16At(2)))
    report.numField(4, 2, "e_cp", cast(u64, image.u16At(4)))
    report.numField(6, 2, "e_crlc", cast(u64, image.u16At(6)))
    report.numField(8, 2, "e_cparhdr", cast(u64, image.u16At(8)))
    report.hexField(10, 2, "e_minalloc", cast(u64, image.u16At(10)))
    report.hexField(12, 2, "e_maxalloc", cast(u64, image.u16At(12)))

    let stack = Format.toString("%:%", hexText(cast(u64, image.u16At(14)), 4), hexText(cast(u64, image.u16At(16)), 4))
    report.field(14, 4, "e_ss:e_sp", stack)
    report.hexField(18, 2, "e_csum", cast(u64, image.u16At(18)))

    let entry = Format.toString("%:%", hexText(cast(u64, image.u16At(22)), 4), hexText(cast(u64, image.u16At(20)), 4))
    report.field(20, 4, "e_cs:e_ip", entry)
    report.hexField(24, 2, "e_lfarlc", cast(u64, image.u16At(24)))
    report.numField(26, 2, "e_ovno", cast(u64, image.u16At(26)))
    report.hexField(36, 2, "e_oemid", cast(u64, image.u16At(36)))
    report.hexField(38, 2, "e_oeminfo", cast(u64, image.u16At(38)))
    report.hexField(PeLfanewOffset, 4, "e_lfanew", peOffset, texts.pe_DosLfanew)

    // The stub is the program a DOS box would have run, and in every modern image it exists only to
    // print one sentence. That sentence is the readable part, so it is what the report shows.
    let stub = peDosStubText(image, peOffset)
    if not stub.isEmpty()
    {
        report.field(64, peOffset > 64 ? peOffset - 64 : 0, texts.pe_DosStub, stub, texts.pe_DosStubDesc)
    }

    report.endGroup()
}

// Returns the sentence the DOS stub prints, found by the `$` its printing service stops at.
private func peDosStubText(image: *BinaryImage, peOffset: u64)->String
{
    let limit = Math.min(peOffset, image.bytes.count)
    var start = Swag.U64.Max

    for index in 64 until limit
    {
        let value = image.bytes[index]
        if value >= 'A'_u8 and value <= 'Z'_u8
        {
            start = index
            break
        }
    }

    if start == Swag.U64.Max
    {
        return {}
    }

    var end = start
    while end < limit and image.bytes[end] != '$'_u8 and image.bytes[end] >= 9
    {
        end += 1
    }

    if end - start < 8
    {
        return {}
    }

    var text: Array!{u8}
    for index in start until end
    {
        let value = image.bytes[index]
        text.add(value >= 32 and value < 127 ? value : ' '_u8)
    }

    return Latin1.trim(cast(string, text.toSlice()))
}

// Adds the toolchain fingerprint Microsoft linkers leave between the DOS stub and the PE signature.
//
// Nothing reads this at run time and no tool writes it down, yet it records every compiler, linker
// and assembler version that contributed to the image, and how many objects each of them produced.
// It is the single most telling thing an executable carries about how it was built.
private func reportPeRichHeader(image: *BinaryImage, report: *Report, peOffset: u64)
{
    let limit  = Math.min(peOffset, image.bytes.count)
    var richAt = Swag.U64.Max
    var scan   = 64_u64

    while scan + 8 <= limit
    {
        if image.matches(scan, "Rich")
        {
            richAt = scan
            break
        }

        scan += 4
    }

    if richAt == Swag.U64.Max
    {
        return
    }

    // The block is written backwards from `Rich`, and its start is the only place where the stored
    // word decodes to `DanS`, so the key is what finds it.
    let key     = image.u32At(richAt + 4)
    var startAt = Swag.U64.Max
    scan = 64
    while scan + 4 <= richAt
    {
        if (image.u32At(scan) ^ key) == 0x536E6144
        {
            startAt = scan
            break
        }

        scan += 4
    }

    if startAt == Swag.U64.Max
    {
        return
    }

    let texts = texts()
    let first = startAt + 16
    let count = first < richAt ? (richAt - first) / 8 : 0
    let tools = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.pe_Rich, tools, texts.pe_RichDesc, offset: startAt, length: richAt + 8 - startAt)
    report.hexField(richAt + 4, 4, "checksum", cast(u64, key), texts.pe_RichKey)

    let shown = Math.min(count, ListLimit)
    for index in shown
    {
        let at      = first + index * 8
        let comp    = image.u32At(at) ^ key
        let uses    = image.u32At(at + 4) ^ key
        let label   = Format.toString(texts.pe_RichTool, comp >> 16, comp & 0xFFFF)
        let objects = countText(cast(u64, uses), texts.word_Object, texts.word_Objects)
        report.field(at, 8, label, objects)
    }

    report.listCut(shown, count)
    report.endGroup()
}

// Reports the COFF file header and returns the fields the rest of the parse needs: machine, section
// count, symbol table and optional header size.
private func reportPeFileHeader(image: *BinaryImage, report: *Report, at: u64)->PeFileHeaderInfo
{
    with var result: #returntype
    {
        .machine         = image.u16At(at)
        .sectionCount    = image.u16At(at + 2)
        .symbolTable     = cast(u64, image.u32At(at + 8))
        .symbolCount     = cast(u64, image.u32At(at + 12))
        .optionalSize    = cast(u64, image.u16At(at + 16))
        .characteristics = cast(u32, image.u16At(at + 18))
    }

    let texts = texts()
    let stamp = epochText(cast(u64, image.u32At(at + 4)))
    let flags = peCharacteristicsText(result.characteristics)

    report.beginGroup(texts.pe_FileHeader, "", "", offset: at, length: PeFileHeaderSize, open: true)
    report.hexField(at, 2, "Machine", cast(u64, result.machine), peMachineName(result.machine))
    report.numField(at + 2, 2, "NumberOfSections", cast(u64, result.sectionCount))
    report.hexField(at + 4, 4, "TimeDateStamp", cast(u64, image.u32At(at + 4)), stamp)
    report.hexField(at + 8, 4, "PointerToSymbolTable", result.symbolTable)
    report.numField(at + 12, 4, "NumberOfSymbols", result.symbolCount)
    report.numField(at + 16, 2, "SizeOfOptionalHeader", result.optionalSize)
    report.hexField(at + 18, 2, "Characteristics", cast(u64, result.characteristics), flags)
    report.endGroup()
    return result
}

// Reports the PE32 or PE32+ optional header and its data directories, recording the pointer width,
// image base and header size in `layout` for the tables reported after it.
private func reportPeOptionalHeader(image: *BinaryImage, report: *Report, at, size: u64, layout: *PeLayout)
{
    let texts = texts()
    if not size
    {
        report.note(texts.pe_NoOptional)
        return
    }

    let magic = image.u16At(at)
    layout.is64 = magic == 0x20B

    report.beginGroup(texts.pe_Optional, layout.is64 ? "PE32+" : "PE32", "", offset: at, length: size, open: true)
    var imageTypeText: string
    if magic == 0x20B
    {
        imageTypeText = texts.pe_Image64
    }
    else if magic == 0x10B
    {
        imageTypeText = texts.pe_Image32
    }
    else
    {
        imageTypeText = texts.pe_ImageRom
    }

    report.hexField(at, 2, "Magic", cast(u64, magic), imageTypeText)

    let linker = Format.toString("%.%", image.u8At(at + 2), image.u8At(at + 3))
    report.field(at + 2, 2, "LinkerVersion", linker)
    report.sizeField(at + 4, 4, "SizeOfCode", cast(u64, image.u32At(at + 4)))
    report.sizeField(at + 8, 4, "SizeOfInitializedData", cast(u64, image.u32At(at + 8)))
    report.sizeField(at + 12, 4, "SizeOfUninitializedData", cast(u64, image.u32At(at + 12)))

    let entry = image.u32At(at + 16)
    report.hexField(at + 16, 4, "AddressOfEntryPoint", cast(u64, entry), entry ? "" : texts.pe_NoEntry)
    report.hexField(at + 20, 4, "BaseOfCode", cast(u64, image.u32At(at + 20)))

    if not layout.is64
    {
        report.hexField(at + 24, 4, "BaseOfData", cast(u64, image.u32At(at + 24)))
        layout.imageBase = cast(u64, image.u32At(at + 28))
        report.hexField(at + 28, 4, "ImageBase", layout.imageBase, texts.pe_PreferredBase)
    }
    else
    {
        layout.imageBase = image.u64At(at + 24)
        report.hexField(at + 24, 8, "ImageBase", layout.imageBase, texts.pe_PreferredBase)
    }

    // From here the two forms agree again, until the four stack and heap sizes.
    let windowsAt = at + 32
    report.sizeField(windowsAt, 4, "SectionAlignment", cast(u64, image.u32At(windowsAt)), texts.pe_InMemory)
    report.sizeField(windowsAt + 4, 4, "FileAlignment", cast(u64, image.u32At(windowsAt + 4)), texts.pe_OnDisk)

    let osVersion = Format.toString("%.%", image.u16At(windowsAt + 8), image.u16At(windowsAt + 10))
    report.field(windowsAt + 8, 4, "OperatingSystemVersion", osVersion)
    let imageVersion = Format.toString("%.%", image.u16At(windowsAt + 12), image.u16At(windowsAt + 14))
    report.field(windowsAt + 12, 4, "ImageVersion", imageVersion)
    let subsystemVersion = Format.toString("%.%", image.u16At(windowsAt + 16), image.u16At(windowsAt + 18))
    report.field(windowsAt + 16, 4, "SubsystemVersion", subsystemVersion)
    report.hexField(windowsAt + 20, 4, "Win32VersionValue", cast(u64, image.u32At(windowsAt + 20)))

    layout.sizeOfHeaders = image.u32At(windowsAt + 28)
    report.sizeField(windowsAt + 24, 4, "SizeOfImage", cast(u64, image.u32At(windowsAt + 24)), texts.pe_Reserved)
    report.sizeField(windowsAt + 28, 4, "SizeOfHeaders", cast(u64, layout.sizeOfHeaders))

    let checksum = image.u32At(windowsAt + 32)
    report.hexField(windowsAt + 32, 4, "CheckSum", cast(u64, checksum), checksum ? "" : texts.pe_NoChecksum)

    let subsystem = image.u16At(windowsAt + 36)
    layout.subsystem = subsystem
    let dllFlags = image.u16At(windowsAt + 38)
    let dllText  = peDllCharacteristicsText(dllFlags)
    report.numField(windowsAt + 36, 2, "Subsystem", cast(u64, subsystem), peSubsystemName(subsystem))
    report.hexField(windowsAt + 38, 2, "DllCharacteristics", cast(u64, dllFlags), dllText)

    let wide    = layout.pointerSize()
    let stackAt = windowsAt + 40
    report.sizeField(stackAt, wide, "SizeOfStackReserve", image.scalarAt(stackAt, wide))
    report.sizeField(stackAt + wide, wide, "SizeOfStackCommit", image.scalarAt(stackAt + wide, wide))
    report.sizeField(stackAt + wide * 2, wide, "SizeOfHeapReserve", image.scalarAt(stackAt + wide * 2, wide))
    report.sizeField(stackAt + wide * 3, wide, "SizeOfHeapCommit", image.scalarAt(stackAt + wide * 3, wide))

    let tailAt = stackAt + wide * 4
    report.hexField(tailAt, 4, "LoaderFlags", cast(u64, image.u32At(tailAt)))

    let directoryCount = cast(u64, image.u32At(tailAt + 4))
    report.numField(tailAt + 4, 4, "NumberOfRvaAndSizes", directoryCount)
    reportPeDirectories(image, report, tailAt + 8, directoryCount, layout)
    report.endGroup()
}

// Reports the data directory table, at most its 16 standard entries, naming the section each
// non-empty directory points into.
private func reportPeDirectories(image: *BinaryImage, report: *Report, at, count: u64, layout: *PeLayout)
{
    let texts   = texts()
    let shown   = Math.min(count, 16_u64)
    let entries = countText(shown, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.pe_Directories, entries, "", offset: at, length: shown * 8)

    for index in shown
    {
        let entryAt = at + index * 8
        let rva     = image.u32At(entryAt)
        let size    = image.u32At(entryAt + 4)
        let value   = rva ? Format.toString("% · %", hexText(cast(u64, rva), 8), displaySize(cast(u64, size))) : String.from(texts.pe_DirEmpty)
        report.field(entryAt, 8, peDirectoryName(index), value, rva ? layout.sectionNameOf(rva) : "")
    }

    report.endGroup()
}

// Reports the section table and records each section in `layout`, which the later tables need to
// turn RVAs into file offsets.
private func reportPeSections(image: *BinaryImage, report: *Report, at: u64, count: u16, layout: *PeLayout)
{
    let texts    = texts()
    let total    = Math.min(cast(u64, count), ListLimit)
    let sections = countText(cast(u64, count), texts.word_Section, texts.word_Sections)

    report.beginGroup(texts.shr_Sections, sections, "", offset: at, length: total * PeSectionHeaderSize, open: true)

    for index in total
    {
        let entryAt = at + index * PeSectionHeaderSize

        with var section: PeSection
        {
            .name        = image.fixedTextAt(entryAt, 8)
            .virtualSize = image.u32At(entryAt + 8)
            .virtualAddr = image.u32At(entryAt + 12)
            .rawSize     = image.u32At(entryAt + 16)
            .rawOffset   = image.u32At(entryAt + 20)
        }

        let flags   = image.u32At(entryAt + 36)
        let names   = peSectionFlagsText(flags)
        let address = hexText(cast(u64, section.virtualAddr), 8)
        let stored  = displaySize(cast(u64, section.rawSize))

        // The group covers the bytes the section stores rather than its header, so a search hit
        // anywhere inside a payload lands on the section that owns it.
        report.beginGroup(section.name, address, stored, offset: cast(u64, section.rawOffset), length: cast(u64, section.rawSize))
        report.sizeField(entryAt + 8, 4, "VirtualSize", cast(u64, section.virtualSize))
        report.hexField(entryAt + 12, 4, "VirtualAddress", cast(u64, section.virtualAddr))
        report.sizeField(entryAt + 16, 4, "SizeOfRawData", cast(u64, section.rawSize))
        report.hexField(entryAt + 20, 4, "PointerToRawData", cast(u64, section.rawOffset))
        report.hexField(entryAt + 24, 4, "PointerToRelocations", cast(u64, image.u32At(entryAt + 24)))
        report.hexField(entryAt + 28, 4, "PointerToLinenumbers", cast(u64, image.u32At(entryAt + 28)))
        report.numField(entryAt + 32, 2, "NumberOfRelocations", cast(u64, image.u16At(entryAt + 32)))
        report.numField(entryAt + 34, 2, "NumberOfLinenumbers", cast(u64, image.u16At(entryAt + 34)))
        report.hexField(entryAt + 36, 4, "Characteristics", cast(u64, flags), names)
        report.endGroup()

        layout.sections.add(#move section)
    }

    report.listCut(total, cast(u64, count))
    report.endGroup()
}

// Returns the address and size one data directory holds, or zeros when the image has no such entry.
func peDirectory(image: *BinaryImage, layout: *PeLayout, index: u64)->struct { rva: u32, size: u32 }
{
    // The directories are read back out of the optional header rather than carried along: the
    // layout is what every caller already holds, and it is what says where the table starts.
    let peOffset  = cast(u64, image.u32At(PeLfanewOffset))
    let optional  = peOffset + 4 + PeFileHeaderSize
    let available = cast(u64, image.u32At(optional + (layout.is64 ? 108_u64 : 92)))
    if index >= available
    {
        return {rva: 0, size: 0}
    }

    let entryAt = optional + (layout.is64 ? 112_u64 : 96) + index * 8
    return {rva: image.u32At(entryAt), size: image.u32At(entryAt + 4)}
}

// Reports the export directory: the exports reachable by name, in name-table order, then those
// reachable only by ordinal. Reports nothing when the image exports nothing.
private func reportPeExports(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 0)
    if not rva
    {
        return
    }

    let texts = texts()
    let at    = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        report.note(texts.pe_ExportOutside)
        return
    }

    let base       = cast(u64, image.u32At(at + 16))
    let funcCount  = cast(u64, image.u32At(at + 20))
    let nameCount  = cast(u64, image.u32At(at + 24))
    let funcAt     = layout.offsetOf(image.u32At(at + 28))
    let nameAt     = layout.offsetOf(image.u32At(at + 32))
    let ordinalAt  = layout.offsetOf(image.u32At(at + 36))
    let moduleName = peStringAt(image, layout, image.u32At(at + 12))
    let entries    = countText(funcCount, texts.word_Entry, texts.word_Entries)
    let stamp      = epochText(cast(u64, image.u32At(at + 4)))
    let version    = Format.toString("%.%", image.u16At(at + 8), image.u16At(at + 10))

    report.beginGroup(texts.shr_Exports, moduleName, entries, offset: at, length: cast(u64, size), open: true)
    report.hexField(at, 4, "Characteristics", cast(u64, image.u32At(at)))
    report.field(at + 4, 4, "TimeDateStamp", stamp)
    report.field(at + 8, 4, "Version", version)
    report.field(at + 12, 4, "Name", moduleName, texts.pe_ExportName)
    report.numField(at + 16, 4, "Base", base, texts.pe_ExportBase)
    report.numField(at + 20, 4, "NumberOfFunctions", funcCount)
    report.numField(at + 24, 4, "NumberOfNames", nameCount)

    if funcAt == Swag.U64.Max
    {
        report.note(texts.pe_ExportTableOut)
        report.endGroup()
        return
    }

    // A name is what a linker binds against, so the named entries come first and in their own
    // order; the ordinal-only ones follow, because nothing can reach them by name.
    var named: HashSet!{u32}
    let shown = Math.min(nameCount, ListLimit)
    if nameAt != Swag.U64.Max and ordinalAt != Swag.U64.Max
    {
        let symbols = countText(nameCount, texts.word_Symbol, texts.word_Symbols)
        report.beginGroup(texts.pe_ByName, symbols, "", offset: nameAt, length: nameCount * 4, open: true)

        for index in shown
        {
            let ordinal = image.u16At(ordinalAt + index * 2)
            named.add(cast(u32, ordinal))
            let symbol = peStringAt(image, layout, image.u32At(nameAt + index * 4))
            let target = peExportTarget(image, layout, image.u32At(funcAt + cast(u64, ordinal) * 4), rva, size)
            let value  = Format.toString(texts.pe_Ordinal, cast(u64, ordinal) + base)
            report.field(nameAt + index * 4, 4, symbol, value, target)
        }

        report.listCut(shown, nameCount)
        report.endGroup()
    }

    var anonymous = 0_u64
    for index in Math.min(funcCount, ListLimit) where not named.contains(cast(u32, index))
    {
        let address = image.u32At(funcAt + index * 4)
        if not address
        {
            continue
        }

        if not anonymous
        {
            report.beginGroup(texts.pe_ByOrdinal, "", texts.pe_ByOrdinalDesc)
        }

        anonymous += 1
        let label  = Format.toString(texts.pe_Ordinal, index + base)
        let value  = hexText(cast(u64, address), 8)
        let target = peExportTarget(image, layout, address, rva, size)
        report.field(funcAt + index * 4, 4, label, value, target)
    }

    if anonymous
    {
        report.endGroup()
    }

    report.endGroup()
}

// Returns what an export address points at: another module's symbol, or a place in this image.
private func peExportTarget(image: *BinaryImage, layout: *PeLayout, target, directoryRva, directorySize: u32)->String
{
    let texts = texts()
    if not target
    {
        return texts.pe_NotExported
    }

    // An address inside the export directory itself is not code: it is the name of the symbol
    // another module is expected to answer with.
    if target >= directoryRva and target - directoryRva < directorySize
    {
        let forward = peStringAt(image, layout, target)
        return Format.toString(texts.pe_Forwarded, forward)
    }

    return layout.sectionNameOf(target)
}

// Reports the import directory, one group per imported module with its symbols, followed by the
// total symbol count.
private func reportPeImports(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 1)
    if not rva
    {
        return
    }

    let texts = texts()
    let at    = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        report.note(texts.pe_ImportOutside)
        return
    }

    // The table ends at an all-zero descriptor, so its length is counted before the first module is
    // written: the group has to name how many there are before it holds any of them.
    var entries: Array!{u64}
    while entries.count < ListLimit
    {
        let entryAt = at + entries.count * 20
        if not image.has(entryAt, 20)
        {
            break
        }

        if not image.u32At(entryAt) and not image.u32At(entryAt + 12) and not image.u32At(entryAt + 16)
        {
            break
        }

        entries.add(entryAt)
    }

    let modules = countText(entries.count, texts.word_Module, texts.word_Modules)
    report.beginGroup(texts.shr_Imports, modules, "", offset: at, length: cast(u64, size), open: true)

    var symbols = 0_u64
    for entryAt in entries
    {
        let lookup = image.u32At(entryAt)
        let thunks = image.u32At(entryAt + 16)
        let name   = peStringAt(image, layout, image.u32At(entryAt + 12))

        // A bound image drops its lookup table and keeps only the address table, so the names are
        // read from whichever of the two the image still carries.
        let table = lookup ? lookup : thunks
        symbols += reportPeThunks(image, report, layout, cast(u32, table), name, entryAt, thunks)
    }

    let total = Format.toString("% %", symbols, texts.pe_ImportSymbols)
    report.derived(texts.pe_ImportTotal, total)
    report.endGroup()
    report.overview.imports = symbols
}

// Adds one imported module and the symbols its thunk table names, and returns how many there were.
private func reportPeThunks(image: *BinaryImage, report: *Report, layout: *PeLayout, tableRva: u32, moduleName: string, entryAt: u64, iat: u32)->u64
{
    let texts   = texts()
    let tableAt = layout.offsetOf(tableRva)
    let wide    = layout.pointerSize()
    let ordinal = wide == 8 ? 0x8000000000000000_u64 : 0x80000000_u64

    var count = 0_u64
    if tableAt != Swag.U64.Max
    {
        while count < ListLimit and image.scalarAt(tableAt + count * wide, wide)
        {
            count += 1
        }
    }

    let stamp   = image.u32At(entryAt + 4)
    let symbols = countText(count, texts.word_Symbol, texts.word_Symbols)

    // The page lists the library with the first names it takes from it.
    var library: maybe *OverviewLibrary
    if report.overview.libraries.count < OverviewLibraryLimit
    {
        report.overview.libraries.add({name: moduleName, count: count})
        library = ref report.overview.libraries[report.overview.libraries.count - 1]
    }

    report.beginGroup(moduleName, symbols, "", offset: entryAt, length: 20)
    report.hexField(entryAt, 4, "OriginalFirstThunk", cast(u64, image.u32At(entryAt)), texts.pe_ImportLookup)
    report.hexField(entryAt + 4, 4, "TimeDateStamp", cast(u64, stamp), stamp ? texts.pe_Bound : texts.pe_Unbound)
    report.hexField(entryAt + 8, 4, "ForwarderChain", cast(u64, image.u32At(entryAt + 8)))
    report.hexField(entryAt + 16, 4, "FirstThunk", cast(u64, iat), texts.pe_ImportAddress)

    if tableAt == Swag.U64.Max
    {
        report.note(texts.pe_ThunkOutside)
        report.endGroup()
        return 0
    }

    for index in count
    {
        let thunkAt = tableAt + index * wide
        let value   = image.scalarAt(thunkAt, wide)
        if value & ordinal
        {
            let label = Format.toString(texts.pe_Ordinal, value & 0xFFFF)
            report.field(thunkAt, wide, label, "", texts.pe_ByOrdinalBind)
            continue
        }

        let hintAt = layout.offsetOf(cast(u32, value))
        if hintAt == Swag.U64.Max
        {
            let label = hexText(value, 8)
            report.field(thunkAt, wide, label, "", texts.pe_Outside)
            continue
        }

        let symbol = image.cstringAt(hintAt + 2)
        let hint   = Format.toString(texts.pe_Hint, image.u16At(hintAt))
        if library and library.symbols.count < OverviewSymbolLimit
        {
            library.symbols.add(symbol)
        }

        report.field(thunkAt, wide, symbol, "", hint)
    }

    report.endGroup()
    return count
}

// Reports the delay-load descriptors: the modules the loader binds on their first call rather than
// at startup.
private func reportPeDelayImports(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 13)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    let texts = texts()
    report.beginGroup(texts.pe_Delayed, "", texts.pe_DelayedDesc, offset: at, length: cast(u64, size))

    for module in ListLimit
    {
        let entryAt = at + module * 32
        if not image.has(entryAt, 32) or not image.u32At(entryAt + 4)
        {
            break
        }

        // The first delay-load format stored virtual addresses; the current one stores addresses
        // relative to the image, and its attributes say which.
        let relative = image.u32At(entryAt) & 1
        let stored   = cast(u64, image.u32At(entryAt + 4))
        var nameRva  = stored
        if not relative and stored > layout.imageBase
        {
            nameRva = stored - layout.imageBase
        }

        let name  = peStringAt(image, layout, cast(u32, nameRva))
        let stamp = epochText(cast(u64, image.u32At(entryAt + 28)))

        report.beginGroup(name, "", "", offset: entryAt, length: 32)
        report.hexField(entryAt, 4, "Attributes", cast(u64, image.u32At(entryAt)), relative ? texts.pe_DelayRelative : texts.pe_DelayAbsolute)
        report.hexField(entryAt + 8, 4, "ModuleHandle", cast(u64, image.u32At(entryAt + 8)))
        report.hexField(entryAt + 12, 4, "ImportAddressTable", cast(u64, image.u32At(entryAt + 12)))
        report.hexField(entryAt + 16, 4, "ImportNameTable", cast(u64, image.u32At(entryAt + 16)))
        report.field(entryAt + 28, 4, "TimeDateStamp", stamp)
        report.endGroup()
    }

    report.endGroup()
}

// Reports the resource directory: the version information first, then the resource tree.
private func reportPeResources(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 2)
    if not rva
    {
        return
    }

    let texts = texts()
    let at    = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        report.note(texts.pe_ResourceOut)
        return
    }

    report.beginGroup(texts.pe_Resources, "", "", offset: at, length: cast(u64, size), open: true)
    reportPeVersionResource(image, report, layout, at)
    reportPeResourceLevel(image, report, layout, at, at, 0)
    report.endGroup()
}

// Walks one level of the resource tree: types, then names, then languages.
private func reportPeResourceLevel(image: *BinaryImage, report: *Report, layout: *PeLayout, base, at: u64, depth: u32)
    where ends report.rows
{
    if depth > 2 or not image.has(at, 16)
    {
        return
    }

    let texts    = texts()
    let declared = cast(u64, image.u16At(at + 12)) + cast(u64, image.u16At(at + 14))
    let total    = Math.min(declared, ListLimit)

    for index in total
    {
        let entryAt = at + 16 + index * 8
        let nameId  = image.u32At(entryAt)
        let child   = image.u32At(entryAt + 4)
        let label   = peResourceLabel(image, base, nameId, depth)

        if child & 0x80000000
        {
            report.beginGroup(label, "", "", offset: entryAt, length: 8)
            reportPeResourceLevel(image, report, layout, base, base + cast(u64, child & 0x7FFFFFFF), depth + 1)
            report.endGroup()
            continue
        }

        // A leaf names its bytes rather than holding them, and those bytes are addressed the way
        // everything else in the image is.
        let leafAt      = base + cast(u64, child)
        let dataRva     = image.u32At(leafAt)
        let dataAt      = layout.offsetOf(dataRva)
        let dataLen     = cast(u64, image.u32At(leafAt + 4))
        let value       = displaySize(dataLen)
        let detail      = Format.toString(texts.pe_ResourceWhere, image.u32At(leafAt + 8), hexText(cast(u64, dataRva), 8))
        var fieldAt     = leafAt
        var fieldLength = 16_u64
        if dataAt != Swag.U64.Max
        {
            fieldAt     = dataAt
            fieldLength = dataLen
        }

        report.field(fieldAt, fieldLength, label, value, detail)
    }

    report.listCut(total, declared)
}

// One resource of a program, with the range of its bytes.
struct PeResource
{
    kind:     u32        // Standard type number, or zero for a type that has a name.
    kindName: String     // Name of a type of the program's own.
    id:       u32        // Number of the resource, or zero when it has a name.
    name:     String
    language: u32
    offset:   u64
    size:     u64
}

// Returns every resource whose bytes the file holds, in the order of its tree and at most `limit`.
func peResources(image: *BinaryImage, limit: u64)->Array!{PeResource}
{
    image.bigEndian = false
    var result:    #returntype
    var discarded: Report
    var layout:    PeLayout
    let peOffset = cast(u64, image.u32At(PeLfanewOffset))
    let header   = reportPeFileHeader(image, ref discarded, peOffset + 4)
    let optional = peOffset + 4 + PeFileHeaderSize
    reportPeOptionalHeader(image, ref discarded, optional, header.optionalSize, ref layout)
    reportPeSections(image, ref discarded, optional + header.optionalSize, header.sectionCount, ref layout)

    let {rva, size: _} = peDirectory(image, ref layout, 2)
    let base = layout.offsetOf(rva)
    if base != Swag.U64.Max
    {
        collectPeResources(image, ref layout, base, base, 0, {}, limit, ref result)
    }

    return result
}

// Walks the three levels of the tree: type, name, then language.
private func collectPeResources(image: *BinaryImage, layout: *PeLayout, base, at: u64, depth: u32, parent: PeResource, limit: u64, result: *Array!{PeResource})
    where ends result.buffer
{
    if depth > 2 or not image.has(at, 16)
    {
        return
    }

    let count = cast(u64, image.u16At(at + 12)) + cast(u64, image.u16At(at + 14))
    for index in count
    {
        let entryAt = at + 16 + index * 8
        if result.count >= limit or not image.has(entryAt, 8)
        {
            return
        }

        let nameId = image.u32At(entryAt)
        let child  = image.u32At(entryAt + 4)
        let named  = (nameId & 0x80000000) != 0
        let number = named ? 0_u32 : nameId
        var name: String
        if named and depth < 2
        {
            let stringAt = base + cast(u64, nameId & 0x7FFFFFFF)
            name = image.wideTextAt(stringAt + 2, Math.min(cast(u64, image.u16At(stringAt)), 128_u64))
        }

        var one = parent
        switch depth
        {
        case 0:
            one.kind     = number
            one.kindName = name

        case 1:
            one.id   = number
            one.name = name

        default:
            one.language = number
        }

        if child & 0x80000000
        {
            collectPeResources(image, layout, base, base + cast(u64, child & 0x7FFFFFFF), depth + 1, one, limit, result)
            continue
        }

        let leafAt = base + cast(u64, child)
        one.offset = layout.offsetOf(image.u32At(leafAt))
        one.size   = cast(u64, image.u32At(leafAt + 4))
        if one.size and one.offset != Swag.U64.Max and image.has(one.offset, one.size)
        {
            result.add(#move one)
        }
    }
}

// Returns how one resource entry is named at its level of the tree.
private func peResourceLabel(image: *BinaryImage, base: u64, nameId: u32, depth: u32)->String
{
    let texts = texts()
    if nameId & 0x80000000
    {
        let stringAt = base + cast(u64, nameId & 0x7FFFFFFF)
        let length   = cast(u64, image.u16At(stringAt))
        var text     = image.wideTextAt(stringAt + 2, Math.min(length, 128_u64))
        if text.isEmpty()
        {
            text = texts.pe_Unnamed
        }

        return text
    }

    if not depth
    {
        let standard = peResourceTypeName(nameId)
        if standard.count
        {
            return Format.toString("% (%)", standard, nameId)
        }

        return Format.toString(texts.pe_ResourceType, nameId)
    }

    if depth == 1
    {
        return Format.toString(texts.pe_ResourceId, nameId)
    }

    return Format.toString(texts.pe_ResourceLang, hexText(cast(u64, nameId), 4))
}

// Adds the version block Windows shows in a file's property page.
//
// It is the one resource whose content is meant to be read by a person, so it is decoded rather
// than merely located: product and file version, company, description, and copyright.
private func reportPeVersionResource(image: *BinaryImage, report: *Report, layout: *PeLayout, base: u64)
{
    let dataAt = peFindResourceData(image, layout, base, 16)
    if dataAt == Swag.U64.Max
    {
        return
    }

    // VS_VERSIONINFO is a length, a value length, a type, the key `VS_VERSION_INFO`, then the fixed
    // block on the next four-byte boundary.
    let texts       = texts()
    let valueLength = cast(u64, image.u16At(dataAt + 2))
    let fixedAt     = peAlign4(dataAt + 6 + 32, dataAt)
    if not valueLength or image.u32At(fixedAt) != 0xFEEF04BD
    {
        report.note(texts.pe_VersionMissing)
        return
    }

    let fileVersion    = peVersionText(image.u32At(fixedAt + 8), image.u32At(fixedAt + 12))
    let productVersion = peVersionText(image.u32At(fixedAt + 16), image.u32At(fixedAt + 20))
    let flags          = image.u32At(fixedAt + 28) & image.u32At(fixedAt + 24)
    let names          = peVersionFlagsText(flags)
    let fileType       = image.u32At(fixedAt + 36)

    report.beginGroup(texts.pe_Version, "", texts.pe_VersionDesc, offset: dataAt, length: cast(u64, image.u16At(dataAt)), open: true)
    report.field(fixedAt + 8, 8, "FileVersion", fileVersion)
    report.field(fixedAt + 16, 8, "ProductVersion", productVersion)
    report.hexField(fixedAt + 28, 4, "FileFlags", cast(u64, flags), names)
    report.hexField(fixedAt + 32, 4, "FileOS", cast(u64, image.u32At(fixedAt + 32)))
    report.numField(fixedAt + 36, 4, "FileType", cast(u64, fileType), peVersionFileTypeName(fileType))
    reportPeVersionStrings(image, report, dataAt, fixedAt + 52)
    report.endGroup()
}

// Adds every `name = value` pair the version resource's string tables carry.
private func reportPeVersionStrings(image: *BinaryImage, report: *Report, blockAt, childAt: u64)
{
    let blockEnd = blockAt + cast(u64, image.u16At(blockAt))
    var at       = peAlign4(childAt, blockAt)
    var written  = 0_u64

    while at + 6 <= blockEnd and written < ListLimit
    {
        let length = cast(u64, image.u16At(at))
        if length < 6
        {
            break
        }

        let key = image.wideTextAt(at + 6, 64)
        if key == "StringFileInfo"
        {
            // A string block is a language and a code page, and under it the pairs themselves.
            var tableAt = peAlign4(at + 6 + (key.length + 1) * 2, blockAt)
            while tableAt + 6 <= at + length
            {
                let tableLength = cast(u64, image.u16At(tableAt))
                if tableLength < 6
                {
                    break
                }

                let language = image.wideTextAt(tableAt + 6, 32)
                var pairAt   = peAlign4(tableAt + 6 + (language.length + 1) * 2, blockAt)
                while pairAt + 6 <= tableAt + tableLength and written < ListLimit
                {
                    let pairLength = cast(u64, image.u16At(pairAt))
                    if pairLength < 6
                    {
                        break
                    }

                    let name    = image.wideTextAt(pairAt + 6, 128)
                    let valueAt = peAlign4(pairAt + 6 + (name.length + 1) * 2, blockAt)
                    let value   = image.wideTextAt(valueAt, Math.min(cast(u64, image.u16At(pairAt + 2)), 512_u64))
                    if not name.isEmpty()
                    {
                        report.field(pairAt, pairLength, name, value, language)
                        written += 1
                    }

                    pairAt = peAlign4(pairAt + pairLength, blockAt)
                }

                tableAt = peAlign4(tableAt + tableLength, blockAt)
            }
        }

        at = peAlign4(at + length, blockAt)
    }
}

// Rounds `value` up to the four-byte boundary the version format aligns every block on.
private func peAlign4(value, base: u64)->u64 => base + ((value - base + 3) & ~3_u64)

private func peVersionText(high, low: u32)->String => Format.toString("%.%.%.%", high >> 16, high & 0xFFFF, low >> 16, low & 0xFFFF)

private func peVersionFlagsText(value: u32)->String
{
    let names = [FlagName{0x01, "DEBUG"},
                 FlagName{0x02, "PRERELEASE"},
                 FlagName{0x04, "PATCHED"},
                 FlagName{0x08, "PRIVATEBUILD"},
                 FlagName{0x10, "INFOINFERRED"},
                 FlagName{0x20, "SPECIALBUILD"}]
    return flagsText(cast(u64, value), names)
}

private func peVersionFileTypeName(value: u32)->string
{
    switch value
    {
    case 1: return "VFT_APP"
    case 2: return "VFT_DLL"
    case 3: return "VFT_DRV"
    case 4: return "VFT_FONT"
    case 5: return "VFT_VXD"
    case 7: return "VFT_STATIC_LIB"
    }

    return "VFT_UNKNOWN"
}

// Returns the file offset of the first leaf of resource type `wanted`.
private func peFindResourceData(image: *BinaryImage, layout: *PeLayout, base: u64, wanted: u32)->u64
{
    if not image.has(base, 16)
    {
        return Swag.U64.Max
    }

    let typeCount = cast(u64, image.u16At(base + 12)) + cast(u64, image.u16At(base + 14))
    for index in Math.min(typeCount, ListLimit)
    {
        let entryAt = base + 16 + index * 8
        if image.u32At(entryAt) != wanted
        {
            continue
        }

        let nameDir = image.u32At(entryAt + 4)
        if not (nameDir & 0x80000000)
        {
            return Swag.U64.Max
        }

        let nameAt = base + cast(u64, nameDir & 0x7FFFFFFF)
        if not image.has(nameAt, 24)
        {
            return Swag.U64.Max
        }

        let langDir = image.u32At(nameAt + 20)
        if not (langDir & 0x80000000)
        {
            return Swag.U64.Max
        }

        let langAt = base + cast(u64, langDir & 0x7FFFFFFF)
        if not image.has(langAt, 24)
        {
            return Swag.U64.Max
        }

        let leafAt = base + cast(u64, image.u32At(langAt + 20))
        return layout.offsetOf(image.u32At(leafAt))
    }

    return Swag.U64.Max
}

// Reports the debug directory. A CodeView entry also shows the GUID, age and path of the PDB the
// image was linked with.
private func reportPeDebug(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 6)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    let texts   = texts()
    let count   = Math.min(cast(u64, size) / 28, ListLimit)
    let entries = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.pe_Debug, entries, "", offset: at, length: cast(u64, size), open: true)

    for index in count
    {
        let entryAt = at + index * 28
        let kind    = image.u32At(entryAt + 12)
        let dataLen = cast(u64, image.u32At(entryAt + 16))
        let dataAt  = cast(u64, image.u32At(entryAt + 24))
        let stamp   = epochText(cast(u64, image.u32At(entryAt + 4)))
        let version = Format.toString("%.%", image.u16At(entryAt + 8), image.u16At(entryAt + 10))
        let stored  = displaySize(dataLen)

        report.beginGroup(peDebugTypeName(kind), "", "", offset: entryAt, length: 28, open: kind == 2)
        report.field(entryAt + 4, 4, "TimeDateStamp", stamp)
        report.field(entryAt + 8, 4, "Version", version)
        report.numField(entryAt + 12, 4, "Type", cast(u64, kind), peDebugTypeName(kind))
        report.field(entryAt + 16, 4, "SizeOfData", stored)
        report.hexField(entryAt + 20, 4, "AddressOfRawData", cast(u64, image.u32At(entryAt + 20)))
        report.hexField(entryAt + 24, 4, "PointerToRawData", dataAt)

        // A CodeView record is what pairs the image with its symbol file, and the pair only holds
        // when the identity and the age both match.
        if kind == 2 and image.matches(dataAt, "RSDS")
        {
            let identity = image.guidTextAt(dataAt + 4)
            let path     = image.cstringAt(dataAt + 24)
            report.field(dataAt + 4, 16, "GUID", identity, texts.pe_DebugIdentity)
            report.numField(dataAt + 20, 4, "Age", cast(u64, image.u32At(dataAt + 20)))
            report.field(dataAt + 24, dataLen > 24 ? dataLen - 24 : 0, "PDB", path)
        }

        report.endGroup()
    }

    report.endGroup()
}

// Summarizes the exception directory as the number of functions it can unwind rather than listing
// its records.
private func reportPeExceptions(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 3)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    // Each record covers one function, so the count is how many functions the image can unwind.
    let texts   = texts()
    let records = countText(cast(u64, size) / 12, texts.word_Record, texts.word_Records)

    report.beginGroup(texts.pe_Exception, records, "", offset: at, length: cast(u64, size))
    report.hexField(at, 4, "Address", cast(u64, rva), layout.sectionNameOf(rva))
    report.derived(texts.pe_Coverage, records, texts.pe_ExceptionDesc)
    report.endGroup()
}

// Summarizes the base relocation directory as page and fixup counts rather than listing every
// fixup.
private func reportPeRelocations(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 5)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    let end    = at + cast(u64, size)
    var blocks = 0_u64
    var fixups = 0_u64
    var scan   = at

    while scan + 8 <= end and blocks < ListLimit
    {
        let blockSize = cast(u64, image.u32At(scan + 4))
        if blockSize < 8
        {
            break
        }

        fixups += (Math.min(blockSize, end - scan) - 8) / 2
        blocks += 1
        scan   += blockSize
    }

    let texts   = texts()
    let pages   = countText(blocks, texts.word_Page, texts.word_Pages)
    let entries = countText(fixups, texts.word_Fixup, texts.word_Fixups)

    report.beginGroup(texts.pe_Relocations, pages, entries, offset: at, length: cast(u64, size))
    report.hexField(at, 4, "Address", cast(u64, rva), layout.sectionNameOf(rva))
    report.derived(texts.pe_Pages, pages)
    report.derived(texts.pe_Fixups, entries)
    report.endGroup()
}

// Reports the TLS directory, whose address fields are pointer-sized and so twice as wide in PE32+.
private func reportPeTls(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 9)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    let wide = layout.pointerSize()
    report.beginGroup(texts().pe_Tls, "", "", offset: at, length: cast(u64, size))
    report.hexField(at, wide, "StartAddressOfRawData", image.scalarAt(at, wide))
    report.hexField(at + wide, wide, "EndAddressOfRawData", image.scalarAt(at + wide, wide))
    report.hexField(at + wide * 2, wide, "AddressOfIndex", image.scalarAt(at + wide * 2, wide))
    report.hexField(at + wide * 3, wide, "AddressOfCallBacks", image.scalarAt(at + wide * 3, wide))
    report.sizeField(at + wide * 4, 4, "SizeOfZeroFill", cast(u64, image.u32At(at + wide * 4)))
    report.hexField(at + wide * 4 + 4, 4, "Characteristics", cast(u64, image.u32At(at + wide * 4 + 4)))
    report.endGroup()
}

// Reports the load configuration header. The structure grew over Windows releases, so the security
// cookie and guard flags appear only when its declared `Size` covers them.
private func reportPeLoadConfig(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 10)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    let texts    = texts()
    let declared = cast(u64, image.u32At(at))
    let wide     = layout.pointerSize()
    let cookieAt = at + (layout.is64 ? 88_u64 : 60)
    let guardAt  = at + (layout.is64 ? 144_u64 : 88)
    let stamp    = epochText(cast(u64, image.u32At(at + 4)))
    let version  = Format.toString("%.%", image.u16At(at + 8), image.u16At(at + 10))
    let stored   = displaySize(declared)

    report.beginGroup(texts.pe_LoadConfig, stored, "", offset: at, length: Math.max(declared, cast(u64, size)))
    report.numField(at, 4, "Size", declared)
    report.field(at + 4, 4, "TimeDateStamp", stamp)
    report.field(at + 8, 4, "Version", version)
    report.hexField(at + 12, 4, "GlobalFlagsClear", cast(u64, image.u32At(at + 12)))
    report.hexField(at + 16, 4, "GlobalFlagsSet", cast(u64, image.u32At(at + 16)))

    if declared > cookieAt - at
    {
        report.hexField(cookieAt, wide, "SecurityCookie", image.scalarAt(cookieAt, wide), texts.pe_Cookie)
    }

    if declared > guardAt + 4 - at
    {
        let guard = image.u32At(guardAt)
        let names = peGuardFlagsText(guard)
        report.hexField(guardAt, 4, "GuardFlags", cast(u64, guard), names)
    }

    report.endGroup()
}

private func peGuardFlagsText(value: u32)->String
{
    let names = [FlagName{0x00000100, "CF_INSTRUMENTED"},
                 FlagName{0x00000200, "CFW_INSTRUMENTED"},
                 FlagName{0x00000400, "CF_FUNCTION_TABLE_PRESENT"},
                 FlagName{0x00000800, "SECURITY_COOKIE_UNUSED"},
                 FlagName{0x00001000, "PROTECT_DELAYLOAD_IAT"},
                 FlagName{0x00002000, "DELAYLOAD_IAT_IN_ITS_OWN_SECTION"},
                 FlagName{0x00004000, "CF_EXPORT_SUPPRESSION_INFO_PRESENT"},
                 FlagName{0x00008000, "CF_ENABLE_EXPORT_SUPPRESSION"},
                 FlagName{0x00010000, "CF_LONGJUMP_TABLE_PRESENT"},
                 FlagName{0x00020000, "EH_CONTINUATION_TABLE_PRESENT"},
                 FlagName{0x00040000, "RETPOLINE_PRESENT"},
                 FlagName{0x00400000, "XFG_ENABLED"}]
    return flagsText(cast(u64, value), names)
}

// Reports the CLR header of a managed image and the runtime version named by its metadata root.
private func reportPeClr(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 14)
    if not rva
    {
        return
    }

    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return
    }

    let texts   = texts()
    let metaRva = image.u32At(at + 8)
    let metaAt  = layout.offsetOf(metaRva)
    let runtime = Format.toString("%.%", image.u16At(at + 4), image.u16At(at + 6))
    let meta    = Format.toString("% · %", hexText(cast(u64, metaRva), 8), displaySize(cast(u64, image.u32At(at + 12))))
    let flags   = image.u32At(at + 16)
    let names   = peClrFlagsText(flags)

    report.beginGroup(texts.pe_Clr, texts.pe_ClrManaged, "", offset: at, length: cast(u64, size), open: true)
    report.field(at + 4, 4, "RuntimeVersion", runtime)
    report.field(at + 8, 8, "MetaData", meta)
    report.hexField(at + 16, 4, "Flags", cast(u64, flags), names)
    report.hexField(at + 20, 4, "EntryPointToken", cast(u64, image.u32At(at + 20)))

    // The metadata root records which runtime built the assembly, in a length-prefixed name.
    if metaAt != Swag.U64.Max and image.matches(metaAt, "BSJB")
    {
        let target = image.cstringAt(metaAt + 16, 64)
        report.field(metaAt + 16, cast(u64, image.u32At(metaAt + 12)), "Version", target, texts.pe_ClrRuntime)
    }

    report.endGroup()
}

private func peClrFlagsText(value: u32)->String
{
    let names = [FlagName{0x00000001, "ILONLY"},
                 FlagName{0x00000002, "32BITREQUIRED"},
                 FlagName{0x00000004, "IL_LIBRARY"},
                 FlagName{0x00000008, "STRONGNAMESIGNED"},
                 FlagName{0x00000010, "NATIVE_ENTRYPOINT"},
                 FlagName{0x00010000, "TRACKDEBUGDATA"},
                 FlagName{0x00020000, "32BITPREFERRED"}]
    return flagsText(cast(u64, value), names)
}

// Adds the signature block, the one directory addressed by a file offset rather than an address:
// it is appended after the image and is deliberately not mapped at load time.
private func reportPeCertificates(image: *BinaryImage, report: *Report, layout: *PeLayout)
{
    let {rva, size} = peDirectory(image, layout, 4)
    if not rva or not size
    {
        return
    }

    let texts  = texts()
    let at     = cast(u64, rva)
    let end    = at + cast(u64, size)
    let stored = displaySize(cast(u64, size))
    var scan   = at
    var count  = 0_u64

    report.beginGroup(texts.pe_Certificates, stored, texts.pe_CertificateAt, offset: at, length: cast(u64, size))

    while scan + 8 <= end and count < ListLimit
    {
        let length = cast(u64, image.u32At(scan))
        if length < 8
        {
            break
        }

        let label = Format.toString(texts.pe_Certificate, count)
        let value = displaySize(length)
        report.field(scan, length, label, value, peCertificateTypeName(image.u16At(scan + 6)))
        count += 1
        scan  += (length + 7) & ~7_u64
    }

    if not count
    {
        report.note(texts.pe_CertificateNo)
    }

    report.endGroup()
}

private func peCertificateTypeName(value: u16)->string
{
    switch value
    {
    case 1: return "X.509"
    case 2: return "PKCS#7"
    case 4: return "PKCS#1"
    }

    return "?"
}

// Returns the text an address points at, or a placeholder when nothing in the file holds it.
private func peStringAt(image: *BinaryImage, layout: *PeLayout, rva: u32)->String
{
    let at = layout.offsetOf(rva)
    if at == Swag.U64.Max
    {
        return NoValue
    }

    return image.cstringAt(at)
}

// Adds the symbols of a COFF object, which is the only part of it a linker actually matches on.
private func reportCoffSymbols(image: *BinaryImage, report: *Report, at, count: u64)
{
    if not at or not count
    {
        return
    }

    // The string table sits right after the symbols and opens with its own total size, which is how
    // a name longer than eight bytes is reached.
    let texts     = texts()
    let stringsAt = at + count * PeSymbolSize
    let shown     = Math.min(count, ListLimit)
    let symbols   = countText(count, texts.word_Symbol, texts.word_Symbols)
    let strings   = displaySize(cast(u64, image.u32At(stringsAt)))

    report.beginGroup(texts.pe_Symbols, symbols, "", offset: at, length: count * PeSymbolSize)
    report.field(stringsAt, 4, texts.pe_StringTable, strings)

    var index = 0_u64
    while index < shown
    {
        let entryAt = at + index * PeSymbolSize
        var name    = image.fixedTextAt(entryAt, 8)
        if not image.u32At(entryAt)
        {
            name = image.cstringAt(stringsAt + cast(u64, image.u32At(entryAt + 4)))
        }

        let section = cast #bit (s16, image.u16At(entryAt + 12))
        let value   = hexText(cast(u64, image.u32At(entryAt + 8)), 8)
        let detail  = Format.toString(texts.pe_SymbolWhere, coffStorageClassName(image.u8At(entryAt + 16)), section)
        report.field(entryAt, PeSymbolSize, name, value, detail)

        // Auxiliary records belong to the symbol before them and carry no name of their own.
        index += 1 + cast(u64, image.u8At(entryAt + 17))
    }

    report.listCut(index, count)
    report.endGroup()
}

private func coffStorageClassName(value: u8)->string
{
    switch value
    {
    case 2:   return "EXTERNAL"
    case 3:   return "STATIC"
    case 4:   return "REGISTER"
    case 5:   return "EXTERNAL_DEF"
    case 6:   return "LABEL"
    case 100: return "BLOCK"
    case 101: return "FUNCTION"
    case 103: return "FILE"
    case 104: return "SECTION"
    case 105: return "WEAK_EXTERNAL"
    }

    return "CLASS"
}
