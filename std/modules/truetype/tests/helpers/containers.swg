#global #[Swag.StrictSafety]
#global internal

using Swag, Core

// Wraps an sfnt font in WOFF1, compressing tables where zlib saves space.
func buildWoffFont(sfnt: [..] const u8, reverseBlocks = false)->Array!{u8} fail
{
    let numTables = try readU16(sfnt, 4)
    var result: Array!{u8}
    result.resize(44 + cast(u64, numTables) * 20)
    writeBigU32(ref result, 0, TAG_WOFF)
    writeBigU32(ref result, 4, try readU32(sfnt, 0))
    writeBigU16(ref result, 12, numTables)
    writeBigU32(ref result, 16, cast(u32, sfnt.count))

    var zlib: Compress.ZLib
    for position in numTables
    {
        let index         = reverseBlocks ? numTables - 1 - position : position
        let sfntRecord    = 12_u64 + cast(u64, index) * 16
        let tag           = try readU32(sfnt, sfntRecord)
        let checksum      = try readU32(sfnt, sfntRecord + 4)
        let offset        = try readU32(sfnt, sfntRecord + 8)
        let length        = try readU32(sfnt, sfntRecord + 12)
        let original      = try getSlice(sfnt, offset, length)
        let compressed    = try zlib.compress(original)
        let useCompressed = compressed.count < original.count
        let payload       = useCompressed ? compressed.toSlice() : original

        while (result.count & 3) != 0
        {
            result.add(0)
        }

        let woffOffset = cast(u32, result.count)
        result.add(payload)

        let woffRecord = 44_u64 + cast(u64, index) * 20
        writeBigU32(ref result, woffRecord, tag)
        writeBigU32(ref result, woffRecord + 4, woffOffset)
        writeBigU32(ref result, woffRecord + 8, cast(u32, payload.count))
        writeBigU32(ref result, woffRecord + 12, length)
        writeBigU32(ref result, woffRecord + 16, checksum)
    }

    writeBigU32(ref result, 8, cast(u32, result.count))
    return result
}

// Packs the named font files into one `ttcf` collection, so a collection can be
// exercised without checking a second multi-megabyte binary into the repository.
//
// Every table record addresses the whole file rather than its own offset table, so
// each font's records are shifted by wherever that font landed after the header.
func buildFontCollection(fileNames: [..] const string)->Array!{u8}
{
    var result: #returntype

    let headerSize = 12 + cast(u64, fileNames.count) * 4
    result.resize(headerSize)

    var fontOffsets: Array!{u32}
    for name in fileNames
    {
        // Every offset table is four-byte aligned, which is what a real collection does.
        result.resize((result.count + 3) & ~3_u64)
        let fontOffset = cast(u32, result.count)
        fontOffsets.add(fontOffset)

        let font = loadFontBytes(name)
        result.add(font.toSlice())

        let tableCount = readBigU16(ref result, cast(u64, fontOffset) + 4)
        for index in tableCount
        {
            let record = cast(u64, fontOffset) + 12 + cast(u64, index) * 16
            writeBigU32(ref result, record + 8, readBigU32(ref result, record + 8) + fontOffset)
        }
    }

    writeBigU32(ref result, 0, tableTag("ttcf"))
    writeBigU32(ref result, 4, 0x0001_0000)
    writeBigU32(ref result, 8, cast(u32, fileNames.count))
    for offset, index in fontOffsets
    {
        writeBigU32(ref result, 12 + cast(u64, index) * 4, offset)
    }

    return result
}
