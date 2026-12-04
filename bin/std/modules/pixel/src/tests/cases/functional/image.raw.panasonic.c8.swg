#global if #command == Swag.CompilerCommand.Test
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
    expect Raw.buildPanasonicC8Lookup(&lookup, &codes)
    var decoded: [16] u16
    expect Raw.decodePanasonicC8Tile(decoded, Encoded, 4, 4, &tile, &lookup, &seeds, 65535)
    Swag.require(Memory.compare(decoded.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    var error: Swag.Error
    tile.bits -= 1
    discard catch Raw.decodePanasonicC8Tile(decoded, Encoded, 4, 4, &tile, &lookup, &seeds, 65535) as error
    Swag.require(error.value() is InvalidFormatError)
    tile.bits += 1
    tile.x    = 2
    discard catch Raw.decodePanasonicC8Tile(decoded, Encoded, 4, 4, &tile, &lookup, &seeds, 65535) as error
    Swag.require(error.value() is InvalidFormatError)
    var skips: Raw.PanasonicC8SkipLookup
    Raw.buildPanasonicC8SkipLookup(&skips, &lookup)
    tile.x = 0
    var compact: [4] u16
    let grid = Raw.PanasonicC8SampleGrid{0, 0, 2, 2, 2}
    expect Raw.samplePanasonicC8Tile(compact, Encoded, 4, 4, &tile, &lookup, &seeds, 65535, &grid, &skips)
    Swag.require(compact == [65535_u16, 20, 6, 2])
    let early = Raw.PanasonicC8SampleGrid{0, 0, 1, 1, 2}
    expect Raw.samplePanasonicC8Tile(compact, Encoded, 4, 4, &tile, &lookup, &seeds, 65535, &early, &skips)
    Swag.require(compact == [65535_u16, 21, 5, 0])
    tile.bits -= 1
    discard catch Raw.samplePanasonicC8Tile(compact, Encoded, 4, 4, &tile, &lookup, &seeds, 65535, &early, &skips) as error
    Swag.require(error.value() is InvalidFormatError)
}
