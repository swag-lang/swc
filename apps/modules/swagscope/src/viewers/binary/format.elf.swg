#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

// Bytes every ELF file begins with.
private const ElfMagic = "\x7FELF"

// One section header, kept so the dynamic section can be reached and its strings resolved.
private struct ElfSection
{
    name:      String
    kind:      u32
    flags:     u64
    address:   u64
    offset:    u64
    size:      u64
    link:      u32
    entrySize: u64
}

// Returns whether the file begins with the ELF identity bytes.
func isElfImage(image: *BinaryImage)->bool => image.matches(0, ElfMagic)

// Returns what an ELF file is for.
func elfTypeName(value: u16)->string
{
    switch value
    {
    case 0: return "ET_NONE"
    case 1: return "ET_REL"
    case 2: return "ET_EXEC"
    case 3: return "ET_DYN"
    case 4: return "ET_CORE"
    }

    return "ET_OS"
}

// Returns the processor an ELF machine identifier names.
func elfMachineName(value: u16)->string
{
    switch value
    {
    case 2:   return "SPARC"
    case 3:   return "Intel 386"
    case 8:   return "MIPS"
    case 20:  return "PowerPC"
    case 21:  return "PowerPC 64"
    case 22:  return "IBM S/390"
    case 40:  return "ARM"
    case 42:  return "Hitachi SH"
    case 43:  return "SPARC v9"
    case 50:  return "Intel Itanium"
    case 62:  return "x86-64"
    case 183: return "AArch64"
    case 224: return "AMD GPU"
    case 243: return "RISC-V"
    case 258: return "LoongArch"
    }

    return "?"
}

// Returns the operating system whose conventions the file follows.
func elfOsAbiName(value: u8)->string
{
    switch value
    {
    case 0:  return "SYSV"
    case 1:  return "HPUX"
    case 2:  return "NETBSD"
    case 3:  return "LINUX"
    case 6:  return "SOLARIS"
    case 9:  return "FREEBSD"
    case 12: return "OPENBSD"
    case 64: return "ARM_AEABI"
    case 97: return "ARM"
    }

    return "?"
}

// Returns what one program header asks the loader to do.
func elfSegmentName(value: u32)->string
{
    switch value
    {
    case 0:          return "PT_NULL"
    case 1:          return "PT_LOAD"
    case 2:          return "PT_DYNAMIC"
    case 3:          return "PT_INTERP"
    case 4:          return "PT_NOTE"
    case 5:          return "PT_SHLIB"
    case 6:          return "PT_PHDR"
    case 7:          return "PT_TLS"
    case 0x6474E550: return "PT_GNU_EH_FRAME"
    case 0x6474E551: return "PT_GNU_STACK"
    case 0x6474E552: return "PT_GNU_RELRO"
    case 0x6474E553: return "PT_GNU_PROPERTY"
    }

    return "PT_OS"
}

// Returns what one section holds.
func elfSectionKindName(value: u32)->string
{
    switch value
    {
    case 0:          return "SHT_NULL"
    case 1:          return "SHT_PROGBITS"
    case 2:          return "SHT_SYMTAB"
    case 3:          return "SHT_STRTAB"
    case 4:          return "SHT_RELA"
    case 5:          return "SHT_HASH"
    case 6:          return "SHT_DYNAMIC"
    case 7:          return "SHT_NOTE"
    case 8:          return "SHT_NOBITS"
    case 9:          return "SHT_REL"
    case 11:         return "SHT_DYNSYM"
    case 14:         return "SHT_INIT_ARRAY"
    case 15:         return "SHT_FINI_ARRAY"
    case 16:         return "SHT_PREINIT_ARRAY"
    case 17:         return "SHT_GROUP"
    case 18:         return "SHT_SYMTAB_SHNDX"
    case 0x6FFFFFF6: return "SHT_GNU_HASH"
    case 0x6FFFFFFE: return "SHT_GNU_VERNEED"
    case 0x6FFFFFFF: return "SHT_GNU_VERSYM"
    }

    return "SHT_OS"
}

// Returns what one dynamic entry tells the dynamic loader.
func elfDynamicTagName(value: u64)->string
{
    switch value
    {
    case 0:          return "DT_NULL"
    case 1:          return "DT_NEEDED"
    case 2:          return "DT_PLTRELSZ"
    case 3:          return "DT_PLTGOT"
    case 4:          return "DT_HASH"
    case 5:          return "DT_STRTAB"
    case 6:          return "DT_SYMTAB"
    case 7:          return "DT_RELA"
    case 8:          return "DT_RELASZ"
    case 9:          return "DT_RELAENT"
    case 10:         return "DT_STRSZ"
    case 11:         return "DT_SYMENT"
    case 12:         return "DT_INIT"
    case 13:         return "DT_FINI"
    case 14:         return "DT_SONAME"
    case 15:         return "DT_RPATH"
    case 16:         return "DT_SYMBOLIC"
    case 17:         return "DT_REL"
    case 18:         return "DT_RELSZ"
    case 19:         return "DT_RELENT"
    case 20:         return "DT_PLTREL"
    case 21:         return "DT_DEBUG"
    case 22:         return "DT_TEXTREL"
    case 23:         return "DT_JMPREL"
    case 24:         return "DT_BIND_NOW"
    case 25:         return "DT_INIT_ARRAY"
    case 26:         return "DT_FINI_ARRAY"
    case 27:         return "DT_INIT_ARRAYSZ"
    case 28:         return "DT_FINI_ARRAYSZ"
    case 29:         return "DT_RUNPATH"
    case 30:         return "DT_FLAGS"
    case 0x6FFFFFFB: return "DT_FLAGS_1"
    case 0x6FFFFFFE: return "DT_VERNEED"
    case 0x6FFFFFFF: return "DT_VERNEEDNUM"
    case 0x6FFFFFF0: return "DT_VERSYM"
    case 0x6FFFFFFD: return "DT_VERDEFNUM"
    }

    return "DT_OS"
}

// Adds everything an ELF file says about itself: how it is loaded, how it is linked, and what it
// needs at run time.
func reportElfImage(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    let texts = texts()
    let is64  = image.u8At(4) == 2
    let order = image.u8At(5)
    image.bigEndian = order == 2

    let wide     = is64 ? 8_u64 : 4
    let headerAt = 16_u64
    let kind     = image.u16At(headerAt)
    let machine  = image.u16At(headerAt + 2)
    let entry    = image.scalarAt(headerAt + 8, wide)
    let phoff    = image.scalarAt(headerAt + 8 + wide, wide)
    let shoff    = image.scalarAt(headerAt + 8 + wide * 2, wide)
    let tailAt   = headerAt + 8 + wide * 3
    let phentsz  = cast(u64, image.u16At(tailAt + 6))
    let phnum    = cast(u64, image.u16At(tailAt + 8))
    let shentsz  = cast(u64, image.u16At(tailAt + 10))
    let shnum    = cast(u64, image.u16At(tailAt + 12))
    let shstrndx = cast(u64, image.u16At(tailAt + 14))

    report.beginGroup(texts.elf_Header, "", "", offset: 0, length: tailAt + 16, open: true)
    report.beginGroup(texts.elf_Identity, "ELF", "", offset: 0, length: 16)
    report.numField(4, 1, "EI_CLASS", cast(u64, image.u8At(4)), is64 ? texts.elf_Class64 : texts.elf_Class32)
    report.numField(5, 1, "EI_DATA", cast(u64, order), order == 2 ? texts.elf_Big : texts.elf_Little)
    report.numField(6, 1, "EI_VERSION", cast(u64, image.u8At(6)))
    report.numField(7, 1, "EI_OSABI", cast(u64, image.u8At(7)), elfOsAbiName(image.u8At(7)))
    report.numField(8, 1, "EI_ABIVERSION", cast(u64, image.u8At(8)))
    report.endGroup()

    report.hexField(headerAt, 2, "e_type", cast(u64, kind), elfTypeName(kind))
    report.hexField(headerAt + 2, 2, "e_machine", cast(u64, machine), elfMachineName(machine))
    report.numField(headerAt + 4, 4, "e_version", cast(u64, image.u32At(headerAt + 4)))
    report.hexField(headerAt + 8, wide, "e_entry", entry)
    report.hexField(headerAt + 8 + wide, wide, "e_phoff", phoff)
    report.hexField(headerAt + 8 + wide * 2, wide, "e_shoff", shoff)
    report.hexField(tailAt, 4, "e_flags", cast(u64, image.u32At(tailAt)))
    report.numField(tailAt + 4, 2, "e_ehsize", cast(u64, image.u16At(tailAt + 4)))
    report.numField(tailAt + 6, 2, "e_phentsize", phentsz)
    report.numField(tailAt + 8, 2, "e_phnum", phnum)
    report.numField(tailAt + 10, 2, "e_shentsize", shentsz)
    report.numField(tailAt + 12, 2, "e_shnum", shnum)
    report.numField(tailAt + 14, 2, "e_shstrndx", shstrndx)
    report.endGroup()

    reportElfSegments(image, report, phoff, phentsz, phnum, is64)

    let sections = readElfSections(image, shoff, shentsz, shnum, shstrndx, is64)
    reportElfSections(image, report, sections.toSlice(), shoff, shentsz, is64)
    reportElfDynamic(image, report, sections.toSlice(), is64)
    reportElfNotes(image, report, sections.toSlice(), machine, is64)

    let counted = countText(shnum, texts.word_Section, texts.word_Sections)
    report.formatName = is64 ? "ELF64" : "ELF32"
    report.summary    = Format.toString("% · % · % · %", report.formatName, elfTypeName(kind), elfMachineName(machine), counted)
}

// Reports the program header table, each segment as a group spanning the bytes it loads from the
// file. Reports nothing when the header gives no table.
private func reportElfSegments(image: *BinaryImage, report: *Report, at, entrySize, count: u64, is64: bool)
{
    if not at or not count
    {
        return
    }

    let texts = texts()
    let shown = Math.min(count, ListLimit)
    let total = countText(count, texts.word_Entry, texts.word_Entries)

    report.beginGroup(texts.elf_Programs, total, texts.elf_ProgramsDesc, offset: at, length: count * entrySize, open: true)

    for index in shown
    {
        let entryAt  = at + index * entrySize
        let kind     = image.u32At(entryAt)
        let flags    = is64 ? image.u32At(entryAt + 4) : image.u32At(entryAt + 24)
        let valuesAt = is64 ? entryAt + 8 : entryAt + 4
        let wide     = is64 ? 8_u64 : 4
        let fileSize = image.scalarAt(valuesAt + wide * 3, wide)
        let address  = hexText(image.scalarAt(valuesAt + wide, wide), is64 ? 16 : 8)
        let mapped   = elfSegmentFlagsText(flags)

        report.beginGroup(elfSegmentName(kind), address, mapped, offset: image.scalarAt(valuesAt, wide), length: fileSize)
        report.hexField(entryAt, 4, "p_type", cast(u64, kind), elfSegmentName(kind))
        report.hexField(is64 ? entryAt + 4 : entryAt + 24, 4, "p_flags", cast(u64, flags), mapped)
        report.hexField(valuesAt, wide, "p_offset", image.scalarAt(valuesAt, wide))
        report.hexField(valuesAt + wide, wide, "p_vaddr", image.scalarAt(valuesAt + wide, wide))
        report.hexField(valuesAt + wide * 2, wide, "p_paddr", image.scalarAt(valuesAt + wide * 2, wide))
        report.sizeField(valuesAt + wide * 3, wide, "p_filesz", fileSize)
        report.sizeField(valuesAt + wide * 4, wide, "p_memsz", image.scalarAt(valuesAt + wide * 4, wide))
        report.hexField(valuesAt + wide * 5, wide, "p_align", image.scalarAt(valuesAt + wide * 5, wide))
        report.endGroup()
    }

    report.listCut(shown, count)
    report.endGroup()
}

private func elfSegmentFlagsText(value: u32)->String
{
    let names = [FlagName{1, "PF_X"}, FlagName{2, "PF_W"}, FlagName{4, "PF_R"}]
    return flagsText(cast(u64, value), names)
}

private func elfSectionFlagsText(value: u64)->String
{
    let names = [FlagName{0x001, "SHF_WRITE"},
                 FlagName{0x002, "SHF_ALLOC"},
                 FlagName{0x004, "SHF_EXECINSTR"},
                 FlagName{0x010, "SHF_MERGE"},
                 FlagName{0x020, "SHF_STRINGS"},
                 FlagName{0x040, "SHF_INFO_LINK"},
                 FlagName{0x080, "SHF_LINK_ORDER"},
                 FlagName{0x200, "SHF_GROUP"},
                 FlagName{0x400, "SHF_TLS"},
                 FlagName{0x800, "SHF_COMPRESSED"}]
    return flagsText(value, names)
}

// Reads the section table, resolving each name through the section that holds them.
private func readElfSections(image: *BinaryImage, at, entrySize, count, stringIndex: u64, is64: bool)->Array!{ElfSection}
{
    var result: #returntype
    if not at or not count
    {
        return result
    }

    let wide      = is64 ? 8_u64 : 4
    let namesAt   = at + stringIndex * entrySize
    let stringsAt = stringIndex < count ? image.scalarAt(namesAt + 8 + wide * 2, wide) : 0

    for index in Math.min(count, ListLimit)
    {
        let entryAt = at + index * entrySize

        with var section: ElfSection
        {
            .kind      = image.u32At(entryAt + 4)
            .flags     = image.scalarAt(entryAt + 8, wide)
            .address   = image.scalarAt(entryAt + 8 + wide, wide)
            .offset    = image.scalarAt(entryAt + 8 + wide * 2, wide)
            .size      = image.scalarAt(entryAt + 8 + wide * 3, wide)
            .link      = image.u32At(entryAt + 8 + wide * 4)
            .entrySize = image.scalarAt(entryAt + 16 + wide * 5, wide)
        }

        if stringsAt
        {
            section.name = image.cstringAt(stringsAt + cast(u64, image.u32At(entryAt)), 128)
        }

        result.add(#move section)
    }

    return result
}

// Reports the section header table from the decoded `sections`, each section as a group spanning
// the bytes it stores, or a note when the file has no section table.
private func reportElfSections(image: *BinaryImage, report: *Report, sections: [..] const ElfSection, at, entrySize: u64, is64: bool)
{
    let texts = texts()
    if not at
    {
        report.note(texts.elf_NoSections)
        return
    }

    let wide  = is64 ? 8_u64 : 4
    let total = countText(sections.count, texts.word_Section, texts.word_Sections)
    report.beginGroup(texts.shr_Sections, total, texts.elf_SectionsDesc, offset: at, length: sections.count * entrySize, open: true)

    for section, index in sections
    {
        let entryAt = at + index * entrySize
        let names   = elfSectionFlagsText(section.flags)
        let stored  = displaySize(section.size)
        var label   = section.name
        if label.isEmpty()
        {
            label = Format.toString("[%]", index)
        }

        // A `SHT_NOBITS` section is reserved in memory and stored nowhere, so it is given no range:
        // a search hit can never be inside bytes the file does not carry.
        let holds         = section.kind != 8
        let sectionOffset = holds ? section.offset : Swag.U64.Max
        let sectionLength = holds ? section.size : 0
        report.beginGroup(label, elfSectionKindName(section.kind), stored, offset: sectionOffset, length: sectionLength)
        report.hexField(entryAt + 4, 4, "sh_type", cast(u64, section.kind), elfSectionKindName(section.kind))
        report.hexField(entryAt + 8, wide, "sh_flags", section.flags, names)
        report.hexField(entryAt + 8 + wide, wide, "sh_addr", section.address)
        report.hexField(entryAt + 8 + wide * 2, wide, "sh_offset", section.offset)
        report.sizeField(entryAt + 8 + wide * 3, wide, "sh_size", section.size)
        report.numField(entryAt + 8 + wide * 4, 4, "sh_link", cast(u64, section.link))
        report.numField(entryAt + 12 + wide * 4, 4, "sh_info", cast(u64, image.u32At(entryAt + 12 + wide * 4)))
        report.numField(entryAt + 16 + wide * 5, wide, "sh_entsize", section.entrySize)
        report.endGroup()
    }

    report.endGroup()
}

// Adds the dynamic section, which is the whole of what a shared library asks of its loader.
private func reportElfDynamic(image: *BinaryImage, report: *Report, sections: [..] const ElfSection, is64: bool)
{
    var dynamic: maybe *const ElfSection
    for section in sections where section.kind == 6
    {
        dynamic = section
        break
    }

    if not dynamic
    {
        return
    }

    // The strings a dynamic entry names live in the section it links to, which is `.dynstr`.
    let texts     = texts()
    let wide      = is64 ? 8_u64 : 4
    let at        = dynamic.offset
    var stringsAt = 0_u64
    if cast(u64, dynamic.link) < sections.count
    {
        stringsAt = sections[dynamic.link].offset
    }

    var entries: Array!{u64}
    var needed:  Array!{String}
    let entrySize = wide * 2
    for index in Math.min(dynamic.size / entrySize, ListLimit)
    {
        let offset = index * entrySize
        if not image.has(at, offset + entrySize)
        {
            break
        }

        let entryAt = at + offset
        entries.add(entryAt)
        if not image.scalarAt(entryAt, wide)
        {
            break
        }
    }

    let total = countText(entries.count, texts.word_Entry, texts.word_Entries)
    report.beginGroup(texts.elf_Dynamic, total, texts.elf_DynamicDesc, offset: at, length: dynamic.size, open: true)

    for entryAt in entries
    {
        let tag   = image.scalarAt(entryAt, wide)
        let value = image.scalarAt(entryAt + wide, wide)

        // A handful of tags name a string rather than an address, and those are the ones a reader
        // actually came for: what this file needs, and what it calls itself.
        if stringsAt and (tag == 1 or tag == 14 or tag == 15 or tag == 29)
        {
            let text = image.cstringAt(stringsAt + value, 512)
            report.field(entryAt, wide * 2, elfDynamicTagName(tag), text)
            if tag == 1
            {
                needed.add(text)
            }

            continue
        }

        if tag == 0x6FFF_FFFB
        {
            let names = [FlagName{0x0000_0001, "NOW"},
                         FlagName{0x0000_0002, "GLOBAL"},
                         FlagName{0x0000_0008, "NODELETE"},
                         FlagName{0x0000_0800, "NODEFLIB"},
                         FlagName{0x0800_0000, "PIE"}]
            report.hexField(entryAt + wide, wide, elfDynamicTagName(tag), value, flagsText(value, names))
        }
        else
        {
            report.hexField(entryAt, wide * 2, elfDynamicTagName(tag), value)
        }
    }

    report.endGroup()

    if not needed.isEmpty()
    {
        let count = countText(needed.count, texts.word_Library, texts.word_Libraries)
        report.beginGroup(texts.shr_Libraries, count, "", open: true)
        for one in needed
        {
            report.derived(one.toString(), "")
        }

        report.endGroup()
    }
}

// Reports x86-64 ISA requirements and usage from a bounded GNU property descriptor.
private func reportElfIsaProperties(image: *BinaryImage, report: *Report, section: *const ElfSection, is64: bool)
{
    const NoteHeaderSize     = 16_u64
    const PropertyHeaderSize = 8_u64
    const PropertyNote       = 5_u32
    const IsaNeeded          = 0xC000_8002_u32
    const IsaUsed            = 0xC001_0002_u32
    let at = section.offset
    if section.size < NoteHeaderSize or
       not image.has(at, section.size) or
       image.u32At(at) != 4 or
       image.u32At(at + 8) != PropertyNote or
       not image.matches(at + 12, "GNU\0")
    {
        return
    }

    let descSize = cast(u64, image.u32At(at + 4))
    if descSize > section.size - NoteHeaderSize
    {
        return
    }

    let end       = at + NoteHeaderSize + descSize
    let alignment = is64 ? 8_u64 : 4
    let names     = [FlagName{1, "x86-64-baseline"}, FlagName{2, "x86-64-v2"},
                     FlagName{4, "x86-64-v3"}, FlagName{8, "x86-64-v4"}]
    var cursor = at + NoteHeaderSize
    for _ in ListLimit
    {
        if end - cursor < PropertyHeaderSize
        {
            break
        }

        let kind    = image.u32At(cursor)
        let size    = cast(u64, image.u32At(cursor + 4))
        let padded  = (size + alignment - 1) & ~(alignment - 1)
        let valueAt = cursor + PropertyHeaderSize
        if padded > end - valueAt
        {
            break
        }

        if size == 4 and (kind == IsaNeeded or kind == IsaUsed)
        {
            let label = kind == IsaNeeded ? texts().elf_X86IsaNeeded : texts().elf_X86IsaUsed
            let value = cast(u64, image.u32At(valueAt))
            report.hexField(valueAt, 4, label, value, flagsText(value, names))
        }

        cursor = valueAt + padded
    }
}

// Adds the interpreter path, build identity and supported GNU properties.
private func reportElfNotes(image: *BinaryImage, report: *Report, sections: [..] const ElfSection, machine: u16, is64: bool)
{
    let texts = texts()
    for section in sections
    {
        if section.name == ".interp"
        {
            let path = image.cstringAt(section.offset, 512)
            report.field(section.offset, section.size, texts.shr_Interpreter, path)
            continue
        }

        if machine == 62 and section.kind == 7 and section.name == ".note.gnu.property"
        {
            reportElfIsaProperties(image, report, section, is64)
            continue
        }

        if section.name != ".note.gnu.build-id"
        {
            continue
        }

        // A note is a name length, a payload length, a kind, the padded name, then the payload.
        let nameSize    = cast(u64, image.u32At(section.offset))
        let payloadSize = cast(u64, image.u32At(section.offset + 4))
        let payloadAt   = section.offset + 12 + ((nameSize + 3) & ~3_u64)

        var text: Array!{u8}
        for index in Math.min(payloadSize, 64_u64)
        {
            let value  = image.u8At(payloadAt + index)
            let digits = [cast(u8, value >> 4), value & 0xF]
            for nibble in digits
            {
                text.add(nibble < 10 ? '0'_u8 + nibble : 'a'_u8 + nibble - 10)
            }
        }

        if text.isEmpty()
        {
            continue
        }

        report.field(payloadAt, payloadSize, texts.shr_BuildId, cast(string, text.toSlice()))
    }
}
