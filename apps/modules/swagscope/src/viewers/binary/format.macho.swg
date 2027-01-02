#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

private
{
    // Header signatures a Mach-O file can begin with. The `CIGAM` spellings are the same words read by
    // a machine of the other byte order, which is how a file says its own order without a flag.
    const MachMagic32    = 0xFEEDFACE_u32
    const MachMagic64    = 0xFEEDFACF_u32
    const MachCigam32    = 0xCEFAEDFE_u32
    const MachCigam64    = 0xCFFAEDFE_u32
    const MachFatMagic   = 0xCAFEBABE_u32
    const MachFatMagic64 = 0xCAFEBABF_u32
}

// Returns the processor a Mach-O CPU type names.
func machCpuName(value: u32)->string
{
    switch value
    {
    case 7:          return "Intel 386"
    case 0x01000007: return "x86-64"
    case 12:         return "ARM"
    case 0x0100000C: return "ARM64"
    case 0x0200000C: return "ARM64_32"
    case 18:         return "PowerPC"
    case 0x01000012: return "PowerPC 64"
    }

    return "?"
}

// Returns what a Mach-O file is for.
func machFileTypeName(value: u32)->string
{
    switch value
    {
    case 1:  return "MH_OBJECT"
    case 2:  return "MH_EXECUTE"
    case 3:  return "MH_FVMLIB"
    case 4:  return "MH_CORE"
    case 5:  return "MH_PRELOAD"
    case 6:  return "MH_DYLIB"
    case 7:  return "MH_DYLINKER"
    case 8:  return "MH_BUNDLE"
    case 9:  return "MH_DYLIB_STUB"
    case 10: return "MH_DSYM"
    case 11: return "MH_KEXT_BUNDLE"
    }

    return "MH_UNKNOWN"
}

// Returns what one load command asks of the loader.
func machCommandName(value: u32)->string
{
    // The high bit says the loader must fail rather than skip a command it does not know, so it is
    // masked off before the command itself is named.
    switch value & 0x7FFFFFFF
    {
    case 0x01: return "LC_SEGMENT"
    case 0x02: return "LC_SYMTAB"
    case 0x04: return "LC_THREAD"
    case 0x05: return "LC_UNIXTHREAD"
    case 0x0B: return "LC_DYSYMTAB"
    case 0x0C: return "LC_LOAD_DYLIB"
    case 0x0D: return "LC_ID_DYLIB"
    case 0x0E: return "LC_LOAD_DYLINKER"
    case 0x0F: return "LC_ID_DYLINKER"
    case 0x18: return "LC_LOAD_WEAK_DYLIB"
    case 0x19: return "LC_SEGMENT_64"
    case 0x1B: return "LC_UUID"
    case 0x1C: return "LC_RPATH"
    case 0x1D: return "LC_CODE_SIGNATURE"
    case 0x1F: return "LC_REEXPORT_DYLIB"
    case 0x22: return "LC_DYLD_INFO"
    case 0x24: return "LC_VERSION_MIN_MACOSX"
    case 0x25: return "LC_VERSION_MIN_IPHONEOS"
    case 0x26: return "LC_FUNCTION_STARTS"
    case 0x28: return "LC_MAIN"
    case 0x29: return "LC_DATA_IN_CODE"
    case 0x2B: return "LC_SOURCE_VERSION"
    case 0x32: return "LC_BUILD_VERSION"
    case 0x33: return "LC_DYLD_EXPORTS_TRIE"
    case 0x34: return "LC_DYLD_CHAINED_FIXUPS"
    }

    return "LC_UNKNOWN"
}

// Returns whether the file begins with a Mach-O image or a universal wrapper around several.
func isMachO(image: *BinaryImage)->bool
{
    image.bigEndian = false
    let magic = image.u32At(0)
    if magic == MachMagic32 or magic == MachMagic64 or magic == MachCigam32 or magic == MachCigam64
    {
        return true
    }

    return isMachFat(image)
}

// Returns whether the file is a universal binary rather than the Java class file that shares its
// signature.
//
// Both begin with `CAFEBABE`. What follows is a small count of architectures in one and a pair of
// version numbers in the other, so the file is claimed only when the first slice names a processor
// Mach-O actually has a number for.
private func isMachFat(image: *BinaryImage)->bool
{
    // The wrapper is written big endian.
    image.bigEndian = true
    defer image.bigEndian = false
    let magic = image.u32At(0)
    if magic != MachFatMagic and magic != MachFatMagic64
    {
        return false
    }

    let count = image.u32At(4)
    if not count or count > 32
    {
        return false
    }

    return machCpuName(image.u32At(8)) != "?"
}

// Adds everything a Mach-O image says about itself, one slice at a time when it carries several.
func reportMachO(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    if isMachFat(image)
    {
        image.bigEndian = true
        let magic = image.u32At(0)
        reportMachFat(image, report, magic == MachFatMagic64)
        return
    }

    let summary = reportMachImage(image, report, 0, image.fileSize, open: true)
    report.formatName = summary.wide ? "Mach-O 64" : "Mach-O 32"
    report.summary    = Format.toString("% · % · %", report.formatName, machFileTypeName(summary.kind), machCpuName(summary.cpu))
}

// What one slice turned out to be, so the file above it can be summarized.
private struct MachImageInfo
{
    cpu:  u32
    kind: u32
    wide: bool
}

// Reports a universal Mach-O: its big-endian slice table, and each slice as a complete image under
// its own group. `wide` selects the 64-bit `fat_arch_64` entries.
private func reportMachFat(image: *BinaryImage, report: *Report, wide: bool)
{
    // The wrapper itself is always big endian, whatever the slices inside it are.
    image.bigEndian = true

    let texts = texts()
    let count = cast(u64, image.u32At(4))
    let step  = wide ? 32_u64 : 20
    let shown = Math.min(count, ListLimit)
    let total = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.mo_Fat, total, texts.mo_FatDesc, offset: 0, length: 8 + count * step, open: true)

    var names: String
    for index in shown
    {
        let entryAt = 8 + index * step
        let cpu     = image.u32At(entryAt)
        let sliceAt = wide ? image.u64At(entryAt + 8) : cast(u64, image.u32At(entryAt + 8))
        let size    = wide ? image.u64At(entryAt + 16) : cast(u64, image.u32At(entryAt + 12))
        let label   = Format.toString(texts.mo_Slice, index)
        let stored  = displaySize(size)

        if not names.isEmpty()
        {
            names += ", "
        }

        names += machCpuName(cpu)

        report.beginGroup(label, machCpuName(cpu), stored, offset: sliceAt, length: size, open: true)
        report.hexField(entryAt, 4, "cputype", cast(u64, cpu), machCpuName(cpu))
        report.hexField(entryAt + 4, 4, "cpusubtype", cast(u64, image.u32At(entryAt + 4)))
        report.hexField(entryAt + 8, wide ? 8 : 4, "offset", sliceAt)
        let sizeOffset = wide ? entryAt + 16 : entryAt + 12
        let sizeWidth  = wide ? 8 : 4
        report.sizeField(sizeOffset, sizeWidth, "size", size)

        // Each slice is a complete image, so it is read exactly as a lone one would be — including
        // its own byte order, which the wrapper says nothing about.
        let loaded = sliceAt < image.fileSize ? Math.min(size, image.fileSize - sliceAt) : 0
        discard reportMachImage(image, report, sliceAt, loaded, open: false)
        image.bigEndian = true
        report.endGroup()
    }

    report.listCut(shown, count)
    report.endGroup()

    report.formatName = texts.fmt_MachOUniversal
    report.summary    = Format.toString("% · %", report.formatName, names)
}

// Adds one complete Mach-O image of `length` bytes found at `at`.
private func reportMachImage(image: *BinaryImage, report: *Report, at, length: u64, open: bool)->MachImageInfo
{
    var result: #returntype

    image.bigEndian = false
    let magic = image.u32At(at)
    image.bigEndian = magic == MachCigam32 or magic == MachCigam64
    result.wide     = magic == MachMagic64 or magic == MachCigam64

    let texts    = texts()
    let headerAt = at
    result.cpu  = image.u32At(headerAt + 4)
    result.kind = image.u32At(headerAt + 12)
    let count   = cast(u64, image.u32At(headerAt + 16))
    let cmdSize = cast(u64, image.u32At(headerAt + 20))
    let flags   = image.u32At(headerAt + 24)
    let names   = machFlagsText(flags)

    report.beginGroup(texts.mo_Header, machFileTypeName(result.kind), machCpuName(result.cpu), offset: headerAt, length: result.wide ? 32 : 28, open: open)
    report.hexField(headerAt, 4, "magic", cast(u64, magic), result.wide ? texts.pe_Image64 : texts.pe_Image32)
    report.hexField(headerAt + 4, 4, "cputype", cast(u64, result.cpu), machCpuName(result.cpu))
    report.hexField(headerAt + 8, 4, "cpusubtype", cast(u64, image.u32At(headerAt + 8)))
    report.hexField(headerAt + 12, 4, "filetype", cast(u64, result.kind), machFileTypeName(result.kind))
    report.numField(headerAt + 16, 4, "ncmds", count)
    report.sizeField(headerAt + 20, 4, "sizeofcmds", cmdSize)
    report.hexField(headerAt + 24, 4, "flags", cast(u64, flags), names)
    report.endGroup()

    reportMachCommands(image, report, at, length, headerAt + (result.wide ? 32_u64 : 28), count, cmdSize, result.wide, open)
    return result
}

// Reports the load commands of the image of `imageSize` bytes at `imageAt`, stopping at the first truncated or
// undersized command, then lists the libraries those commands link against.
private func reportMachCommands(image: *BinaryImage, report: *Report, imageAt, imageSize, at, count, totalSize: u64, wide, open: bool)
{
    let texts = texts()
    let shown = Math.min(count, ListLimit)
    let total = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.mo_Commands, total, texts.mo_CommandsDesc, offset: at, length: totalSize, open: open)

    var libraries: Array!{String}
    var scan = at
    for _ in shown
    {
        if not image.has(scan, 8)
        {
            break
        }

        let command = image.u32At(scan)
        let size    = cast(u64, image.u32At(scan + 4))
        if size < 8
        {
            break
        }

        report.beginGroup(machCommandName(command), "", "", offset: scan, length: size)
        report.hexField(scan, 4, "cmd", cast(u64, command), machCommandName(command))
        report.sizeField(scan + 4, 4, "cmdsize", size)
        reportMachCommandBody(image, report, imageAt, imageSize, scan, size, command, wide, ref libraries)
        report.endGroup()
        scan += size
    }

    report.listCut(shown, count)
    report.endGroup()

    if not libraries.isEmpty()
    {
        let counted = countText(libraries.count, texts.word_Library, texts.word_Libraries)
        report.beginGroup(texts.shr_Libraries, counted, "", open: open)
        for one in libraries
        {
            report.derived(one.toString(), "")
        }

        report.endGroup()
    }
}

// Adds the payload of one load command, for the commands that carry something a reader wants.
private func reportMachCommandBody(image: *BinaryImage, report: *Report, imageAt, imageSize, at, size: u64, command: u32, wide: bool, libraries: *Array!{String})
{
    let texts = texts()
    let kind  = command & 0x7FFFFFFF

    switch kind
    {
    case 0x01, 0x19:

        // A segment is a run of pages the loader maps, and the sections inside it are how a linker
        // divided that run. Both are worth naming, so both are.
        let name     = image.fixedTextAt(at + 8, 16)
        let valueAt  = at + 24
        let step     = wide ? 8_u64 : 4
        let fileAt   = image.scalarAt(valueAt + step * 2, step)
        let fileLen  = image.scalarAt(valueAt + step * 3, step)
        let maxProt  = image.u32At(valueAt + step * 4)
        let initial  = image.u32At(valueAt + step * 4 + 4)
        let sections = cast(u64, image.u32At(valueAt + step * 4 + 8))
        let maxText  = machProtectionText(maxProt)
        let iniText  = machProtectionText(initial)
        let guard    = Format.toString(texts.mo_Protection, maxText, iniText)

        report.field(at + 8, 16, "segname", name, guard)
        report.hexField(valueAt, step, "vmaddr", image.scalarAt(valueAt, step))
        report.sizeField(valueAt + step, step, "vmsize", image.scalarAt(valueAt + step, step))
        report.hexField(valueAt + step * 2, step, "fileoff", fileAt)
        report.sizeField(valueAt + step * 3, step, "filesize", fileLen)
        report.numField(valueAt + step * 4 + 8, 4, "nsects", sections)
        reportMachSections(image, report, imageAt, at + (wide ? 72_u64 : 56), sections, wide)

    case 0x0C, 0x0D, 0x18, 0x1F:
        let offset  = cast(u64, image.u32At(at + 8))
        let path    = image.cstringAt(at + offset, size > offset ? size - offset : 0)
        let current = machVersionText(image.u32At(at + 16))
        report.field(at + offset, path.length, "name", path)
        report.field(at + 16, 4, "current_version", current)
        if kind == 0x0C or kind == 0x18
        {
            libraries.add(path)
        }

    case 0x0E, 0x0F, 0x1C:
        let offset    = cast(u64, image.u32At(at + 8))
        let path      = image.cstringAt(at + offset, size > offset ? size - offset : 0)
        var fieldName = "name"
        var detail    = texts.shr_Interpreter
        if kind == 0x1C
        {
            fieldName = "path"
            detail    = ""
        }

        report.field(at + offset, path.length, fieldName, path, detail)

    case 0x1D:
        if size >= 16 and image.has(at, 16)
        {
            reportMachSignature(image, report, imageAt, imageSize, at)
        }

    case 0x1B:
        let identity = image.uuidTextAt(at + 8)
        report.field(at + 8, 16, "uuid", identity, texts.shr_BuildId)

    case 0x28:
        report.hexField(at + 8, 8, "entryoff", image.u64At(at + 8), texts.shr_Entry)
        report.sizeField(at + 16, 8, "stacksize", image.u64At(at + 16))

    case 0x02:
        report.hexField(at + 8, 4, "symoff", cast(u64, image.u32At(at + 8)))
        report.numField(at + 12, 4, "nsyms", cast(u64, image.u32At(at + 12)))
        report.hexField(at + 16, 4, "stroff", cast(u64, image.u32At(at + 16)))
        report.sizeField(at + 20, 4, "strsize", cast(u64, image.u32At(at + 20)))

    case 0x32:
        let minimum = machVersionText(image.u32At(at + 12))
        let sdk     = machVersionText(image.u32At(at + 16))
        report.numField(at + 8, 4, "platform", cast(u64, image.u32At(at + 8)))
        report.field(at + 12, 4, "minos", minimum)
        report.field(at + 16, 4, "sdk", sdk)
    }
}

// Reports where the code signature command at `at` stores the signature. The offset counts from the
// start of the image, and a range that leaves the image is only noted.
private func reportMachSignature(image: *BinaryImage, report: *Report, imageAt, imageSize, at: u64)
{
    let texts    = texts()
    let dataAt   = cast(u64, image.u32At(at + 8))
    let dataSize = cast(u64, image.u32At(at + 12))
    report.hexField(at + 8, 4, "dataoff", dataAt)
    report.sizeField(at + 12, 4, "datasize", dataSize)

    if dataAt > imageSize or dataSize > imageSize - dataAt
    {
        report.note(texts.mo_SignatureOutside)
        return
    }

    let stored = displaySize(dataSize)
    report.beginGroup(texts.mo_Signature, stored, "", offset: imageAt + dataAt, length: dataSize)
    report.endGroup()
}

// Reports the sections that follow a segment command. Their file offsets are relative to the image
// at `imageAt`, which is not the file start inside a universal binary.
private func reportMachSections(image: *BinaryImage, report: *Report, imageAt, at, count: u64, wide: bool)
{
    if not count
    {
        return
    }

    let texts = texts()
    let step  = wide ? 80_u64 : 68
    let shown = Math.min(count, ListLimit)
    let total = countText(count, texts.word_Section, texts.word_Sections)

    report.beginGroup(texts.shr_Sections, total, "", offset: at, length: count * step)

    for index in shown
    {
        let entryAt  = at + index * step
        let name     = image.fixedTextAt(entryAt, 16)
        let segment  = image.fixedTextAt(entryAt + 16, 16)
        let valueAt  = entryAt + 32
        let wideStep = wide ? 8_u64 : 4
        let size     = image.scalarAt(valueAt + wideStep, wideStep)
        let fileAt   = cast(u64, image.u32At(valueAt + wideStep * 2))
        let stored   = displaySize(size)

        report.beginGroup(name, segment, stored, offset: imageAt + fileAt, length: size)
        report.hexField(valueAt, wideStep, "addr", image.scalarAt(valueAt, wideStep))
        report.sizeField(valueAt + wideStep, wideStep, "size", size)
        report.hexField(valueAt + wideStep * 2, 4, "offset", fileAt)

        // Four words separate the file offset from the flags in both forms: the alignment, the
        // relocation offset, the relocation count, and then the flags themselves.
        report.hexField(valueAt + wideStep * 2 + 16, 4, "flags", cast(u64, image.u32At(valueAt + wideStep * 2 + 16)))
        report.endGroup()
    }

    report.listCut(shown, count)
    report.endGroup()
}

private func machFlagsText(value: u32)->String
{
    let names = [FlagName{0x000001, "NOUNDEFS"},
                 FlagName{0x000002, "INCRLINK"},
                 FlagName{0x000004, "DYLDLINK"},
                 FlagName{0x000008, "BINDATLOAD"},
                 FlagName{0x000010, "PREBOUND"},
                 FlagName{0x000020, "SPLIT_SEGS"},
                 FlagName{0x000080, "NOFIXPREBINDING"},
                 FlagName{0x000100, "PREBINDABLE"},
                 FlagName{0x000200, "ALLMODSBOUND"},
                 FlagName{0x000800, "CANONICAL"},
                 FlagName{0x001000, "WEAK_DEFINES"},
                 FlagName{0x002000, "BINDS_TO_WEAK"},
                 FlagName{0x008000, "TWOLEVEL"},
                 FlagName{0x200000, "PIE"},
                 FlagName{0x800000, "HAS_TLV_DESCRIPTORS"}]
    return flagsText(cast(u64, value), names)
}

private func machProtectionText(value: u32)->String
{
    let names = [FlagName{1, "READ"}, FlagName{2, "WRITE"}, FlagName{4, "EXECUTE"}]
    return flagsText(cast(u64, value), names)
}

// Returns the three-part version packed into one word.
private func machVersionText(value: u32)->String => Format.toString("%.%.%", value >> 16, (value >> 8) & 0xFF, value & 0xFF)
