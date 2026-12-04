//! Format: Panasonic RW2 raw format 8 tiles.
//! Role: Validates explicit Huffman, linearization and coverage metadata for a C8 mosaic.

#global namespace Raw

using Swag, Core, Core.Errors

private func readPanasonicC8Tag(fields: const *DngSensorIfd, tag, length, count: u32)->const [*] u8 fail
{
    let field = try fields.field(tag)
    if field.kind != 7 or field.count != length
    {
        fail InvalidFormatError{"Panasonic C8 metadata has an invalid field size"}
    }

    let data = fields.reader.bytes.buffer + field.data
    if Tiff.rd16(data, true) != count
    {
        fail InvalidFormatError{"Panasonic C8 metadata array count is inconsistent"}
    }

    return data + 2
}

private func readPanasonicC8Tiles(fields: const *DngSensorIfd, tiles: [..] PanasonicC8Tile, width, height: u32)->u32 fail
{
    let columns = try fields.integer(0x0042)
    let rows    = try fields.integer(0x0043)
    if not columns or not rows or columns > 5 or rows > 5 or rows * columns > tiles.count
    {
        fail InvalidFormatError{"Panasonic C8 tile grid is out of range"}
    }

    let count   = rows * columns
    let offsets = try readPanasonicC8Tag(fields, 0x0044, 50, count)
    let left    = try readPanasonicC8Tag(fields, 0x0045, 50, count)
    let sizes   = try readPanasonicC8Tag(fields, 0x0046, 50, count)
    let widths  = try readPanasonicC8Tag(fields, 0x0047, 26, count)
    let heights = try readPanasonicC8Tag(fields, 0x0048, 26, count)
    var y: u32
    for row in rows
    {
        let first     = row * columns
        let rowHeight = cast(u32, Tiff.rd16(heights + first * 2, true))
        if not rowHeight or rowHeight & 1 or rowHeight > height - y
        {
            fail InvalidFormatError{"Panasonic C8 tile row exceeds the Bayer mosaic"}
        }

        var x: u32
        for column in columns
        {
            let index     = first + column
            let tileWidth = cast(u32, Tiff.rd16(widths + index * 2, true))
            if not tileWidth or
               tileWidth & 1 or
               tileWidth > width - x or
               Tiff.rd32(left + index * 4, true) != x or
               Tiff.rd16(heights + index * 2, true) != rowHeight
            {
                fail InvalidFormatError{"Panasonic C8 tile does not match the Bayer grid"}
            }

            let offset = cast(u64, Tiff.rd32(offsets + index * 4, true))
            let bits   = cast(u64, Tiff.rd32(sizes + index * 4, true))
            let length = (bits + 7) / 8
            if offset < fields.reader.headerBytes or bits < 8
            {
                fail InvalidFormatError{"Panasonic C8 tile data range is invalid"}
            }

            discard try fields.reader.checkedRange(offset, length)
            for previous in index
            {
                let tile = tiles[previous]
                let end  = tile.offset + (tile.bits + 7) / 8
                if offset < end and tile.offset < offset + length
                {
                    fail InvalidFormatError{"Panasonic C8 encoded tiles overlap"}
                }
            }

            tiles[index] = {x, y, tileWidth, rowHeight, offset, bits}
            x += tileWidth
        }

        if x != width
        {
            fail InvalidFormatError{"Panasonic C8 tile row does not cover the sensor width"}
        }

        y += rowHeight
    }

    if y != height
    {
        fail InvalidFormatError{"Panasonic C8 tiles do not cover the sensor height"}
    }

    return count
}

internal func loadPanasonicC8Sensor(bytes: const [..] u8, fields: const *DngSensorIfd, orientation: u32, options: DecodeOptions, encodedBytes: *u64? = null, grid: const *PanasonicC8SampleGrid? = null)->PanasonicSensor fail
{
    let width  = try fields.integer(0x0002)
    let height = try fields.integer(0x0003)
    let bits   = try fields.integer(0x000A)
    let cfa    = try fields.integer(0x0009)
    if not width or
       not height or
       width > Swag.S32.Max / 2 or
       height > Swag.S32.Max or
       (width | height) & 1
    {
        fail InvalidFormatError{"Panasonic C8 Bayer geometry is invalid"}
    }

    if bits != 12 or cfa != 1
    {
        fail UnsupportedFormatError{"Panasonic C8 needs the supported 12-bit RGGB profile"}
    }

    let curves = try readPanasonicC8Tag(fields, 0x0039, 26, 6)
    let knots  = try readPanasonicC8Tag(fields, 0x003A, 26, 6)
    for index in 6_u32
    {
        if Tiff.rd32(curves + index * 4, true) & 0x1F or Tiff.rd32(knots + index * 4, true)
        {
            fail UnsupportedFormatError{"Panasonic C8 sensor linearization is unsupported"}
        }
    }

    let maximum = try fields.integer(0x003B)
    if not maximum or maximum > Swag.U16.Max
    {
        fail InvalidFormatError{"Panasonic C8 predictor range is invalid"}
    }

    var seeds: [4] u16
    for index in 4_u32
    {
        let field = try fields.field(0x003C + index)
        if field.kind != 3 or field.count != 1
        {
            fail InvalidFormatError{"Panasonic C8 initial predictors are missing"}
        }

        let seed = try field.readInteger(0)
        if seed > maximum
        {
            fail InvalidFormatError{"Panasonic C8 initial predictor exceeds its range"}
        }

        seeds[index] = cast(u16, seed)
    }

    let prefixes = try readPanasonicC8Tag(fields, 0x0040, 70, 17)
    let implicit = try readPanasonicC8Tag(fields, 0x0041, 36, 17)
    var codes: [17] u32
    for index in 17_u32
    {
        if Tiff.rd16(implicit + index * 2, true)
        {
            fail UnsupportedFormatError{"Panasonic C8 implicit residual bits are unsupported"}
        }

        let length = cast(u32, Tiff.rd16(prefixes + index * 4, true))
        let prefix = cast(u32, Tiff.rd16(prefixes + index * 4 + 2, true))
        codes[index] = (length << 16) | prefix
    }

    var lookup: PanasonicC8Lookup
    try buildPanasonicC8Lookup(&lookup, &codes)

    var tiles: [12] PanasonicC8Tile
    let tileCount = try readPanasonicC8Tiles(fields, tiles, width, height)
    if let encoded = encodedBytes
    {
        encoded[] = 0
        for &tile in tiles[until tileCount]
        {
            encoded[] += (tile.bits + 7) / 8
        }
    }

    let w = cast(s32, width)
    let h = cast(s32, height)
    if not grid
    {
        try options.checkImage(w, h, .Gray16)
    }
    var result = PanasonicSensor{width: w, height: h, bits, orientation: orientation ? orientation : 1, cfa: [0, 1, 1, 2]}
    if options.decodePixels
    {
        var count = cast(u64, width) * height
        if let reduced = grid
        {
            count = cast(u64, reduced.widthOut()) * reduced.heightOut() * 4
            if options.maxDecodedBytes and count > options.maxDecodedBytes / 2
            {
                fail UnsupportedFormatError{"Panasonic reduced mosaic exceeds the decoded byte limit"}
            }
        }
        result.samples.reserve(count)
        result.samples.count = count
        try decodePanasonicC8Tiles(result.samples.toSlice(), bytes, width, height, tiles[until tileCount], &lookup, &seeds, cast(u16, maximum), grid)
    }

    return #move result
}
