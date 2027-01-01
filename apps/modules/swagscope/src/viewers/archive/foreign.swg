#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

private const ForeignHeaderLimit = 64_u64 * 1024 * 1024
private const IsoBlock           = 2048_u64
private const IsoDepthLimit      = 64_u32
private const UnsupportedMethod  = 0xFF_u16

private const RarSplit    = 2_u16
private const RarSolid    = 4_u16
private const RarRedirect = 8_u16

// The compression label of a member of a 7z, RAR, CAB or ISO archive.
func foreignCompression(member: *const ZipEntry, compact: bool)->String
{
    let strings = appStrings()
    switch member.container
    {
    case .SevenZip:
        switch member.method
        {
        case 0:  return String.from(compact ? texts().ui_StoredShort : strings.explore_Stored)
        case 1:  return String.from("LZMA")
        case 2:  return String.from("LZMA2")
        case 3:  return String.from(strings.explore_Deflated)
        case 4:  return String.from("BZIP2")
        case 5:  return String.from("BCJ")
        case 6:  return String.from("BCJ PPC")
        case 7:  return String.from("BCJ ARM")
        case 8:  return String.from("BCJ ARMT")
        case 9:  return String.from("BCJ SPARC")
        case 10: return String.from("BCJ ARM64")
        case 11: return String.from("Delta")
        default: return String.from("7z")
        }

    case .Rar:
        if member.method == 0
        {
            return String.from(compact ? texts().ui_StoredShort : strings.explore_Stored)
        }

        return String.from("RAR")

    case .Cab:
        switch member.method
        {
        case 0:  return String.from(compact ? texts().ui_StoredShort : strings.explore_Stored)
        case 1:  return String.from("MSZIP")
        case 2:  return String.from("Quantum")
        default: return String.from("LZX")
        }

    default:
        return String.from(compact ? texts().ui_StoredShort : strings.explore_Stored)
    }
}

// Sequential reader over a 7z header.
private struct SzReader
{
    data: [..] const u8
    at:   u64
}

private impl SzReader
{
    mtd byte()->u8 fail
    {
        if .at >= .data.count
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        let value = .data[.at]
        .at += 1
        return value
    }

    mtd bytes(count: u64)->[..] const u8 fail
    {
        if count > .data.count - .at
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        let view = .data[.at until .at + count]
        .at += count
        return view
    }

    // 7z numbers: the leading ones of the first byte give the count of extra bytes.
    mtd number()->u64 fail
    {
        let first = try .byte()
        var mask  = 0x80_u8
        var value = 0_u64
        for index in 8
        {
            if (first & mask) == 0
            {
                let high = cast(u64, first & (mask - 1))
                return value + (high << (8 * index))
            }

            value |= cast(u64, try .byte()) << (8 * index)
            mask  >>= 1
        }

        return value
    }

    mtd u32le()->u32 fail
    {
        let view = try .bytes(4)
        return Math.make32(view[3], view[2], view[1], view[0])
    }

    mtd u64le()->u64 fail
    {
        let view = try .bytes(8)
        return Math.make64(Math.make32(view[7], view[6], view[5], view[4]), Math.make32(view[3], view[2], view[1], view[0]))
    }

    // A bit vector, most significant bit first; `defined` bytes follow when the all-defined byte is zero.
    mtd bits(count: u64, allowAll: bool)->Array!{bool} fail
    {
        var result: #returntype
        result.resize(count)
        if allowAll and try .byte() != 0
        {
            for index in count
            {
                result[index] = true
            }

            return result
        }

        var current = 0_u8
        var mask    = 0_u8
        for index in count
        {
            if mask == 0
            {
                current = try .byte()
                mask    = 0x80
            }

            result[index] = (current & mask) != 0
            mask >>= 1
        }

        return result
    }
}

private struct SzCoder
{
    method: u16
    props:  Array!{u8}
}

private struct SzFolder
{
    method:      u16
    coders:      Array!{SzCoder}
    order:       Array!{u64}
    sizes:       Array!{u64}
    unpackSize:  u64
    crcDefined:  bool
    crc:         u32
    firstPack:   u64
    packCount:   u64
    streamCount: u64
}

private struct SzFile
{
    name:       String
    hasStream:  bool
    isDir:      bool
    size:       u64
    crc:        u32
    crcDefined: bool
    modified:   Time.DateTime
    attributes: u32
    attrKnown:  bool
    folder:     u64
    offset:     u64
}

private struct SzArchive
{
    packPos:   u64
    packSizes: Array!{u64}
    folders:   Array!{SzFolder}
    files:     Array!{SzFile}
}

// One coder id as the method number kept in an entry, or `UnsupportedMethod`.
private func szMethod(id: [..] const u8)->u16
{
    if id.count == 1
    {
        switch id[0]
        {
        case 0x00: return 0
        case 0x21: return 2
        case 0x03: return 11
        case 0x04: return 5
        case 0x05: return 6
        case 0x07: return 7
        case 0x08: return 8
        case 0x09: return 9
        case 0x0A: return 10
        default:   return UnsupportedMethod
        }
    }

    if id.count == 3 and id[0] == 3 and id[1] == 1 and id[2] == 1
    {
        return 1
    }

    if id.count == 3 and id[0] == 4 and id[1] == 1 and id[2] == 8
    {
        return 3
    }

    if id.count == 3 and id[0] == 4 and id[1] == 2 and id[2] == 2
    {
        return 4
    }

    // The older four-byte branch filter ids.
    if id.count == 4 and id[0] == 3 and id[1] == 3
    {
        switch (cast(u32, id[2]) << 8) | cast(u32, id[3])
        {
        case 0x0103: return 5
        case 0x0205: return 6
        case 0x0501: return 7
        case 0x0701: return 8
        case 0x0805: return 9
        default:     return UnsupportedMethod
        }
    }

    return UnsupportedMethod
}

private func fileTime(value: u64)->Time.DateTime
{
    var result: #returntype
    if value < 116444736000000000
    {
        return result
    }

    var seconds = (value - 116444736000000000) / 10_000_000
    let days    = seconds / 86400
    seconds %= 86400

    // Civil date from a day count (proleptic Gregorian calendar).
    let z     = cast(s64, days) + 719468
    let era   = z / 146097
    let doe   = z - era * 146097
    let yoe   = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    let doy   = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp    = (5 * doy + 2) / 153
    let day   = doy - (153 * mp + 2) / 5 + 1
    let month = mp < 10 ? mp + 3 : mp - 9
    let year  = yoe + era * 400 + (month <= 2 ? 1 : 0)
    result.year   = cast(u16, year)
    result.month  = cast(u16, month)
    result.day    = cast(u16, day)
    result.hour   = cast(u16, seconds / 3600)
    result.minute = cast(u16, (seconds / 60) % 60)
    result.second = cast(u16, seconds % 60)
    return result
}

impl Zip
{
    private func matches(bytes: [..] const u8, at: u64, text: string)->bool
    {
        if at > bytes.count or text.count > bytes.count - at
        {
            return false
        }

        for value, index in text
        {
            if bytes[at + index] != value
            {
                return false
            }
        }

        return true
    }

    private func readRange(file: *File.MappedFile, offset, length: u64)->Array!{u8} fail
    {
        var result: #returntype
        let size = try file.size()
        if offset > size or length > size - offset
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        let view = try file.map(offset, length)
        result.add(view.bytes())
        return result
    }

    private func foreignEntry(path: String, container: MemberContainer, version: File.Version)->ZipEntry
    {
        var entry: ZipEntry
        entry.path          = path
        entry.container     = container
        entry.sourceVersion = version
        return entry
    }

    private func finishForeign(result: *Zip, version: File.Version)
    {
        for entry in result.entries where not entry.isDirectory
        {
            result.uncompressedSize += entry.uncompressedSize
            result.compressedSize   += entry.compressedSize
        }

        result.sourceVersion = version
        result.entries.sort(func(a, b) => Text.compareNames(a.path.toSlice(), b.path.toSlice(), {natural: false}))
    }

    // Recognises the signature of a foreign archive; an empty listing means "not one of these".
    func loadForeign(_: string, file: *File.MappedFile, fileSize: u64, version: File.Version)->Zip fail
    {
        var result: #returntype
        let head  = try file.map(0, 8)
        let bytes = head.bytes()
        if bytes.count < 8
        {
            return result
        }

        if bytes[0] == 0x37 and
           bytes[1] == 0x7A and
           bytes[2] == 0xBC and
           bytes[3] == 0xAF and
           bytes[4] == 0x27 and
           bytes[5] == 0x1C
        {
            return try loadSevenZip(file, fileSize, version)
        }

        if matches(bytes, 0, "Rar!") and bytes[4] == 0x1A and bytes[5] == 0x07
        {
            return try loadRar(file, fileSize, version, bytes[6] == 1)
        }

        if matches(bytes, 0, "MSCF")
        {
            return try loadCab(file, fileSize, version)
        }

        if matches(bytes, 0, "07070")
        {
            return try loadCpio(file, fileSize, version)
        }

        if fileSize >= 17 * IsoBlock
        {
            let marker = try file.map(16 * IsoBlock, 8)
            if matches(marker.bytes(), 1, "CD001")
            {
                return try loadIso(file, fileSize, version)
            }
        }

        return result
    }

    // Reads one stored or decoded member of a foreign archive after checking the source revision.
    func loadForeignMember(archiveFileName: string, entry: *const ZipEntry, sourceRange: maybe *MemberRange, expected: File.Version)->Array!{u8} fail
    {
        if entry.uncompressedSize > Zip.previewLimit()
        {
            fail Errors.UnsupportedFormatError{entry.container == MemberContainer.Rar ? texts().err_RarTooLarge : texts().err_EntryTooLarge}
        }

        if entry.container == MemberContainer.Rar
        {
            if entry.flags & Compress.Zip.FlagEncrypted
            {
                fail Errors.UnsupportedFormatError{texts().err_RarEncrypted}
            }

            if entry.flags & RarSplit
            {
                fail Errors.UnsupportedFormatError{texts().err_ForeignMultiPart}
            }

            if entry.flags & RarSolid
            {
                fail Errors.UnsupportedFormatError{texts().err_RarSolid}
            }
        }

        if entry.method == UnsupportedMethod
        {
            fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
        }

        var file    = try File.MappedFile.open(archiveFileName)
        let version = catch file.version() orelse {}
        try checkArchiveVersion(entry.sourceVersion, version)
        if expected.sameFile(expected)
        {
            try checkArchiveVersion(expected, version)
        }

        var result: #returntype
        switch entry.container
        {
        case .SevenZip:
            result = #move try readSevenZipMember(ref file, entry, sourceRange)

        case .Cab:
            result = #move try readCabMember(ref file, entry)

        case .Rar:
            result = #move try readRarMember(ref file, entry, sourceRange)

        default:
            result = #move try readRange(ref file, entry.dataOffset, entry.uncompressedSize)
            if sourceRange
            {
                deref sourceRange = {offset: entry.dataOffset, length: entry.uncompressedSize, known: true}
            }
        }

        try checkArchiveVersion(entry.sourceVersion, catch file.version() orelse {})
        return result
    }

    // ------------------------------------------------------------------ cpio

    private func cpioNumber(bytes: [..] const u8, at, count, base: u64)->u64 fail
    {
        if at > bytes.count or count > bytes.count - at
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        var value = 0_u64
        for index in count
        {
            let digit  = bytes[at + index]
            var number = 0_u64
            if digit >= '0' and digit <= '9'
            {
                number = cast(u64, digit - '0')
            }
            else if digit >= 'a' and digit <= 'f'
            {
                number = cast(u64, digit - 'a') + 10
            }
            else if digit >= 'A' and digit <= 'F'
            {
                number = cast(u64, digit - 'A') + 10
            }
            else
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            if number >= base
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            value = value * base + number
        }

        return value
    }

    // New ASCII ("newc" and "crc") and portable ASCII ("odc") cpio archives.
    private func loadCpio(file: *File.MappedFile, fileSize: u64, version: File.Version)->Zip fail
    {
        var result: #returntype
        var at = 0_u64
        while at + 76 <= fileSize
        {
            try checkArchiveCancellation()
            let head  = try readRange(file, at, Math.min(fileSize - at, 110_u64))
            let bytes = head.toSlice()
            var newc  = false
            var mode, size, mtime, nameSize, headerSize: u64
            if matches(bytes, 0, "070701") or matches(bytes, 0, "070702")
            {
                newc       = true
                mode       = try cpioNumber(bytes, 14, 8, 16)
                mtime      = try cpioNumber(bytes, 46, 8, 16)
                size       = try cpioNumber(bytes, 54, 8, 16)
                nameSize   = try cpioNumber(bytes, 94, 8, 16)
                headerSize = 110
            }
            else if matches(bytes, 0, "070707")
            {
                mode       = try cpioNumber(bytes, 18, 6, 8)
                mtime      = try cpioNumber(bytes, 48, 11, 8)
                nameSize   = try cpioNumber(bytes, 59, 6, 8)
                size       = try cpioNumber(bytes, 65, 11, 8)
                headerSize = 76
            }
            else
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            if nameSize == 0 or nameSize > 4096 or at + headerSize + nameSize > fileSize
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            let nameBytes = try readRange(file, at + headerSize, nameSize)
            var dataAt    = at + headerSize + nameSize
            if newc
            {
                dataAt = (dataAt + 3) & ~3_u64
            }

            let name = Compress.Zip.decodeText(nameBytes.toSlice()[until nameSize - 1], true)
            if name.toString() == "TRAILER!!!"
            {
                break
            }

            if size > fileSize or dataAt > fileSize - size
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            var entry = foreignEntry(cleanPath(name.toString()), MemberContainer.Cpio, version)
            let kind  = mode & 0xF000
            entry.unixMode      = cast(u16, mode & 0xFFFF)
            entry.unixModeKnown = true
            entry.isDirectory   = kind == 0x4000
            entry.modified      = fileTime(mtime * 10_000_000 + 116444736000000000)
            if kind == 0xA000
            {
                let target = try readRange(file, dataAt, Math.min(size, 4096_u64))
                entry.linkKind      = .Symbolic
                entry.tarLinkTarget = Compress.Zip.decodeText(target.toSlice(), true)
            }
            else if not entry.isDirectory
            {
                entry.dataOffset       = dataAt
                entry.uncompressedSize = size
                entry.compressedSize   = size
            }

            if not entry.path.isEmpty() and entry.path.toString() != "."
            {
                result.entries.add(#move entry)
            }

            if result.entries.count > EntryLimit
            {
                fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
            }

            at = dataAt + size
            if newc
            {
                at = (at + 3) & ~3_u64
            }
        }

        finishForeign(ref result, version)
        return result
    }

    // ------------------------------------------------------------------ ISO 9660

    private func loadIso(file: *File.MappedFile, fileSize: u64, version: File.Version)->Zip fail
    {
        var result: #returntype
        var rootExtent = 0_u64
        var rootSize   = 0_u64
        var block      = IsoBlock
        var joliet     = false
        var found      = false
        var sector     = 16_u64
        while sector < 64 and (sector + 1) * IsoBlock <= fileSize
        {
            let view = try file.map(sector * IsoBlock, IsoBlock)
            let data = view.bytes()
            if not matches(data, 1, "CD001") or data[0] == 255
            {
                break
            }

            let primary = data[0] == 1 and not found
            let escape  = data[0] == 2 and
                          data[88] == 0x25 and
                          data[89] == 0x2F and
                          (data[90] == 0x40 or data[90] == 0x43 or data[90] == 0x45)
            if primary or escape
            {
                rootExtent = cast(u64, try readU32(data, 158))
                rootSize   = cast(u64, try readU32(data, 166))
                let blockSize = cast(u64, try readU16(data, 128))
                block  = blockSize >= 512 ? blockSize : IsoBlock
                found  = true
                joliet = escape
            }

            sector += 1
        }

        if not found
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        struct Pending
        {
            path:   String
            extent: u64
            size:   u64
            depth:  u32
        }

        var pending: Array!{Pending}
        pending.add({extent: rootExtent, size: rootSize})
        while pending.count
        {
            try checkArchiveCancellation()
            let current = pending[pending.count - 1]
            pending.removeBack()
            if current.size > ForeignHeaderLimit or
               current.extent > fileSize / block or
               current.size > fileSize - current.extent * block
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            let view = try file.map(current.extent * block, current.size)
            let data = view.bytes()
            var at   = 0_u64
            while at < data.count
            {
                let length = cast(u64, data[at])
                if length == 0
                {
                    at = (at / block + 1) * block
                    continue
                }

                if length < 34 or length > data.count - at
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let nameLength = cast(u64, data[at + 32])
                if 33 + nameLength > length
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let raw = data[at + 33 until at + 33 + nameLength]
                if nameLength == 1 and raw[0] < 2
                {
                    at += length
                    continue
                }

                var name      = joliet ? Text.decode(raw, .Utf16Be) : Compress.Zip.decodeText(raw, false)
                var mode      = 0_u32
                var linkParts = String.from("")
                var hasLink   = false
                if not joliet
                {
                    // System use entries (Rock Ridge): NM alternate name, PX mode, SL symbolic link.
                    var susp     = at + 33 + nameLength + (nameLength % 2 == 0 ? 1_u64 : 0_u64)
                    var longName = String.from("")
                    var hasName  = false
                    while susp + 4 <= at + length
                    {
                        let size = cast(u64, data[susp + 2])
                        if size < 4 or susp + size > at + length
                        {
                            break
                        }

                        let body = data[susp + 4 until susp + size]
                        if data[susp] == 'N' and
                           data[susp + 1] == 'M' and
                           body.count >= 1 and
                           (body[0] & 6) == 0
                        {
                            longName += Compress.Zip.decodeText(body[1 until], true).toString()
                            hasName  = true
                        }
                        else if data[susp] == 'P' and data[susp + 1] == 'X' and body.count >= 4
                        {
                            mode = Math.make32(body[3], body[2], body[1], body[0])
                        }
                        else if data[susp] == 'S' and data[susp + 1] == 'L' and body.count >= 1
                        {
                            hasLink = true
                            var part = 1_u64
                            while part + 2 <= body.count
                            {
                                let flags = body[part]
                                let count = cast(u64, body[part + 1])
                                if part + 2 + count > body.count
                                {
                                    break
                                }

                                if linkParts.count and linkParts.toString()[linkParts.count - 1] != '/'
                                {
                                    linkParts += '/'_u8
                                }

                                if (flags & 2) != 0
                                {
                                    linkParts += "."
                                }
                                else if (flags & 4) != 0
                                {
                                    linkParts += ".."
                                }
                                else if (flags & 8) != 0
                                {
                                    linkParts += "/"
                                }
                                else
                                {
                                    linkParts += Compress.Zip.decodeText(body[part + 2 until part + 2 + count], true).toString()
                                }

                                part += 2 + count
                            }
                        }

                        susp += size
                    }

                    if hasName
                    {
                        name = longName
                    }
                }

                var cut = name.count
                for value, index in name.toString()
                {
                    if value == ';'
                    {
                        cut = index
                        break
                    }
                }

                var shown = String.from(name.toString()[0 until cut])
                if shown.count > 1 and shown.toString()[shown.count - 1] == '.'
                {
                    shown = String.from(shown.toString()[0 until shown.count - 1])
                }

                var path = current.path
                if not path.isEmpty()
                {
                    path += '/'_u8
                }

                path += shown.toString()
                var entry  = foreignEntry(cleanPath(path.toString()), MemberContainer.Iso, version)
                let extent = cast(u64, try readU32(data, at + 2))
                let size   = cast(u64, try readU32(data, at + 10))
                entry.isDirectory = (data[at + 25] & 2) != 0
                if mode
                {
                    entry.unixMode      = cast(u16, mode & 0xFFFF)
                    entry.unixModeKnown = true
                }

                if hasLink
                {
                    entry.linkKind      = .Symbolic
                    entry.tarLinkTarget = linkParts
                }

                entry.modified = {year: 1900 + cast(u16, data[at + 18]), month: data[at + 19], day: data[at + 20], hour: data[at + 21], minute: data[at + 22], second: data[at + 23]}
                if entry.isDirectory
                {
                    if current.depth + 1 > IsoDepthLimit
                    {
                        fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
                    }

                    pending.add({path: entry.path, extent: extent, size: size, depth: current.depth + 1})
                }
                else
                {
                    entry.dataOffset       = extent * block
                    entry.uncompressedSize = size
                    entry.compressedSize   = size
                    if size > fileSize or entry.dataOffset > fileSize - size
                    {
                        fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                    }
                }

                result.entries.add(#move entry)
                if result.entries.count > EntryLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
                }

                at += length
            }
        }

        finishForeign(ref result, version)
        return result
    }

    // ------------------------------------------------------------------ CAB

    private func loadCab(file: *File.MappedFile, fileSize: u64, version: File.Version)->Zip fail
    {
        var result: #returntype
        let head        = try readRange(file, 0, Math.min(fileSize, 64_u64))
        let data        = head.toSlice()
        let filesAt     = cast(u64, try readU32(data, 16))
        let folderCount = cast(u64, try readU16(data, 26))
        let fileCount   = cast(u64, try readU16(data, 28))
        let flags       = try readU16(data, 30)
        if flags & 3
        {
            fail Errors.UnsupportedFormatError{texts().err_ForeignMultiPart}
        }

        var reserved      = 0_u64
        var folderReserve = 0_u64
        var at            = 36_u64
        if flags & 4
        {
            reserved      = cast(u64, try readU16(data, 36))
            folderReserve = cast(u64, data[38])
            at            = 40 + reserved
        }

        let foldersAt = at
        let table     = try readRange(file, foldersAt, Math.min(fileSize - Math.min(fileSize, foldersAt), folderCount * (8 + folderReserve)))
        if table.count < folderCount * (8 + folderReserve)
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        let rest   = try readRange(file, filesAt, Math.min(fileSize - Math.min(fileSize, filesAt), ForeignHeaderLimit))
        var cursor = 0_u64
        for index in fileCount
        {
            if index > EntryLimit
            {
                fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
            }

            let size   = cast(u64, try readU32(rest.toSlice(), cursor))
            let offset = cast(u64, try readU32(rest.toSlice(), cursor + 4))
            let folder = cast(u64, try readU16(rest.toSlice(), cursor + 8))
            let date   = try readU16(rest.toSlice(), cursor + 10)
            let time   = try readU16(rest.toSlice(), cursor + 12)
            let attrs  = try readU16(rest.toSlice(), cursor + 14)
            var end    = cursor + 16
            while end < rest.count and rest[end] != 0
            {
                end += 1
            }

            if end >= rest.count
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            var entry = foreignEntry(cleanPath(Compress.Zip.decodeText(rest.toSlice()[cursor + 16 until end], (attrs & 0x80) != 0).toString()), MemberContainer.Cab, version)
            entry.uncompressedSize = size
            entry.dataOffset       = offset
            entry.localOffset      = folder
            entry.modified         = Compress.Zip.dosDateTime(time, date)
            if folder >= folderCount
            {
                entry.method = UnsupportedMethod
            }
            else
            {
                entry.method = try readU16(table.toSlice(), folder * (8 + folderReserve) + 6) & 0xF
                if entry.method > 3
                {
                    entry.method = UnsupportedMethod
                }
            }

            result.entries.add(#move entry)
            cursor = end + 1
        }

        finishForeign(ref result, version)
        return result
    }

    private func readCabMember(file: *File.MappedFile, entry: *const ZipEntry)->Array!{u8} fail
    {
        if entry.method == 2 or entry.method > 3
        {
            fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
        }

        let size          = try file.size()
        let head          = try readRange(file, 0, Math.min(size, 64_u64))
        let data          = head.toSlice()
        let flags         = try readU16(data, 30)
        var folderReserve = 0_u64
        var dataReserve   = 0_u64
        var at            = 36_u64
        if flags & 4
        {
            at = 40 + cast(u64, try readU16(data, 36))
            folderReserve = cast(u64, data[38])
            dataReserve   = cast(u64, data[39])
        }

        let record = try readRange(file, at + entry.localOffset * (8 + folderReserve), 8)
        var cursor = cast(u64, try readU32(record.toSlice(), 0))
        let blocks = cast(u64, try readU16(record.toSlice(), 4))
        var lzx: Compress.Lzx.Decoder
        if entry.method == 3
        {
            try lzx.reset(cast(u32, (try readU16(record.toSlice(), 6)) >> 8) & 0x1F)
        }

        let wanted = entry.dataOffset + entry.uncompressedSize
        var folder: Array!{u8}
        for _ in blocks
        {
            try checkArchiveCancellation()
            if folder.count >= wanted
            {
                break
            }

            let header = try readRange(file, cursor, 8)
            let packed = cast(u64, try readU16(header.toSlice(), 4))
            let plain  = cast(u64, try readU16(header.toSlice(), 6))
            let body   = try readRange(file, cursor + 8 + dataReserve, packed)
            cursor += 8 + dataReserve + packed
            if entry.method == 0
            {
                folder.add(body.toSlice())
            }
            else if entry.method == 3
            {
                try lzx.decodeFrame(ref folder, body.toSlice(), plain)
            }
            else
            {
                if packed < 2 or body[0] != 0x43 or body[1] != 0x4B
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let before = folder.count
                var inflater: Compress.Inflate
                try inflater.decompressWithHistory(ref folder, body.toSlice()[2 until], Math.min(before, 32768_u64), maxOutputSize: plain)
                if folder.count - before != plain
                {
                    fail Errors.InvalidFormatError{texts().err_SizeMismatch}
                }
            }

            if folder.count > Zip.previewLimit()
            {
                fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
            }
        }

        if folder.count < wanted
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        var result: #returntype
        result.add(folder.toSlice()[entry.dataOffset until wanted])
        return result
    }

    // ------------------------------------------------------------------ RAR

    private func readRarMember(file: *File.MappedFile, entry: *const ZipEntry, sourceRange: maybe *MemberRange)->Array!{u8} fail
    {
        if entry.compressedSize > Zip.previewLimit()
        {
            fail Errors.UnsupportedFormatError{texts().err_RarTooLarge}
        }

        if entry.method == 0 and entry.compressedSize != entry.uncompressedSize
        {
            fail Errors.InvalidFormatError{texts().err_RarData}
        }

        try checkArchiveCancellation()
        let packed = try readRange(file, entry.dataOffset, entry.compressedSize)
        var result: #returntype
        if entry.method == 0
        {
            result = #move packed
        }
        else
        {
            result = #move try decodeRar5(packed.toSlice(), entry.uncompressedSize, entry.rarWindowBits)
        }

        if Hash.Crc32.compute(result.toSlice()) != entry.crc32
        {
            fail Errors.InvalidFormatError{texts().err_ForeignChecksum}
        }

        if sourceRange
        {
            deref sourceRange = {offset: entry.dataOffset, length: entry.compressedSize, known: true}
        }

        return result
    }

    private func rarNumber(data: [..] const u8, at: *u64)->u64 fail
    {
        var value = 0_u64
        for index in 10
        {
            if deref at >= data.count
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            let byte = data[deref at]
            if index == 9 and byte > 1
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            deref at += 1
            value    |= cast(u64, byte & 0x7F) << (7 * index)
            if (byte & 0x80) == 0
            {
                return value
            }
        }

        fail Errors.InvalidFormatError{texts().err_ForeignHeader}
    }

    private func rar5ExtraFlags(data: [..] const u8)->u16 fail
    {
        var cursor: u64
        var flags:  u16
        while cursor < data.count
        {
            let length = try rarNumber(data, ref cursor)
            if length == 0 or length > data.count - cursor
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            let end  = cursor + length
            let kind = try rarNumber(data[until end], ref cursor)
            if kind == 1
            {
                flags |= Compress.Zip.FlagEncrypted
            }
            else if kind == 5
            {
                flags |= RarRedirect
            }

            cursor = end
        }

        return flags
    }

    private func loadRar(file: *File.MappedFile, fileSize: u64, version: File.Version, five: bool)->Zip fail
    {
        var result:   #returntype
        var at = five ? 8_u64 : 7_u64
        var rarFlags: u16
        while at < fileSize
        {
            try checkArchiveCancellation()
            if result.entries.count > EntryLimit
            {
                fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
            }

            let window = try readRange(file, at, Math.min(fileSize - at, 4096_u64 + 64))
            let data   = window.toSlice()
            if five
            {
                if data.count < 7
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                var cursor   = 4_u64
                let headSize = try rarNumber(data, ref cursor)
                let bodyAt   = cursor
                if headSize > 2 * 1024 * 1024
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let full = headSize + bodyAt > data.count ? try readRange(file, at, Math.min(fileSize - at, headSize + bodyAt)) : window
                let end  = bodyAt + headSize
                if end > full.count or Hash.Crc32.compute(full.toSlice()[4 until end]) != (try readU32(data, 0))
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let header  = full.toSlice()[until end]
                let kind    = try rarNumber(header, ref cursor)
                let flags   = try rarNumber(header, ref cursor)
                let extra   = flags & 1 ? (try rarNumber(header, ref cursor)) : 0_u64
                let packed  = flags & 2 ? (try rarNumber(header, ref cursor)) : 0_u64
                let payload = at + end
                if extra > end - cursor or packed > fileSize - payload
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let view = header[until end - extra]
                if kind == 1
                {
                    let archiveFlags = try rarNumber(view, ref cursor)
                    if archiveFlags & 1
                    {
                        rarFlags |= RarSplit
                    }

                    if archiveFlags & 4
                    {
                        rarFlags |= RarSolid
                    }
                }

                if kind == 4
                {
                    fail Errors.UnsupportedFormatError{texts().err_ForeignEncrypted}
                }

                if kind == 5
                {
                    break
                }

                if kind == 2
                {
                    let fileFlags = try rarNumber(view, ref cursor)
                    let unpacked  = try rarNumber(view, ref cursor)
                    let attrs     = try rarNumber(view, ref cursor)
                    var modified  = 0_u64
                    var crc       = 0_u32
                    if fileFlags & 2
                    {
                        modified = cast(u64, try readU32(view, cursor))
                        cursor   += 4
                    }

                    if fileFlags & 4
                    {
                        crc    = try readU32(view, cursor)
                        cursor += 4
                    }

                    let info   = try rarNumber(view, ref cursor)
                    let host   = try rarNumber(view, ref cursor)
                    let length = try rarNumber(view, ref cursor)
                    if length > view.count - cursor
                    {
                        fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                    }

                    var entry = foreignEntry(cleanPath(Compress.Zip.decodeText(view[cursor until cursor + length], true).toString()), MemberContainer.Rar, version)
                    entry.isDirectory      = (fileFlags & 1) != 0
                    entry.uncompressedSize = entry.isDirectory ? 0 : unpacked
                    entry.compressedSize   = packed
                    entry.dataOffset       = payload
                    entry.crc32            = crc
                    entry.flags            = rarFlags | (try rar5ExtraFlags(header[end - extra until]))
                    if flags & 0x18
                    {
                        entry.flags |= RarSplit
                    }

                    if info & 0x40
                    {
                        entry.flags |= RarSolid
                    }

                    let method     = (info >> 7) & 7
                    let windowBits = 17 + ((info >> 10) & 15)
                    entry.method = UnsupportedMethod
                    if (fileFlags & 8) == 0 and
                       (fileFlags & 4) != 0 and
                       (entry.flags & RarRedirect) == 0
                    {
                        if method == 0
                        {
                            entry.method = 0
                            entry.flags  &= ~RarSolid
                        }
                        else if method <= 5 and (info & 0x3F) == 0 and windowBits <= 26
                        {
                            entry.method        = cast(u16, method)
                            entry.rarWindowBits = cast(u8, windowBits)
                        }
                    }

                    if modified
                    {
                        entry.modified = fileTime(modified * 10_000_000 + 116444736000000000)
                    }

                    if host == 1
                    {
                        entry.unixMode      = cast(u16, attrs)
                        entry.unixModeKnown = true
                    }

                    result.entries.add(#move entry)
                }

                at = payload + packed
            }
            else
            {
                if data.count < 7
                {
                    break
                }

                let kind  = data[2]
                let flags = try readU16(data, 3)
                let size  = cast(u64, try readU16(data, 5))
                if size < 7
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                var packed = 0_u64
                if flags & 0x8000 and data.count >= 11
                {
                    packed = cast(u64, try readU32(data, 7))
                }

                if kind == 0x7B
                {
                    break
                }

                if kind == 0x74
                {
                    let full     = size > data.count ? try readRange(file, at, Math.min(fileSize - at, size)) : window
                    let view     = full.toSlice()
                    let unpacked = cast(u64, try readU32(view, 11))
                    let host     = view[15]
                    let crc      = try readU32(view, 16)
                    let date     = try readU16(view, 20)
                    let time     = try readU16(view, 22)
                    let method   = view[25]
                    let nameSize = cast(u64, try readU16(view, 26))
                    let attrs    = try readU32(view, 28)
                    var nameAt   = 32_u64
                    var high     = 0_u64
                    if flags & 0x100
                    {
                        high   = cast(u64, try readU32(view, 32)) << 32
                        nameAt += 8
                    }

                    if nameSize > view.count - nameAt
                    {
                        fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                    }

                    var name = view[nameAt until nameAt + nameSize]
                    for value, index in name
                    {
                        if value == 0
                        {
                            name = name[until index]
                            break
                        }
                    }

                    var entry = foreignEntry(cleanPath(Compress.Zip.decodeText(name, true).toString()), MemberContainer.Rar, version)
                    entry.isDirectory      = (flags & 0xE0) == 0xE0
                    entry.uncompressedSize = entry.isDirectory ? 0 : unpacked | ((flags & 0x100) != 0 ? high : 0)
                    entry.compressedSize   = packed
                    entry.dataOffset       = at + size
                    entry.crc32            = crc
                    entry.method           = method == 0x30 ? 0 : UnsupportedMethod
                    entry.modified         = Compress.Zip.dosDateTime(time, date)
                    if (flags & 0x0F) != 0 or (flags & 0x04) != 0
                    {
                        entry.method = UnsupportedMethod
                    }

                    if host == 3
                    {
                        entry.unixMode      = cast(u16, attrs)
                        entry.unixModeKnown = true
                    }

                    result.entries.add(#move entry)
                }

                at += size + packed
            }
        }

        finishForeign(ref result, version)
        return result
    }

    // ------------------------------------------------------------------ 7z

    private func readSevenZipStreams(reader: *SzReader, archive: *SzArchive) fail
    {
        for
        {
            let id = try reader.byte()
            switch id
            {
            case 0:
                return

            case 6:
                archive.packPos = try reader.number()
                let count = try reader.number()
                if count > EntryLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
                }

                for
                {
                    let sub = try reader.byte()
                    if sub == 0
                    {
                        break
                    }

                    if sub == 9
                    {
                        for _ in count
                        {
                            archive.packSizes.add(try reader.number())
                        }
                    }
                    else if sub == 10
                    {
                        let defined = try reader.bits(count, true)
                        for value in defined where value
                        {
                            discard try reader.u32le()
                        }
                    }
                    else
                    {
                        fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                    }
                }

            case 7:
                if try reader.byte() != 0x0B
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                let count = try reader.number()
                if count > EntryLimit or try reader.byte() != 0
                {
                    fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                }

                var packIndex = 0_u64
                for _ in count
                {
                    var folder: SzFolder
                    let coders = try reader.number()
                    if coders == 0 or coders > 8
                    {
                        fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                    }

                    var simple  = true
                    var totalIn = 0_u64
                    for _ in coders
                    {
                        let flag = try reader.byte()
                        let id   = try reader.bytes(cast(u64, flag & 0x0F))
                        totalIn += 1
                        if flag & 0x10
                        {
                            let numIn  = try reader.number()
                            let numOut = try reader.number()
                            totalIn += numIn - 1
                            if numIn != 1 or numOut != 1
                            {
                                simple = false
                            }
                        }

                        var coder0: SzCoder
                        coder0.method = szMethod(id)
                        if flag & 0x20
                        {
                            let size = try reader.number()
                            coder0.props.add(try reader.bytes(size))
                        }

                        if coder0.method == UnsupportedMethod
                        {
                            simple = false
                        }

                        folder.coders.add(#move coder0)
                    }

                    // Bind pairs route one coder's output into another's input; a chain has one
                    // pair fewer than it has coders and a single packed stream.
                    var bindIn:  Array!{u64}
                    var bindOut: Array!{u64}
                    for _ in coders - 1
                    {
                        bindIn.add(try reader.number())
                        bindOut.add(try reader.number())
                    }

                    let packed = totalIn > coders - 1 ? totalIn - (coders - 1) : 1_u64
                    if packed > 1
                    {
                        for _ in packed
                        {
                            discard try reader.number()
                        }
                    }

                    if simple
                    {
                        var start = 0_u64
                        for candidate in coders
                        {
                            var bound = false
                            for value in bindIn where value == candidate
                            {
                                bound = true
                            }

                            if not bound
                            {
                                start = candidate
                            }
                        }

                        var current = start
                        for _ in coders
                        {
                            folder.order.add(current)
                            for pair, pairIndex in bindOut where pair == current
                            {
                                current = bindIn[pairIndex]
                            }
                        }

                        folder.method = folder.coders[folder.order[0]].method
                    }
                    else
                    {
                        folder.method = UnsupportedMethod
                    }

                    folder.packCount   = packed
                    folder.firstPack   = packIndex
                    packIndex          += packed
                    folder.streamCount = 1
                    folder.unpackSize  = coders
                    archive.folders.add(#move folder)
                }

                for
                {
                    let sub = try reader.byte()
                    if sub == 0
                    {
                        break
                    }

                    if sub == 0x0C
                    {
                        for ref folder in archive.folders
                        {
                            let outputs = folder.unpackSize
                            for _ in outputs
                            {
                                folder.sizes.add(try reader.number())
                            }

                            // The folder's own size is that of the last coder in decode order.
                            folder.unpackSize = folder.order.count ? folder.sizes[folder.order[folder.order.count - 1]] : folder.sizes[folder.sizes.count - 1]
                        }
                    }
                    else if sub == 0x0A
                    {
                        let defined = try reader.bits(archive.folders.count, true)
                        for value, index in defined where value
                        {
                            archive.folders[index].crcDefined = true
                            archive.folders[index].crc        = try reader.u32le()
                        }
                    }
                    else
                    {
                        fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                    }
                }

            case 8:
                try readSevenZipSubStreams(reader, archive)

            default:
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }
        }
    }

    // Substream sizes and checksums, stored into the files by the caller through `files`.
    private func readSevenZipSubStreams(reader: *SzReader, archive: *SzArchive) fail
    {
        var counts: Array!{u64}
        for _ in archive.folders.count
        {
            counts.add(1)
        }

        var id = try reader.byte()
        if id == 0x0D
        {
            for index in counts.count
            {
                counts[index] = try reader.number()
                if counts[index] > EntryLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
                }
            }

            id = try reader.byte()
        }

        for index in counts.count
        {
            archive.folders[index].streamCount = counts[index]
        }

        // Sizes and checksums are parked in `files` entries created per substream.
        var sizes: Array!{u64}
        for index in counts.count
        {
            if counts[index] == 0
            {
                continue
            }

            var sum = 0_u64
            for _ in counts[index] - 1
            {
                if id == 9
                {
                    let size = try reader.number()
                    sizes.add(size)
                    sum += size
                }
            }

            if sum > archive.folders[index].unpackSize
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            sizes.add(archive.folders[index].unpackSize - sum)
        }

        if id == 9
        {
            id = try reader.byte()
        }

        var unknown = 0_u64
        for index in counts.count
        {
            if not (counts[index] == 1 and archive.folders[index].crcDefined)
            {
                unknown += counts[index]
            }
        }

        var crcs:  Array!{u32}
        var known: Array!{bool}
        if id == 0x0A
        {
            let defined = try reader.bits(unknown, true)
            var values: Array!{u32}
            for value in defined
            {
                values.add(value ? try reader.u32le() : 0)
            }

            var cursor = 0_u64
            for index in counts.count
            {
                if counts[index] == 1 and archive.folders[index].crcDefined
                {
                    crcs.add(archive.folders[index].crc)
                    known.add(true)
                    continue
                }

                for _ in counts[index]
                {
                    crcs.add(values[cursor])
                    known.add(defined[cursor])
                    cursor += 1
                }
            }

            id = try reader.byte()
        }
        else
        {
            for index in counts.count
            {
                for _ in counts[index]
                {
                    let single = counts[index] == 1 and archive.folders[index].crcDefined
                    crcs.add(single ? archive.folders[index].crc : 0)
                    known.add(single)
                }
            }
        }

        if id != 0
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        var cursor = 0_u64
        for index in counts.count
        {
            var offset = 0_u64
            for _ in counts[index]
            {
                var item: SzFile
                item.hasStream  = true
                item.size       = sizes[cursor]
                item.crc        = crcs[cursor]
                item.crcDefined = known[cursor]
                item.folder     = index
                item.offset     = offset
                archive.files.add(#move item)
                offset += sizes[cursor]
                cursor += 1
            }
        }
    }

    private func parseSevenZip(header: [..] const u8, archive: *SzArchive) fail
    {
        var reader = SzReader{data: header}
        if try reader.byte() != 1
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        var streams: Array!{SzFile}
        var id = try reader.byte()
        if id == 2
        {
            while try reader.byte() != 0
            {
                let size = try reader.number()
                discard try reader.bytes(size)
            }

            id = try reader.byte()
        }

        if id == 3
        {
            fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
        }

        if id == 4
        {
            try readSevenZipStreams(ref reader, archive)
            id = try reader.byte()
        }

        streams = #move archive.files
        if id == 5
        {
            let count = try reader.number()
            if count > EntryLimit
            {
                fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
            }

            var empty:     Array!{bool}
            var emptyFile: Array!{bool}
            var names:     Array!{String}
            var times:     Array!{u64}
            var timeKnown: Array!{bool}
            var attrs:     Array!{u32}
            var attrKnown: Array!{bool}
            empty.resize(count)
            for
            {
                let kind = try reader.byte()
                if kind == 0
                {
                    break
                }

                let size  = try reader.number()
                let body  = try reader.bytes(size)
                var inner = SzReader{data: body}
                switch kind
                {
                case 0x0E:
                    empty = #move try inner.bits(count, false)

                case 0x0F:
                    var total = 0_u64
                    for value in empty where value
                    {
                        total += 1
                    }

                    emptyFile = #move try inner.bits(total, false)

                case 0x11:
                    if try inner.byte() != 0
                    {
                        fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                    }

                    var start = inner.at
                    var units = 0_u64
                    while inner.at + 1 < body.count + 0 and names.count < count
                    {
                        let low  = body[inner.at]
                        let high = body[inner.at + 1]
                        inner.at += 2
                        units    += 1
                        if low == 0 and high == 0
                        {
                            names.add(Text.decode(body[start until inner.at - 2], .Utf16Le))
                            start = inner.at
                            units = 0
                        }
                    }

                case 0x14:
                    let defined = try inner.bits(count, true)
                    if try inner.byte() != 0
                    {
                        fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                    }

                    for value in defined
                    {
                        timeKnown.add(value)
                        times.add(value ? try inner.u64le() : 0)
                    }

                case 0x15:
                    let defined = try inner.bits(count, true)
                    if try inner.byte() != 0
                    {
                        fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
                    }

                    for value in defined
                    {
                        attrKnown.add(value)
                        attrs.add(value ? try inner.u32le() : 0)
                    }

                default:
                    break
                }
            }

            var streamAt = 0_u64
            var emptyAt  = 0_u64
            for index in count
            {
                var item: SzFile
                if index < names.count
                {
                    item.name = names[index]
                }

                if not empty[index]
                {
                    if streamAt >= streams.count
                    {
                        fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                    }

                    item     = streams[streamAt]
                    streamAt += 1
                    if index < names.count
                    {
                        item.name = names[index]
                    }
                }
                else
                {
                    item.isDir = not (emptyAt < emptyFile.count and emptyFile[emptyAt])
                    emptyAt    += 1
                }

                if index < timeKnown.count and timeKnown[index]
                {
                    item.modified = fileTime(times[index])
                }

                if index < attrKnown.count and attrKnown[index]
                {
                    item.attributes = attrs[index]
                    item.attrKnown  = true
                    if (attrs[index] & 0x10) != 0
                    {
                        item.isDir = true
                    }
                }

                archive.files.add(#move item)
            }
        }
        else
        {
            archive.files = #move streams
        }
    }

    // Decodes the stream of one folder into memory.
    private func decodeSevenZipFolder(file: *File.MappedFile, archive: *const SzArchive, folderIndex: u64)->Array!{u8} fail
    {
        let folder = archive.folders[folderIndex]
        if folder.method == UnsupportedMethod or folder.unpackSize > Zip.previewLimit()
        {
            fail Errors.UnsupportedFormatError{texts().err_ForeignMethod}
        }

        var start = 32 + archive.packPos
        for index in folder.firstPack
        {
            start += archive.packSizes[index]
        }

        if folder.firstPack >= archive.packSizes.count
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        var plain = try readRange(file, start, archive.packSizes[folder.firstPack])
        try checkArchiveCancellation()
        for coderIndex in folder.order
        {
            let coder = folder.coders[coderIndex]
            let size  = folder.sizes[coderIndex]
            if size > Zip.previewLimit()
            {
                fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
            }

            switch coder.method
            {
            case 0:
                break

            case 1:
                plain = #move try Compress.Lzma.decompress(coder.props.toSlice(), plain.toSlice(), size, Zip.previewLimit())

            case 2:
                if coder.props.count < 1
                {
                    fail Errors.InvalidFormatError{texts().err_ForeignHeader}
                }

                plain = #move try Compress.Lzma.decompressLzma2(coder.props[0], plain.toSlice(), Zip.previewLimit())

            case 3:
                var inflated: Array!{u8}
                var inflater: Compress.Inflate
                try inflater.decompress(ref inflated, plain.toSlice(), maxOutputSize: size)
                plain = #move inflated

            case 4:
                plain = #move try Compress.Bzip2.decompress(plain.toSlice(), Zip.previewLimit())

            case 11:
                Compress.Filters.delta(plain.toSlice(), coder.props.count ? cast(u64, coder.props[0]) + 1 : 1)

            case 5:
                Compress.Filters.x86(plain.toSlice())

            case 6:
                Compress.Filters.powerPc(plain.toSlice())

            case 7:
                Compress.Filters.arm(plain.toSlice())

            case 8:
                Compress.Filters.armThumb(plain.toSlice())

            case 9:
                Compress.Filters.sparc(plain.toSlice())

            default:
                Compress.Filters.arm64(plain.toSlice())
            }

            if plain.count != size
            {
                fail Errors.InvalidFormatError{texts().err_SizeMismatch}
            }
        }

        if plain.count != folder.unpackSize
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        return #move plain
    }

    // Reads and decodes the 7z header, following an encoded header when there is one.
    private func openSevenZip(file: *File.MappedFile, fileSize: u64)->SzArchive fail
    {
        var result: #returntype
        let start  = try readRange(file, 0, 32)
        let offset = try readU64(start.toSlice(), 12)
        let size   = try readU64(start.toSlice(), 20)
        if size == 0
        {
            return result
        }

        if size > ForeignHeaderLimit or
           offset > fileSize or
           size > fileSize - 32 or
           offset > fileSize - 32 - size
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        var header = try readRange(file, 32 + offset, size)
        if Hash.Crc32.compute(header.toSlice()) != (try readU32(start.toSlice(), 28))
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        for _ in 4
        {
            if header.count == 0
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            if header[0] == 1
            {
                var archive: SzArchive
                try parseSevenZip(header.toSlice(), ref archive)
                return #move archive
            }

            if header[0] != 0x17
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            var reader = SzReader{data: header.toSlice(), at: 1}
            var info: SzArchive
            try readSevenZipStreams(ref reader, ref info)
            if info.folders.count == 0
            {
                fail Errors.InvalidFormatError{texts().err_ForeignHeader}
            }

            header = #move try decodeSevenZipFolder(file, ref info, 0)
        }

        fail Errors.InvalidFormatError{texts().err_ForeignHeader}
    }

    private func loadSevenZip(file: *File.MappedFile, fileSize: u64, version: File.Version)->Zip fail
    {
        var result: #returntype
        var archive = try openSevenZip(file, fileSize)
        for item, index in archive.files
        {
            var entry = foreignEntry(cleanPath(item.name.toString()), MemberContainer.SevenZip, version)
            entry.isDirectory      = item.isDir
            entry.uncompressedSize = item.isDir ? 0 : item.size
            entry.dataOffset       = index
            entry.crc32            = item.crc
            entry.modified         = item.modified
            entry.method           = item.hasStream ? archive.folders[item.folder].method : 0
            if item.attrKnown and (item.attributes & 0x8000) != 0
            {
                entry.unixMode      = cast(u16, item.attributes >> 16)
                entry.unixModeKnown = true
            }

            result.entries.add(#move entry)
        }

        finishForeign(ref result, version)
        return result
    }

    private func readSevenZipMember(file: *File.MappedFile, entry: *const ZipEntry, sourceRange: maybe *MemberRange)->Array!{u8} fail
    {
        var result: #returntype
        if sourceRange
        {
            deref sourceRange = {}
        }

        let size    = try file.size()
        let archive = try openSevenZip(file, size)
        if entry.dataOffset >= archive.files.count
        {
            fail Errors.InvalidFormatError{texts().err_ForeignHeader}
        }

        let item = archive.files[entry.dataOffset]
        if not item.hasStream
        {
            return result
        }

        let folder = try decodeSevenZipFolder(file, ref archive, item.folder)
        if item.offset > folder.count or item.size > folder.count - item.offset
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        result.add(folder.toSlice()[item.offset until item.offset + item.size])
        if item.crcDefined and Hash.Crc32.compute(result.toSlice()) != item.crc
        {
            fail Errors.InvalidFormatError{texts().err_Checksum}
        }

        return result
    }
}
