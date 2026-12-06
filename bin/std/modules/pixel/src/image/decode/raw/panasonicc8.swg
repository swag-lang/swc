//! Format: Panasonic RW2 raw format 8.
//! Role: Decodes tiled Bayer cells with an explicit Huffman table and identity linearization.

#global namespace Raw

using Swag, Core, Core.Errors

private const C8Lookahead = 12_u32
private const C8Complete  = 32_u32
internal alias PanasonicC8Lookup = [1 << C8Lookahead] u32

#[Swag.Inline]
private func reverseC8Bits(value, width: u32)->u32
{
    const Pairs  = 0x5555_5555_u32
    const Quads  = 0x3333_3333_u32
    const Halves = 0x0F0F_0F0F_u32
    let pairs  = ((value >> 1) & Pairs) | ((value & Pairs) << 1)
    let quads  = ((pairs >> 2) & Quads) | ((pairs & Quads) << 2)
    let halves = ((quads >> 4) & Halves) | ((quads & Halves) << 4)
    return Math.byteSwap(halves) >> (32 - width)
}

#[Swag.Inline]
private func panasonicC8Delta(value, width: u32)->s32
{
    if not width
    {
        return 0
    }

    let bias = value < 1_u32 << (width - 1) ? (1_u32 << width) - 1 : 0_u32
    return cast(s32, value) - cast(s32, bias)
}

// The metadata indexes its explicit codewords by the residual bit width.
internal func buildPanasonicC8Lookup(table: *PanasonicC8Lookup, codes: *const ([17] u32)) fail
{
    for precision in 17_u32
    {
        let entry = (deref codes)[precision]
        let width = entry >> 16
        let code  = entry & 0xFFFF
        if not width or width > C8Lookahead or code >= 1_u32 << width
        {
            fail UnsupportedFormatError{"Panasonic C8 prefix is outside the supported code width"}
        }

        let following = C8Lookahead - width
        let first     = code << following
        for suffix in 1_u32 << following
        {
            // Some tables include longer alternatives to an earlier prefix.
            // Keep the first matching pattern in the stored table order.
            // Index by the order in which the encoded low bits enter the reservoir.
            let prefix = reverseC8Bits(first + suffix, C8Lookahead)
            if (deref table)[prefix]
            {
                continue
            }

            if precision <= following
            {
                let residual = panasonicC8Delta(suffix >> (following - precision), precision)
                (deref table)[prefix] = (cast(u32, residual & 0xFFFF_s32) << 16) | C8Complete | (width + precision)
            }
            else
            {
                (deref table)[prefix] = (precision << 8) | width
            }
        }
    }
}

private struct PanasonicC8Bits
{
    bytes:     [..] const u8
    tail:      u32
    position:  u64
    reservoir: u64
    count:     u32
}

private impl PanasonicC8Bits
{
    #[Swag.Inline]
    mtd fill(need: u32)
    {
        if .count >= need
        {
            return
        }

        if .bytes.count - .position >= 8
        {
            let word = Math.littleEndianToNative(cast([*] const u64, .bytes.buffer + .position)[0])
            .reservoir |= (word & 0x0000_FFFF_FFFF_FFFF_u64) << .count
            .count     += 48
            .position  += 6
            return
        }

        while .count < need and .position < .bytes.count
        {
            var value = cast(u64, .bytes[.position])
            .position += 1
            var valid = 8_u32
            if .position == .bytes.count and .tail
            {
                value &= (1_u64 << .tail) - 1
                valid = .tail
            }

            .reservoir |= value << .count
            .count     += valid
        }
    }

    #[Swag.Inline]
    mtd difference(table: *const PanasonicC8Lookup)->s32 fail
    {
        .fill(C8Lookahead)
        let prefix = cast(u32, .reservoir & ((1_u64 << C8Lookahead) - 1))
        let entry  = (deref table)[prefix]
        let width  = entry & 31
        if not width or width > .count
        {
            fail InvalidFormatError{"Panasonic C8 Huffman token is invalid or truncated"}
        }

        .reservoir >>= #wrap width
        .count     -= width
        if entry & C8Complete
        {
            return cast #wrap(s32, entry) >> 16
        }

        let precision = (entry >> 8) & 31
        .fill(precision)
        if precision > .count
        {
            fail InvalidFormatError{"Panasonic C8 residual is truncated"}
        }

        let magnitude = reverseC8Bits(cast(u32, .reservoir & ((1_u64 << precision) - 1)), precision)
        .reservoir >>= #wrap precision
        .count     -= precision
        return panasonicC8Delta(magnitude, precision)
    }
}

internal struct PanasonicC8Tile
{
    x, y, width, height: u32
    offset, bits:        u64
}

private struct PanasonicC8Cell
{
    topLeft, topRight, bottomLeft, bottomRight: s32
}

private impl PanasonicC8Cell
{
    #[Swag.Inline]
    mtd read(input: *PanasonicC8Bits, table: *const PanasonicC8Lookup, maximum: s32) fail
    {
        .topLeft     = Math.clamp(.topLeft + try input.difference(table), 0, maximum)
        .bottomLeft  = Math.clamp(.bottomLeft + try input.difference(table), 0, maximum)
        .topRight    = Math.clamp(.topRight + try input.difference(table), 0, maximum)
        .bottomRight = Math.clamp(.bottomRight + try input.difference(table), 0, maximum)
    }

    #[Swag.Inline]
    mtd const write(top, bottom: [*] u16)
    {
        top[0]    = cast(u16, .topLeft)
        top[1]    = cast(u16, .topRight)
        bottom[0] = cast(u16, .bottomLeft)
        bottom[1] = cast(u16, .bottomRight)
    }
}

internal func decodePanasonicC8Tile(output: [..] u16, bytes: [..] const u8, imageWidth, imageHeight: u32, tile: *const PanasonicC8Tile, table: *const PanasonicC8Lookup, seeds: *const ([4] u16), maximum: u16) fail
{
    let byteCount = tile.bits / 8 + (tile.bits & 7 ? 1_u64 : 0_u64)
    if not tile.width or
       not tile.height or
       (tile.width | tile.height | tile.x | tile.y) & 1 or
       tile.x > imageWidth or
       tile.y > imageHeight or
       tile.width > imageWidth - tile.x or
       tile.height > imageHeight - tile.y or
       output.count != cast(u64, imageWidth) * imageHeight or
       tile.bits < 8 or
       tile.offset > bytes.count or
       byteCount > bytes.count - tile.offset
    {
        fail InvalidFormatError{"Panasonic C8 tile exceeds its sensor or encoded data"}
    }

    let end     = tile.offset + byteCount
    var entropy = PanasonicC8Bits{bytes: bytes[tile.offset until end], tail: cast(u32, tile.bits & 7)}
    var start   = PanasonicC8Cell{cast(s32, (deref seeds)[0]), cast(s32, (deref seeds)[1]), cast(s32, (deref seeds)[2]), cast(s32, (deref seeds)[3])}
    for row in tile.height / 2
    {
        if Swag.isCancelled()
        {
            fail PanasonicDecodeCancelledError{"Panasonic sensor decoding was cancelled"}
        }

        let top    = output.buffer + (cast(u64, tile.y) + row * 2) * imageWidth + tile.x
        let bottom = top + imageWidth
        var cell   = start
        try cell.read(ref entropy, table, maximum)
        cell.write(top, bottom)
        start = cell
        for column in 1_u32 until tile.width / 2
        {
            try cell.read(ref entropy, table, maximum)
            cell.write(top + column * 2, bottom + column * 2)
        }
    }
}

private struct PanasonicC8Work
{
    output:        [..] u16
    bytes:         [..] const u8
    width, height: u32
    tiles:         [..] const PanasonicC8Tile
    table:         *const PanasonicC8Lookup
    seeds:         *const ([4] u16)
    maximum:       u16
}

internal func decodePanasonicC8Tiles(output: [..] u16, bytes: [..] const u8, width, height: u32, tiles: [..] const PanasonicC8Tile, table: *const PanasonicC8Lookup, seeds: *const ([4] u16), maximum: u16) fail
{
    const MaxTiles = 12_u32
    if tiles.count > MaxTiles
    {
        fail InvalidFormatError{"Panasonic C8 has too many encoded tiles"}
    }

    if tiles.count > 1 and cast(u64, width) * height >= 1_000_000 and Swag.workerCount() > 1
    {
        // Metadata validation makes the destination rectangle of each tile disjoint.
        var work = PanasonicC8Work{output, bytes, width, height, tiles, table, seeds, maximum}
        var errors: [MaxTiles] Swag.Error
        parallel for |ref work, ref errors| index in tiles.count
        {
            catch decodePanasonicC8Tile(work.output, work.bytes, work.width, work.height, ref work.tiles[index], work.table, work.seeds, work.maximum) as e
            {
                errors[index].capture(e)
            }
        }

        for index in tiles.count
        {
            try errors[index].raise()
        }
    }
    else
    {
        for ref tile in tiles
        {
            try decodePanasonicC8Tile(output, bytes, width, height, tile, table, seeds, maximum)
        }
    }
}
