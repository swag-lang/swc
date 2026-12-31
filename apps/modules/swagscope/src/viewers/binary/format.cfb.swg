#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

private const CfbMagic: [8] u8  = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
private const CfbHeaderSize     = 512_u64
const CfbEntrySize              = 128_u64
private const CfbInlineFatLimit = 109_u64
private const CfbDirectoryLimit = 4096_u64
private const CfbTreeDepthLimit = 64_u64
private const CfbMiniCutoff     = 4096_u64
private const CfbMiniSectorSize = 64_u64
private const CfbEndOfChain     = 0xFFFF_FFFE_u32
private const CfbNoStream       = 0xFFFF_FFFF_u32
private const CfbFatSector      = 0xFFFF_FFFD_u32
const CfbMsiClass               = "000C1084-0000-0000-C000-000000000046"
private const CfbMsiTablePrefix = "\u4840"
private const CfbMsiAlphabet    = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._"

func isCompoundFile(image: *BinaryImage)->bool => image.matches(0, CfbMagic)

// MSI packs pairs of characters from its 64-character alphabet starting at U+3800,
// single characters at U+4800, and prefixes table names with U+4840.
func msiDirectoryAlias(name: string)->struct {name: String, table: bool}
{
    var result: #returntype
    result.table = Utf8.startsWith(name, CfbMsiTablePrefix)
    let bytes = cast([..] const u8, name)
    var at    = result.table ? cast(u64, CfbMsiTablePrefix.count) : 0
    while at < bytes.count
    {
        let {c, eat} = Utf8.decodeRune(bytes[at to])
        let code     = cast(u32, c)
        at += eat
        if code >= 0x3800 and code < 0x4800
        {
            let packed = code - 0x3800
            result.name.append(CfbMsiAlphabet[packed & 63])
            result.name.append(CfbMsiAlphabet[packed >> 6])
        }
        else if code >= 0x4800 and code < 0x4840
        {
            result.name.append(CfbMsiAlphabet[code - 0x4800])
        }
        else
        {
            result.name.append(c)
        }
    }

    return result
}

struct CfbDirectory
{
    #[Swag.View]
    image:           *BinaryImage
    sectorSize:      u64
    physicalSectors: u64
    version:         u16
    fat:             Array!{u32}
    directory:       Array!{u32}
    visited:         HashSet!{u32}
    miniFat:         Array!{u32}
    rootChain:       Array!{u32}
    miniReady:       bool
}

impl CfbDirectory
{
    mtd const sectorOffset(sector: u32)->u64 fail
    {
        if sector >= .physicalSectors or sector > 0xFFFF_FFFA_u32
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
        }

        let offset = (cast(u64, sector) + 1) * .sectorSize
        if not .image.has(offset, .sectorSize)
        {
            fail Errors.UnsupportedFormatError{texts().cfb_OutsidePrefix}
        }

        return offset
    }

    mtd const successor(sector: u32)->u32 fail
    {
        let perSector = .sectorSize / 4
        let slot      = cast(u64, sector) / perSector
        if slot >= .fat.count
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
        }

        let offset = try .sectorOffset(.fat[slot])
        return .image.u32At(offset + (cast(u64, sector) % perSector) * 4)
    }

    mtd load(fatCount, directoryCount, firstDirectory: u32) fail
        where ends .directory
        where ends .fat
    {
        if not fatCount or not .physicalSectors
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
        }

        // The header lists the first allocation sectors. A larger file lists the others in a chain
        // of sectors, each ending with the number of the next one.
        var seen: HashSet!{u32}
        var table = 76_u64
        var slots = cast(u64, CfbInlineFatLimit)
        var next  = .image.u32At(68)
        var slot  = 0_u64
        for _ in cast(u64, fatCount)
        {
            if slot == slots
            {
                table = try .sectorOffset(next)
                if seen.contains(next)
                {
                    fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
                }

                seen.add(next)
                slots = .sectorSize / 4 - 1
                next  = .image.u32At(table + slots * 4)
                slot  = 0
            }

            let sector = .image.u32At(table + slot * 4)
            discard try .sectorOffset(sector)
            if seen.contains(sector)
            {
                fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
            }

            seen.add(sector)
            .fat.add(sector)
            slot += 1
        }

        for sector in .fat
        {
            if try .successor(sector) != CfbFatSector
            {
                fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
            }
        }

        let limit  = CfbDirectoryLimit / (.sectorSize / CfbEntrySize)
        var sector = firstDirectory
        while sector != CfbEndOfChain
        {
            if seen.contains(sector)
            {
                fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
            }

            if .directory.count == limit
            {
                fail Errors.UnsupportedFormatError{texts().cfb_Limit}
            }

            discard try .sectorOffset(sector)
            seen.add(sector)
            .directory.add(sector)
            sector = try .successor(sector)
        }

        if .directory.isEmpty() or (.version == 4 and directoryCount != .directory.count)
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
        }
    }

    mtd const entryOffset(id: u32)->u64 fail
    {
        let perSector = .sectorSize / CfbEntrySize
        let slot      = cast(u64, id) / perSector
        if slot >= .directory.count
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        let offset = try .sectorOffset(.directory[slot])
        return offset + (cast(u64, id) % perSector) * CfbEntrySize
    }

    mtd const entryName(offset: u64)->String fail
    {
        let size = cast(u64, .image.u16At(offset + 64))
        if size < 4 or size > 64 or size % 2 or .image.u16At(offset + size - 2)
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        var units: [31] u16
        let count = size / 2 - 1
        for index in count
        {
            units[index] = .image.u16At(offset + index * 2)
        }

        var result: #returntype
        var index = 0_u64
        while index < count
        {
            let {c, eat} = Utf16.decodeRune(units[index until count])
            if not c or (units[index] >= Utf16.Surr1 and units[index] < Utf16.Surr3 and eat == 1)
            {
                fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
            }

            // Reserved control prefixes distinguish property streams. Keep their identity
            // visible without putting control characters into the report or its clipboard.
            if c < 0x20 or
               (c >= 0x7F and c <= 0x9F) or
               (c >= 0x202A and c <= 0x202E) or
               (c >= 0x2066 and c <= 0x2069)
            {
                let hex = hexText(cast(u64, c), 4)
                result += Format.toString("\\u%", hex.toString()[2 to])
            }
            else
            {
                result.append(c)
            }

            index += eat
        }

        return result
    }

    // Follows the regular sector chain that starts at `first`. A chain longer than the file is a cycle.
    mtd const chain(first: u32)->Array!{u32} fail
    {
        var result: #returntype
        var sector = first
        while sector != CfbEndOfChain
        {
            if result.count >= .physicalSectors
            {
                fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
            }

            discard try .sectorOffset(sector)
            result.add(sector)
            sector = try .successor(sector)
        }

        return result
    }

    // Loads the mini allocation table and the sector chain of the mini stream, once.
    mtd prepareMini() fail
        where ends .miniFat
        where ends .rootChain
    {
        if .miniReady
        {
            return
        }

        .miniReady = true
        let count = cast(u64, .image.u32At(64))
        if count > .physicalSectors
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
        }

        var sector = .image.u32At(60)
        var steps  = 0_u64
        while sector != CfbEndOfChain and steps < count
        {
            let offset = try .sectorOffset(sector)
            for index in .sectorSize / 4
            {
                .miniFat.add(.image.u32At(offset + index * 4))
            }

            sector = try .successor(sector)
            steps  += 1
        }

        let root = try .entryOffset(0)
        .rootChain = try .chain(.image.u32At(root + 116))
    }

    // Returns the declared length of the stream whose directory entry is `id`.
    mtd streamSize(id: u32)->u64 fail
    {
        let entry = try .entryOffset(id)
        if .image.u8At(entry + 66) != 2
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        return .version == 3 ? cast(u64, .image.u32At(entry + 120)) : .image.u64At(entry + 120)
    }

    // Reads a whole regular or mini stream. A stream longer than `limit` is an overflow, so that an
    // inspection never holds more than the amount it asked for.
    mtd readStream(id: u32, limit: u64)->Array!{u8} fail
        where ends .miniFat
        where ends .rootChain
    {
        if try .streamSize(id) > limit
        {
            fail Errors.OverflowError{}
        }

        return try .readStreamHead(id, limit)
    }

    // Reads at most the first `limit` bytes of a regular or mini stream.
    mtd readStreamHead(id: u32, limit: u64)->Array!{u8} fail
        where ends .miniFat
        where ends .rootChain
    {
        let length = try .streamSize(id)
        let size   = Math.min(length, limit)

        var result: #returntype
        if not size
        {
            return result
        }

        let entry  = try .entryOffset(id)
        var sector = .image.u32At(entry + 116)
        var steps  = 0_u64
        result.reserve(size)
        if length < CfbMiniCutoff
        {
            try .prepareMini()
            while result.count < size
            {
                if sector >= .miniFat.count or steps > .miniFat.count
                {
                    fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
                }

                let position = cast(u64, sector) * CfbMiniSectorSize
                let slot     = position / .sectorSize
                if slot >= .rootChain.count
                {
                    fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
                }

                let offset = (try .sectorOffset(.rootChain[slot])) + position % .sectorSize
                let take   = Math.min(CfbMiniSectorSize, size - result.count)
                if not .image.has(offset, take)
                {
                    fail Errors.UnsupportedFormatError{texts().cfb_OutsidePrefix}
                }

                result.add(.image.bytes[offset until offset + take])
                sector = .miniFat[sector]
                steps  += 1
            }

            return result
        }

        while result.count < size
        {
            if steps > .physicalSectors
            {
                fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
            }

            let offset = try .sectorOffset(sector)
            let take   = Math.min(.sectorSize, size - result.count)
            result.add(.image.bytes[offset until offset + take])
            sector = try .successor(sector)
            steps  += 1
        }

        return result
    }

    // Collects the entries under a storage in the order of their sibling tree.
    mtd collect(id: u32, depth: u64, result: *Array!{u32}, seen: *HashSet!{u32}) fail
        where ends result
        where ends seen.table
    {
        if id == CfbNoStream
        {
            return
        }

        if depth == CfbTreeDepthLimit or seen.count == CfbDirectoryLimit
        {
            fail Errors.UnsupportedFormatError{texts().cfb_Limit}
        }

        if seen.contains(id)
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        seen.add(id)
        let offset = try .entryOffset(id)
        try .collect(.image.u32At(offset + 68), depth + 1, result, seen)
        result.add(id)
        try .collect(.image.u32At(offset + 72), depth + 1, result, seen)
    }

    // Lists the entries directly under the storage `id`.
    mtd children(id: u32)->Array!{u32} fail
    {
        var result: #returntype
        var seen:   HashSet!{u32}
        seen.add(id)
        let offset = try .entryOffset(id)
        try .collect(.image.u32At(offset + 76), 0, ref result, ref seen)
        return result
    }

    // Sibling links form a tree within each storage. A directory ID can occur only once
    // across all storages, independently of the ordering or balance of their sibling trees.
    mtd visit(report: *Report, id: u32, depth: u64, msiNames: bool) fail
        where ends report.rows
        where ends .visited
    {
        if id == CfbNoStream
        {
            return
        }

        if .visited.contains(id)
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        if depth == CfbTreeDepthLimit or .visited.count == ListLimit + 1
        {
            fail Errors.UnsupportedFormatError{texts().cfb_Limit}
        }

        let offset = try .entryOffset(id)
        let kind   = .image.u8At(offset + 66)
        let child  = .image.u32At(offset + 76)
        if (kind != 1 and kind != 2) or (kind == 2 and child != CfbNoStream)
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        .visited.add(id)
        try .visit(report, .image.u32At(offset + 68), depth + 1, msiNames)
        let name = try .entryName(offset)
        if kind == 1
        {
            report.beginGroup(name, "", texts().cfb_Storage, offset: offset, length: CfbEntrySize)
            try .visit(report, child, depth + 1, false)
            report.endGroup()
        }
        else
        {
            .reportStream(report, offset, name, msiNames)
        }

        try .visit(report, .image.u32At(offset + 72), depth + 1, msiNames)
    }

    mtd const reportStream(report: *Report, offset: u64, name: string, msiNames: bool)
        where ends report.rows
    {
        let size    = .version == 3 ? cast(u64, .image.u32At(offset + 120)) : .image.u64At(offset + 120)
        let storage = size and size < CfbMiniCutoff ? texts().cfb_MiniStream : texts().cfb_Stream
        if msiNames
        {
            let decoded = msiDirectoryAlias(name)
            if not decoded.name.isEmpty() and decoded.name != name
            {
                let detail = decoded.table ? Format.toString("% · %", texts().cfb_MsiTable, storage) : String.from(storage)
                report.numField(offset, CfbEntrySize, decoded.name, size, detail)
                report.rows[report.rows.count - 1].storedName = name
                return
            }
        }

        report.numField(offset, CfbEntrySize, name, size, storage)
    }

    mtd catalog()->Report fail
        where ends .visited
    {
        let root = try .entryOffset(0)
        if .image.u8At(root + 66) != 5 or
           .image.u32At(root + 68) != CfbNoStream or
           .image.u32At(root + 72) != CfbNoStream
        {
            fail Errors.InvalidFormatError{texts().cfb_InvalidDirectory}
        }

        let name = try .entryName(root)
        var report: #returntype
        report.beginGroup(texts().cfb_Directory, open: true)
        report.beginGroup(name, "", texts().cfb_Storage, offset: root, length: CfbEntrySize, open: true)
        .visited.add(0)
        let msi = .image.guidTextAt(root + 80) == CfbMsiClass
        try .visit(ref report, .image.u32At(root + 76), 0, msi)
        report.endGroup()
        report.endGroup()
        report.rows[0].value = Format.toString("%", .visited.count - 1)
        return report
    }
}

// Opens the directory of a compound file for a reader that needs its streams and no report.
func openCompoundFile(image: *BinaryImage)->CfbDirectory fail
{
    image.bigEndian = false
    let sectorShift = image.u16At(30)
    let version     = image.u16At(26)
    if not isCompoundFile(image) or
       not image.has(0, CfbHeaderSize) or
       image.u32At(56) != CfbMiniCutoff or
       not ((version == 3 and sectorShift == 9) or (version == 4 and sectorShift == 12))
    {
        fail Errors.UnsupportedFormatError{texts().cfb_UnsupportedHeader}
    }

    let sectorSize = 1_u64 << sectorShift
    if image.fileSize < sectorSize
    {
        fail Errors.InvalidFormatError{texts().cfb_InvalidAllocation}
    }

    var result: #returntype = {image, sectorSize, physicalSectors: image.fileSize / sectorSize - 1, version}
    try result.load(image.u32At(44), image.u32At(40), image.u32At(48))
    return #move result
}

// The directory is a catalog of authored sizes and record locations; it does not open streams.
func reportCompoundFile(image: *BinaryImage, report: *Report)
    where ends report.attachments
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    let strings = texts()
    image.bigEndian   = false
    report.formatName = strings.sig_Ole
    report.summary    = strings.sig_Ole
    report.beginGroup(strings.cfb_Header, offset: 0, length: Math.min(CfbHeaderSize, image.bytes.count), open: true)
    report.field(0, CfbMagic.count, strings.fld_Signature, "D0 CF 11 E0 A1 B1 1A E1")
    if not image.has(0, CfbHeaderSize)
    {
        image.truncated = true
        report.note(strings.cfb_ShortHeader)
        report.endGroup()
        return
    }

    let version     = image.u16At(26)
    let sectorShift = image.u16At(30)
    let fatCount    = image.u32At(44)
    let first       = image.u32At(48)
    let cutoff      = image.u32At(56)
    report.numField(26, 2, strings.cfb_Version, version)
    report.numField(44, 4, strings.cfb_FatCount, fatCount)
    report.numField(48, 4, strings.cfb_FirstDirectory, first)
    report.numField(56, 4, strings.cfb_MiniCutoff, cutoff)
    if image.u16At(28) != 0xFFFE or
       image.u16At(32) != 6 or
       cutoff != CfbMiniCutoff or
       not ((version == 3 and sectorShift == 9) or (version == 4 and sectorShift == 12))
    {
        report.note(strings.cfb_UnsupportedHeader)
        report.endGroup()
        return
    }

    let sectorSize = 1_u64 << sectorShift
    report.numField(30, 2, strings.cfb_SectorSize, sectorSize)
    report.endGroup()
    if image.fileSize < sectorSize or image.fileSize % sectorSize
    {
        report.note(strings.cfb_InvalidAllocation)
        return
    }

    var directory = CfbDirectory{image, sectorSize, physicalSectors: image.fileSize / sectorSize - 1, version}
    catch directory.load(fatCount, image.u32At(40), first) as err
    {
        report.note(Viewer.FailureDiagnostic.fromError(err).detail)
        return
    }

    discard reportOutlookMessage(ref directory, report)
    let catalog = catch directory.catalog() as err
    {
        report.note(Viewer.FailureDiagnostic.fromError(err).detail)
        return
    }

    report.rows.insertAt(report.rows.count, catalog.rows.toSlice())
}
