#global internal
#global namespace Viewers.Binary

using Core

// Bytes every archive begins with.
private const ArMagic = "!<arch>\n"

// Size of the fixed header in front of every member.
private const ArHeaderSize = 60_u64

// Returns whether the file is an `ar` archive, which is what a static or import library is.
func isArchive(image: *BinaryImage)->bool => image.matches(0, ArMagic)

// Adds every member of an archive, and what the members that are not objects are for.
//
// A library is a directory before it is a container: what a linker actually reads first is the
// symbol index, because that is what says which member has to be pulled in at all.
func reportArchive(image: *BinaryImage, report: *Report)
    where ends report.rows
{
    image.bigEndian = false

    let texts = texts()
    report.beginGroup(texts.ar_Archive, ArMagic[0 until 7], "", offset: 0, length: 8, open: true)
    report.endGroup()

    // The members are counted first: the group above the list has to name how many there are, and
    // the chain has to be walked to know that.
    var offsets: Array!{u64}
    var scan     = 8_u64
    var complete = true
    while scan + ArHeaderSize <= image.bytes.count and offsets.count < ListLimit
    {
        let size = arDecimalAt(image, scan + 48, 10)
        if not image.matches(scan + 58, "`\n")
        {
            complete = false
            break
        }

        offsets.add(scan)
        scan += ArHeaderSize + size + (size & 1)
    }

    if scan < image.fileSize and offsets.count < ListLimit and complete and not image.isBounded()
    {
        complete = false
    }

    let longNamesAt = arLongNamesAt(image, offsets.toSlice())
    let members     = countText(offsets.count, texts.word_Member, texts.word_Members)
    var objects     = 0_u64
    var imports     = 0_u64

    report.beginGroup(texts.ar_Members, members, "", offset: 8, length: image.bytes.count - 8, open: true)

    for at in offsets
    {
        let rawName = image.fixedTextAt(at, 16)
        let size    = arDecimalAt(image, at + 48, 10)
        let dataAt  = at + ArHeaderSize
        let name    = arMemberName(image, rawName, longNamesAt)
        let stored  = displaySize(size)

        report.beginGroup(name, stored, "", offset: dataAt, length: size)
        reportArHeader(image, report, at, size)

        if rawName == "/" or rawName == "/SYM64/"
        {
            reportArLinkerMember(image, report, dataAt, size, rawName == "/" and at == offsets[0])
        }
        else if rawName == "//"
        {
            report.derived(texts.ar_LongNames, stored)
        }
        else if size >= PeFileHeaderSize and image.has(dataAt, PeFileHeaderSize)
        {
            let available = Math.min(size, image.bytes.count - dataAt)
            var member: BinaryImage
            member.bytes    = image.bytes[dataAt until dataAt + available]
            member.fileSize = size
            if member.u16At(0) == 0 and member.u16At(2) == 0xFFFF and member.u16At(4) == 0
            {
                reportArImportMember(ref member, report, dataAt)
                imports += 1
            }
            else if isCoffObject(ref member)
            {
                let machine = member.u16At(0)
                report.hexField(dataAt, 2, "Machine", cast(u64, machine), peMachineName(machine))
                report.numField(dataAt + 2, 2, "NumberOfSections", cast(u64, member.u16At(2)))
                report.numField(dataAt + 12, 4, "NumberOfSymbols", cast(u64, member.u32At(12)))
                objects += 1
            }
        }

        report.endGroup()
    }

    if not complete
    {
        report.note(texts.ar_Malformed)
    }

    report.listCut(offsets.count, offsets.count)
    report.endGroup()

    report.formatName = imports > objects ? texts.fmt_ImportLibrary : texts.fmt_StaticLibrary
    report.summary    = Format.toString("% · %", report.formatName, members)
}

// Adds the fields of the fixed header in front of one member.
private func reportArHeader(image: *BinaryImage, report: *Report, at, size: u64)
{
    let texts    = texts()
    let modified = epochText(arDecimalAt(image, at + 16, 12))
    let owner    = image.fixedTextAt(at + 28, 12)
    let mode     = image.fixedTextAt(at + 40, 8)

    report.field(at + 16, 12, texts.ar_Modified, modified)
    if not owner.isEmpty()
    {
        report.field(at + 28, 12, texts.ar_Owner, owner)
    }

    if not mode.isEmpty()
    {
        report.field(at + 40, 8, texts.ar_Mode, mode)
    }

    report.numField(at + 48, 10, "Size", size)
}

// Adds the symbol index a linker reads before anything else in the archive.
private func reportArLinkerMember(image: *BinaryImage, report: *Report, at, size: u64, first: bool)
{
    let texts = texts()
    report.beginGroup(texts.ar_Linker, "", texts.ar_LinkerDesc, offset: at, length: size)

    // The first directory is written big endian whatever the target, and the second little endian.
    // They are two views of the same index, so only one of them is ever read.
    image.bigEndian = first
    defer image.bigEndian = false

    var count    = cast(u64, image.u32At(at))
    var namesAt  = at + 4 + count * 4
    var offsetAt = at + 4

    if not first
    {
        let memberCount = cast(u64, image.u32At(at))
        count    = cast(u64, image.u32At(at + 4 + memberCount * 4))
        offsetAt = at + 4 + memberCount * 4 + 4
        namesAt  = offsetAt + count * 2
        report.numField(at, 4, "NumberOfMembers", memberCount)
    }

    let symbols = countText(count, texts.word_Symbol, texts.word_Symbols)
    report.field(at, 4, "NumberOfSymbols", symbols)

    let shown  = Math.min(count, ListLimit)
    var nameAt = namesAt
    for index in shown
    {
        let name = image.cstringAt(nameAt)
        if name.isEmpty()
        {
            break
        }

        let target = first ? cast(u64, image.u32At(offsetAt + index * 4)) : cast(u64, image.u16At(offsetAt + index * 2))
        let value  = first ? hexText(target, 8) : Format.toString("%", target)
        report.field(nameAt, name.length + 1, name, value)
        nameAt += name.length + 1
    }

    report.listCut(shown, count)
    report.endGroup()
}

// Reads a short import from the member while keeping the field offsets relative to the file.
private func reportArImportMember(member: *BinaryImage, report: *Report, at: u64)
{
    let texts     = texts()
    let machine   = member.u16At(6)
    let ordinal   = member.u16At(16)
    let flags     = member.u16At(18)
    let size      = cast(u64, member.u32At(12))
    let end       = Math.min(PeFileHeaderSize + size, member.bytes.count)
    let symbol    = arImportName(member, PeFileHeaderSize, end)
    let libraryAt = PeFileHeaderSize + symbol.length + 1
    let library   = symbol.length ? arImportName(member, libraryAt, end) : String{}
    let stamp     = epochText(cast(u64, member.u32At(8)))
    let origin    = library.length ? Format.toString(texts.ar_ImportDll, library) : String{}

    report.beginGroup(texts.ar_Import, symbol, origin, offset: at, length: PeFileHeaderSize)
    report.hexField(at + 6, 2, "Machine", cast(u64, machine), peMachineName(machine))
    report.field(at + 8, 4, "TimeDateStamp", stamp)
    report.sizeField(at + 12, 4, "SizeOfData", size)
    report.numField(at + 16, 2, "OrdinalOrHint", cast(u64, ordinal))
    report.hexField(at + 18, 2, "Type", cast(u64, flags), arImportTypeName(flags))
    if symbol.length
    {
        report.field(at + PeFileHeaderSize, symbol.length + 1, texts.fld_Symbol, symbol)
    }

    if library.length
    {
        report.field(at + libraryAt, library.length + 1, texts.ar_ImportDll, library)
    }

    report.endGroup()
}

private func arImportName(member: *BinaryImage, at, end: u64)->String
{
    if at >= end
    {
        return {}
    }

    let name = member.cstringAt(at, Math.min(end - at, 512_u64))
    let nul  = at + name.length
    return nul < end and member.u8At(nul) == 0 ? name : String{}
}

// Returns what a linker is being asked to generate for one imported symbol.
private func arImportTypeName(value: u16)->string
{
    // The low two bits say what the symbol is, and the next three how its name was decorated.
    switch value & 3
    {
    case 0: return "CODE"
    case 1: return "DATA"
    case 2: return "CONST"
    }

    return "?"
}

// Returns where the member holding the long file names starts, or `Swag.U64.Max`.
private func arLongNamesAt(image: *BinaryImage, offsets: [..] const u64)->u64
{
    for at in offsets where image.fixedTextAt(at, 16) == "//"
    {
        return at + ArHeaderSize
    }

    return Swag.U64.Max
}

// Returns the real name of a member.
//
// Three conventions live in the same sixteen bytes: a plain name, a GNU name closed by a slash, and
// a slash followed by an offset into the member that holds the names too long to fit here.
private func arMemberName(image: *BinaryImage, raw: string, longNamesAt: u64)->String
{
    if raw.count == 0
    {
        return NoValue
    }

    if raw[0] == '/'_u8 and raw.count > 1 and raw[1] >= '0'_u8 and raw[1] <= '9'_u8
    {
        if longNamesAt == Swag.U64.Max
        {
            return raw
        }

        var offset = 0_u64
        for index in 1 until raw.count
        {
            if raw[index] < '0'_u8 or raw[index] > '9'_u8
            {
                break
            }

            offset = offset * 10 + cast(u64, raw[index] - '0'_u8)
        }

        let name = image.cstringAt(longNamesAt + offset)
        return name.isEmpty() ? raw : name
    }

    // GNU archives close a short name with a slash so a trailing blank cannot be part of it.
    if raw[raw.count - 1] == '/'_u8 and raw.count > 1
    {
        return raw[0 until raw.count - 1]
    }

    return raw
}

// Returns the decimal number written in ASCII across `length` bytes, blanks ignored.
private func arDecimalAt(image: *BinaryImage, at, length: u64)->u64
{
    var result = 0_u64
    for index in length
    {
        let value = image.u8At(at + index)
        if value == ' '_u8
        {
            continue
        }

        if value < '0'_u8 or value > '9'_u8
        {
            break
        }

        result = result * 10 + cast(u64, value - '0'_u8)
    }

    return result
}
