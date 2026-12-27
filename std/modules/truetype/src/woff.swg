#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

private const LargeWoffTableBytes = 1024 * 1024

// Header and directory fields needed to rebuild a WOFF1 font as sfnt.
struct WoffHeader
{
    flavor:           u32
    length:           u32
    totalSfntSize:    u32
    numTables:        u16
    fontMajorVersion: u16
    fontMinorVersion: u16
}

struct WoffTableRecord
{
    tag:        u32
    offset:     u32
    compLength: u32
    origLength: u32
    checksum:   u32
    sfntOffset: u64
}

// WOFF blocks are four-byte aligned with at most three zero padding bytes.
func checkWoffPadding(block: [..] const u8, start, end: u64) fail
{
    if end < start or end - start > 3
    {
        try fault(.BrokenTable)
    }

    for byte in try getSlice(block, start, end - start) where byte
    {
        try fault(.BrokenTable)
    }
}

// Optional metadata and private blocks use a zero offset and length when absent, and
// otherwise fit in the file after the fixed header and directory.
private func checkWoffBlock(block: [..] const u8, offset, length: u32, directoryEnd: u64) fail
{
    if not offset
    {
        if length
        {
            try fault(.BrokenTable)
        }

        return
    }

    if not length or offset < directoryEnd or (offset & 3) != 0
    {
        try fault(.BrokenTable)
    }

    try assertRange(block, offset, length)
}

// Parses the WOFF1 header and table directory without expanding compressed tables.
func readWoffDirectory(block: [..] const u8)->{ header: WoffHeader, tables: Array!{WoffTableRecord}, largeCompressedTables: u16 } fail
{
    var result: #returntype
    if block.count < 44 or peekU32(block, 0) != TAG_WOFF
    {
        try fault(.BrokenTable)
    }

    result.header.flavor           = try readU32(block, 4)
    result.header.length           = try readU32(block, 8)
    result.header.numTables        = try readU16(block, 12)
    result.header.totalSfntSize    = try readU32(block, 16)
    result.header.fontMajorVersion = try readU16(block, 20)
    result.header.fontMinorVersion = try readU16(block, 22)

    if result.header.flavor != TAG_SFNT and
       result.header.flavor != TAG_TRUE and
       result.header.flavor != TAG_OTTO
    {
        try fault(.BrokenTable)
    }

    // The reconstructed sfnt searchRange is stored in 16 bits, so at most 4095
    // directory entries can be represented without overflowing it.
    if result.header.length != block.count or
       (try readU16(block, 14)) != 0 or
       not result.header.numTables or
       result.header.numTables > 4095
    {
        try fault(.BrokenTable)
    }

    let directoryEnd = 44_u64 + cast(u64, result.header.numTables) * 20
    try assertRange(block, 44, directoryEnd - 44)

    let metadataOffset     = try readU32(block, 24)
    let metadataLength     = try readU32(block, 28)
    let metadataOrigLength = try readU32(block, 32)
    try checkWoffBlock(block, metadataOffset, metadataLength, directoryEnd)
    if (metadataOffset != 0) != (metadataOrigLength != 0)
    {
        try fault(.BrokenTable)
    }

    let privateOffset = try readU32(block, 36)
    let privateLength = try readU32(block, 40)
    try checkWoffBlock(block, privateOffset, privateLength, directoryEnd)

    result.tables.resize(result.header.numTables)
    var physicalOrder: Array!{u64}
    physicalOrder.reserve(result.header.numTables)
    var previousTag      = 0_u32
    var expectedSfntSize = 12_u64 + cast(u64, result.header.numTables) * 16
    for index in result.header.numTables
    {
        let base = 44_u64 + cast(u64, index) * 20
        var record: WoffTableRecord
        record.tag        = try readU32(block, base)
        record.offset     = try readU32(block, base + 4)
        record.compLength = try readU32(block, base + 8)
        record.origLength = try readU32(block, base + 12)
        record.checksum   = try readU32(block, base + 16)

        if (index and record.tag <= previousTag) or
           record.compLength > record.origLength or
           record.offset < directoryEnd or
           (record.offset & 3) != 0
        {
            try fault(.BrokenTable)
        }

        try assertRange(block, record.offset, record.compLength)
        physicalOrder.add((cast(u64, record.offset) << 32) | record.compLength)
        if record.compLength >= LargeWoffTableBytes and record.compLength < record.origLength
        {
            result.largeCompressedTables += 1
        }

        record.sfntOffset    = expectedSfntSize
        previousTag          = record.tag
        expectedSfntSize     += (cast(u64, record.origLength) + 3) & ~3_u64
        result.tables[index] = record
    }

    if expectedSfntSize != result.header.totalSfntSize
    {
        try fault(.BrokenTable)
    }

    // Check padding and overlap in file order. At a shared offset, visit empty blocks first.
    // The metadata and private blocks follow every table, in that order.
    physicalOrder.sort()
    var previousEnd = directoryEnd
    for entry in physicalOrder
    {
        let offset = entry >> 32
        let length = entry & Swag.U32.Max
        try checkWoffPadding(block, previousEnd, offset)
        previousEnd = offset + length
    }

    if metadataOffset
    {
        try checkWoffPadding(block, previousEnd, metadataOffset)
        previousEnd = cast(u64, metadataOffset) + metadataLength
    }

    if privateOffset
    {
        try checkWoffPadding(block, previousEnd, privateOffset)
        previousEnd = cast(u64, privateOffset) + privateLength
    }

    try checkWoffPadding(block, previousEnd, result.header.length)
    return result
}

// The validated directory assigns every table its own destination range.
private func inflateWoffTables(block: [..] const u8, tables: [..] const WoffTableRecord, destination: [..] u8) fail
    where waits
{
    var errors: Array!{Swag.Error}
    errors.resize(tables.count)

    // The place of a table holds its padding too.
    var places: Array!{Swag.Rect2}
    places.reserve(tables.count)
    for ref record in tables
    {
        places.add({left: cast(u32, record.sfntOffset), top: 0, width: (record.origLength + 3) & ~3_u32, height: 1})
    }

    let outputs = try Swag.rectsOf(destination, destination.count, places.toSlice())
    parallel for |block, tables, const outputs, ref errors| index in tables.count
    {
        catch
        {
            let record = tables[index]
            if not record.origLength
            {
                continue
            }

            let output = outputs[index][0]
            let bytes  = try getSlice(block, record.offset, record.compLength)
            if record.compLength == record.origLength
            {
                Slice.copy(output[until bytes.count], bytes)
            }
            else
            {
                var zlib: Compress.ZLib
                let decoded = try zlib.decompressInto(output[until record.origLength], bytes)
                if decoded != record.origLength
                {
                    try fault(.BrokenTable)
                }
            }

            Slice.clear(output[record.origLength to])
        } into errors[index]
    }

    for error in errors
    {
        try error.raise()
    }
}

// Rebuilds one WOFF1 font into the sfnt representation shared by the face parser.
func inflateWoff(block: [..] const u8)->Array!{u8} fail
    where waits
{
    let directory = try readWoffDirectory(block)
    let header    = directory.header

    var result: #returntype
    result.reserve(header.totalSfntSize)
    result.resize(12_u64 + cast(u64, header.numTables) * 16)

    let searchPower = Math.roundDownToPowerOf2(cast(u32, header.numTables))
    let searchRange = searchPower * 16
    let sfnt        = result.toSlice()
    Math.writeBigEndian(sfnt, 0, header.flavor)
    Math.writeBigEndian(sfnt, 4, header.numTables)
    Math.writeBigEndian(sfnt, 6, cast(u16, searchRange))
    Math.writeBigEndian(sfnt, 8, cast(u16, Math.trailingZeros(searchPower)))
    Math.writeBigEndian(sfnt, 10, cast(u16, cast(u32, header.numTables) * 16 - searchRange))

    var entry = 12_u64
    for record in directory.tables
    {
        Math.writeBigEndian(sfnt, entry, record.tag)
        Math.writeBigEndian(sfnt, entry + 4, record.checksum)
        Math.writeBigEndian(sfnt, entry + 8, cast(u32, record.sfntOffset))
        Math.writeBigEndian(sfnt, entry + 12, record.origLength)
        entry += 16
    }

    if directory.largeCompressedTables >= 2 and Swag.workerCount() > 1
    {
        result.resizeUninitialized(header.totalSfntSize)
        try inflateWoffTables(block, directory.tables.toSlice(), result.toSlice())
        return result
    }

    var zlib: Compress.ZLib
    for record in directory.tables
    {
        let bytes = try getSlice(block, record.offset, record.compLength)
        if record.compLength == record.origLength
        {
            result.add(bytes)
        }
        else
        {
            try zlib.decompress(ref result, bytes, maxOutputSize: record.origLength)
        }

        if result.count - record.sfntOffset != record.origLength
        {
            try fault(.BrokenTable)
        }

        result.resize((result.count + 3) & ~3_u64)
    }

    return result
}
