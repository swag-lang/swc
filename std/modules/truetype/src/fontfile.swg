#global #[Swag.StrictSafety]

using Swag, Core

// Larger fonts can contain megabytes of tables outside the selected face or instance.
const MinFontCompactionSize = 1024_u64 * 1024
private const TagGvar       = tableTag("gvar")

private func isTrueTypeSfnt(signature: u32)->bool => signature == TAG_SFNT or signature == TAG_TRUE

private struct FontTable
{
    sourceOffset:    u32
    length:          u32
    directoryOffset: u32
}

private struct FontInput
{
    length: u64
    #[Swag.View]
    stream: maybe *File.FileStream
    #[Swag.View]
    bytes: maybe [..] const u8
}

impl FontInput
{
    mtd readAt(offset: u64, buffer: [..] u8) fail
        where waits
    {
        if offset > .length or buffer.count > .length - offset
        {
            try fault(.BrokenFile)
        }

        if let stream = .stream
        {
            if (try readFontRange(stream, offset, buffer)) != buffer.count
            {
                try fault(.BrokenFile)
            }
        }
        else
        {
            let source = unwrap .bytes
            Slice.copy(buffer, source[offset until offset + buffer.count])
        }
    }
}

// Copies one SFNT into an owned buffer and adjusts the original directory offsets.
private func compactSfnt(source: *FontInput, memberOffset: u64, header: [..] const u8, collection: bool)->Array!{u8} fail
    where waits
{
    let trueType      = isTrueTypeSfnt(try readU32(header, 0))
    let tableCount    = try readU16(header, 4)
    let directorySize = header.count + cast(u64, tableCount) * 16
    if directorySize == header.count or directorySize >= source.length
    {
        return {}
    }

    var result: #returntype
    result.add(header)
    result.resize(directorySize)
    try source.readAt(memberOffset + header.count, result.toSlice()[header.count to])

    var tables: Array!{FontTable}
    tables.reserve(tableCount)
    var memberSize        = directorySize
    var omittedVariations = false
    for tableIndex in tableCount
    {
        let record = cast(u32, header.count) + cast(u32, tableIndex) * 16
        let offset = try readU32(result.toSlice(), record + 8)
        var length = try readU32(result.toSlice(), record + 12)
        if offset > source.length or length > source.length - offset
        {
            try fault(.BrokenFile)
        }

        // The default instance reads its outlines from glyf. Preserve the directory
        // and its range validation while omitting the unused glyph variation data.
        if trueType and
           length and
           (collection or length >= MinFontCompactionSize) and
           (try readU32(result.toSlice(), record)) == TagGvar
        {
            Math.writeBigEndian(result.toSlice(), record + 12, 0_u32)
            length = 0
            omittedVariations = true
        }

        tables.add({offset, length, record})
        memberSize += (cast(u64, length) + 3) & ~3_u64
    }

    if (not collection and not omittedVariations) or
       memberSize >= source.length or
       memberSize > Swag.U32.Max
    {
        return {}
    }

    // Read in file order even when the collection's directory is sorted by tag.
    tables.sort(func(a, b) => a.sourceOffset <=> b.sourceOffset)
    result.reserve(memberSize)
    discard result.emplaceInitSlice(memberSize - directorySize)
    let bytes  = result.toSlice()
    var target = directorySize
    for table in tables
    {
        if table.length
        {
            try source.readAt(table.sourceOffset, bytes[target until target + table.length])
        }

        Math.writeBigEndian(bytes, table.directoryOffset + 8, cast(u32, target))
        let padding = (4 - (table.length & 3)) & 3
        if padding
        {
            Slice.clear(bytes[target + table.length until target + table.length + padding])
        }

        target += cast(u64, table.length) + padding
    }

    return result
}

private func readCollectionMember(source: *FontInput, faceIndex, faceCount: u32)->Array!{u8} fail
    where waits
{
    if faceIndex >= faceCount
    {
        try fault(.FaceIndex)
    }

    var memberAddress: [4] u8
    try source.readAt(12 + cast(u64, faceIndex) * 4, memberAddress)
    let memberOffset = cast(u64, try readU32(memberAddress, 0))

    var header: [12] u8
    try source.readAt(memberOffset, header)
    try checkSfntVersion(header, 0)
    return try compactSfnt(source, memberOffset, header, collection: true)
}

func readFontFile(path: string, faceIndex: u32)->struct { bytes: Array!{u8}, faceIndex: u32 } fail
    where waits
{
    var stream = try File.openRead(path)
    let length = try stream.size()
    if length >= MinFontCompactionSize and stream.canSeek
    {
        var header: [12] u8
        if try stream.readExact(header)
        {
            let signature = try readU32(header, 0)
            var source    = FontInput{length: length, stream: ref stream}
            var member: Array!{u8}
            if signature == TAG_TTCF
            {
                member = try readCollectionMember(ref source, faceIndex, try readU32(header, 8))
            }
            else if not faceIndex and isTrueTypeSfnt(signature)
            {
                member = try compactSfnt(ref source, 0, header, collection: false)
            }

            if not member.isEmpty()
            {
                return {bytes: #move member, faceIndex: 0}
            }
        }

        try stream.seek(.Begin, 0)
    }

    var bytes = try readCompleteFont(ref stream, length)
    return {bytes: #move bytes, faceIndex: faceIndex}
}

// The tables 'metadataIn' reads, and how much of each it looks at. Only the names need the whole table.
private struct MetadataTable
{
    tag:   u32
    limit: u32
}

private const MetadataTables: [4] MetadataTable = [{TAG_NAME, Swag.U32.Max}, {TAG_HEAD, 54}, {TAG_OS2, 100}, {TAG_POST, 32}]

// Reads the metadata of every face in a file without reading its outlines.
//
// Listing the fonts of a machine opens hundreds of files, whose largest hold tens of megabytes.
func readFileMetadataIn(path: string)->Array!{FaceMetadata} fail
    where waits
{
    var stream = try File.openRead(path)
    let length = try stream.size()
    var header: [12] u8
    if not try stream.readExact(header)
    {
        try fault(.UnknownFormat)
    }

    var result: #returntype
    let signature = try readU32(header, 0)
    if signature == TAG_WOFF or not stream.canSeek
    {
        try stream.seek(.Begin, 0)
        let bytes = try readCompleteFont(ref stream, length)
        for index in try countFacesIn(bytes.toSlice())
        {
            result.add(try metadataIn(bytes.toSlice(), index))
        }

        return result
    }

    var source = FontInput{length: length, stream: ref stream}
    if signature != TAG_TTCF
    {
        let tables = try readMetadataTables(ref source, 0)
        result.add(try metadataIn(tables.toSlice(), 0))
        return result
    }

    let faceCount = try readU32(header, 8)
    if not faceCount
    {
        try fault(.UnknownFormat)
    }

    if cast(u64, faceCount) * 4 > length - 12
    {
        try fault(.BrokenFile)
    }

    var offsets: Array!{u8}
    offsets.resize(cast(u64, faceCount) * 4)
    try source.readAt(12, offsets.toSlice())
    for index in faceCount
    {
        let tables = try readMetadataTables(ref source, try readU32(offsets.toSlice(), cast(u64, index) * 4))
        result.add(try metadataIn(tables.toSlice(), 0))
    }

    return result
}

// Copies the metadata tables of one face into a small font of its own.
private func readMetadataTables(source: *FontInput, faceOffset: u64)->Array!{u8} fail
{
    var header: [12] u8
    try source.readAt(faceOffset, header)
    try checkSfntVersion(header, 0)

    var directory: Array!{u8}
    directory.resize(cast(u64, try readU16(header, 4)) * 16)
    try source.readAt(faceOffset + 12, directory.toSlice())

    var result: #returntype
    result.add(header)
    result.resize(12 + MetadataTables.count * 16)
    var kept = 0_u16
    for wanted in MetadataTables
    {
        var record = 0_u64
        while record < directory.count and (try readU32(directory.toSlice(), record)) != wanted.tag
        {
            record += 16
        }

        if record == directory.count
        {
            continue
        }

        let offset = cast(u64, try readU32(directory.toSlice(), record + 8))
        let length = try readU32(directory.toSlice(), record + 12)
        if offset > source.length or length > source.length - offset
        {
            try fault(.BrokenFile)
        }

        let size   = Math.min(length, wanted.limit)
        let target = result.count
        result.resize(target + size)
        try source.readAt(offset, result.toSlice()[target to])

        let fields: [4] u32 = [Math.nativeToBigEndian(wanted.tag), 0, Math.nativeToBigEndian(cast(u32, target)), Math.nativeToBigEndian(size)]
        Slice.storeAt(result.toSlice(), 12 + cast(u64, kept) * 16, fields)
        kept += 1
    }

    Math.writeBigEndian(result.toSlice(), 4, kept)
    return result
}

func readFontSnapshot(path: string)->Array!{u8} fail
    where waits
{
    var stream = try File.openRead(path)
    return try readCompleteFont(ref stream, try stream.size())
}

private func readCompleteFont(stream: *File.FileStream, length: u64)->Array!{u8} fail
    where waits
{
    var result: #returntype
    if not length
    {
        return result
    }

    let kept = try readFontRange(stream, 0, result.emplaceInitSlice(length), cursorAtOffset: true)
    result.truncate(kept)
    return result
}

// Compacts a member when the caller already holds the collection bytes.
func copyFontMember(bytes: [..] const u8, faceIndex: u32)->Array!{u8} fail
    where waits
{
    if bytes.count < MinFontCompactionSize
    {
        return {}
    }

    let signature = try readU32(bytes, 0)
    var source    = FontInput{length: bytes.count, bytes: bytes}
    if signature == TAG_TTCF
    {
        return try readCollectionMember(ref source, faceIndex, try readU32(bytes, 8))
    }

    if not faceIndex and isTrueTypeSfnt(signature)
    {
        return try compactSfnt(ref source, 0, try getSlice(bytes, 0, 12), collection: false)
    }

    return {}
}

private func readFontRange(stream: *File.FileStream, offset: u64, buffer: [..] u8, cursorAtOffset = false)->u64 fail
    where waits
{
    #static if #os == Swag.TargetOs.Linux
    {
        let workers = stream.canSeek ? fontReadWorkers(buffer.count) : 0
        if workers > 1
        {
            let parallelRead = try readParallelFontRange(stream, offset, buffer, workers)
            if parallelRead.ok
            {
                return parallelRead.count
            }
        }
    }

    if not cursorAtOffset
    {
        try stream.seek(.Begin, offset)
    }

    return try stream.read(buffer)
}
