#global private

using Swag, Core, Core.Errors

#test
{
    // Residual width 12 has priority over the longer patterns sharing its prefix.
    let codes: [17] u32 = [0x05001E, 0x05001C, 0x04000C, 0x030004, 0x030002, 0x020000, 0x030003, 0x030005, 0x04000D,
                           0x05001D, 0x06003E, 0x07007E, 0x07007F, 0x0800FE, 0x0800FF, 0x0C0FFE, 0x0C0FFF]
    const Encoded:  [15] u8  = [0xFF, 0xFF, 0x1F, 0xCF, 0x3F, 0x00, 0x1E, 0xD3, 0x74, 0xBC, 0x73, 0x9C, 0xD3, 0x77, 0x1E]
    const Expected: [16] u16 = [65535, 21, 65534, 23, 5, 0, 7, 0, 65535, 19, 65535, 20, 6, 3, 6, 2]
    let seeds:  [4] u16 = [65000, 20, 7, 100]
    var tile = Raw.PanasonicC8Tile{0, 0, 4, 4, 0, 120}
    var lookup: Raw.PanasonicC8Lookup
    expect Raw.buildPanasonicC8Lookup(ref lookup, ref codes)
    var decoded: [16] u16
    expect Raw.decodePanasonicC8Tiles(decoded, Encoded, 4, 4, Swag.makeSlice(ref tile, 1), ref lookup, ref seeds, 65535)
    Swag.require(Memory.compare(decoded.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    tile.bits -= 1
    requireError(try Raw.decodePanasonicC8Tiles(decoded, Encoded, 4, 4, Swag.makeSlice(ref tile, 1), ref lookup, ref seeds, 65535), InvalidFormatError)
    tile.bits += 1
    tile.x    = 2
    requireError(try Raw.decodePanasonicC8Tiles(decoded, Encoded, 4, 4, Swag.makeSlice(ref tile, 1), ref lookup, ref seeds, 65535), InvalidFormatError)
}

#test
{
    // Tiles that meet, or that leave the sensor, are an error of the file, in one task or in several.
    let codes: [17] u32 = [0x05001E, 0x05001C, 0x04000C, 0x030004, 0x030002, 0x020000, 0x030003, 0x030005, 0x04000D,
                           0x05001D, 0x06003E, 0x07007E, 0x07007F, 0x0800FE, 0x0800FF, 0x0C0FFE, 0x0C0FFF]
    let seeds:  [4] u16 = [1, 2, 3, 4]
    var lookup: Raw.PanasonicC8Lookup
    expect Raw.buildPanasonicC8Lookup(ref lookup, ref codes)
    var bytes: [64] u8
    for side in [8_u32, 1024]
    {
        let half = side / 2
        var decoded: Array!{u16}
        decoded.resize(cast(u64, side) * side)
        let meets: [2] Raw.PanasonicC8Tile = [{0, 0, half + 2, side, 0, 512}, {half, 0, half, side, 0, 512}]
        requireError(try Raw.decodePanasonicC8Tiles(decoded.toSlice(), bytes, side, side, meets, ref lookup, ref seeds, 65535), InvalidFormatError)
        let leaves: [2] Raw.PanasonicC8Tile = [{0, 0, half, side, 0, 512}, {half, 2, half, side, 0, 512}]
        requireError(try Raw.decodePanasonicC8Tiles(decoded.toSlice(), bytes, side, side, leaves, ref lookup, ref seeds, 65535), InvalidFormatError)
        let wraps: [2] Raw.PanasonicC8Tile = [{0, 0, half, side, 0, 512}, {0xFFFF_FFFE, 0, half, side, 0, 512}]
        requireError(try Raw.decodePanasonicC8Tiles(decoded.toSlice(), bytes, side, side, wraps, ref lookup, ref seeds, 65535), InvalidFormatError)
        for value in decoded
        {
            Swag.require(value == 0)
        }
    }
}
