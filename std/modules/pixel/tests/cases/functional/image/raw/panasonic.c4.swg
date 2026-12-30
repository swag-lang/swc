#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

#test
{
    // Block 512 straddles the two physical ends of the page.
    const Block:    [16] u8  = [0x00, 0x82, 0x40, 0x07, 0x00, 0x08, 0xEA, 0xC6, 0x08, 0x50, 0x20, 0xE0, 0x1F, 0x00, 0x06, 0x50]
    const Expected: [14] u16 = [1280, 1536, 1279, 1536, 1280, 1536, 1304, 1500, 1312, 1500, 804, 1036, 2084, 1036]
    var strip: [0x4000] u8
    Slice.copy(strip[0x3FF8 until 0x3FF8 + 8], Block[0 until 8])
    Slice.copy(strip[0 until 8], Block[8 until 8 + 8])
    var samples: [14 * 513] u16
    expect Raw.decodePanasonicC4(samples, strip, 14, 513)
    Swag.require(samples[0] == 0)
    Swag.require(Slice.equals(samples[14 * 512 until 14 * 512 + Expected.count], Expected))

    var retained: [513] bool
    retained[512]     = true
    samples[0]        = 12
    samples[14 * 512] = 0x1234
    expect Raw.decodePanasonicC4(samples, strip, 14, 513, retained)
    Swag.require(samples[0] == 0 and samples[14 * 512] == 0x1234)

    requireError(try Raw.decodePanasonicC4(samples, strip[until strip.count - 1], 14, 513), InvalidFormatError)
}
