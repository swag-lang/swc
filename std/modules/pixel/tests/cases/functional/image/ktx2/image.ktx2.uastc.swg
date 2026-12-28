#global private

using Swag, Core

// Returns the UASTC solid-color block (mode 8, prefix code 0x17 on 5 bits) of `color`.
func uastcSolidBlock(red, green, blue, alpha: u8)->[16] u8
{
    let bits = 0x17_u64 |
               (cast(u64, red) << 5) |
               (cast(u64, green) << 13) |
               (cast(u64, blue) << 21) |
               (cast(u64, alpha) << 29)
    var result: [16] u8
    for i in 8
    {
        result[i] = Math.byteAt(bits, i)
    }

    return result
}

// A crop of a FlightHelmet normal map stored as Zstandard-supercompressed UASTC decodes within
// the encoder's error of the original PNG: above 35 dB of peak signal-to-noise ratio per channel.
#test
{
    let decoded   = expect Image.load(getTestFixturePath("uastc-leather-normal.ktx2"))
    let reference = expect Image.load(getTestFixturePath("uastc-leather-normal-reference.png"))
    Swag.require(decoded.width == 64 and decoded.height == 64 and decoded.pixelFormat == .RGBA8)

    var squared: [3] f64
    for y in 64
    {
        for x in 64
        {
            let actual   = decoded.pixelColor(x, y)
            let expected = reference.pixelColor(x, y)
            let red      = cast(f64, actual.r) - expected.r
            let green    = cast(f64, actual.g) - expected.g
            let blue     = cast(f64, actual.b) - expected.b
            squared[0] += red * red
            squared[1] += green * green
            squared[2] += blue * blue
            Swag.require(actual.a == 255)
        }
    }

    for error in squared
    {
        Swag.require(10 * Math.log10(255.0 * 255.0 * 4096.0 / Math.max(error, 1.0)) > 35)
    }
}

// A solid-color block fills its texels, including the partial blocks of a 6x5 image.
#test
{
    var blocks: ConcatBuffer
    for _ in 4
    {
        blocks.addBytes(uastcSolidBlock(10, 200, 30, 128))
    }

    let file  = uastcPlacementFixture(nnBytes(blocks.toSlice()), 6, 5)
    let image = expect Image.decode("solid.ktx2", nnBytes(file.toSlice()))
    Swag.require(image.width == 6 and image.height == 5)
    for y in 5
    {
        for x in 6
        {
            let color = image.pixelColor(x, y)
            Swag.require(color.r == 10 and color.g == 200 and color.b == 30 and color.a == 128)
        }
    }
}

// A block whose mode is the reserved one, and truncated block data, fail instead of decoding garbage.
#test
{
    var reserved = uastcSolidBlock(0, 0, 0, 0)
    reserved[0] = 0x45     // Mode 19: the 7-bit prefix code reserved for extensions.
    let invalid = uastcPlacementFixture(reserved, 4, 4)
    requireError(try Image.decode("reserved.ktx2", nnBytes(invalid.toSlice())), Errors.InvalidFormatError)

    let solid     = uastcSolidBlock(1, 2, 3, 4)
    let truncated = uastcPlacementFixture(solid[until 8], 4, 4)
    requireError(try Image.decode("truncated.ktx2", nnBytes(truncated.toSlice())))
}

// BasisLZ supercompression carries ETC1S codebooks in global data; a file without them is malformed.
#test
{
    let solid = uastcSolidBlock(1, 2, 3, 4)
    let file  = uastcPlacementFixture(solid, 4, 4, supercompression: 1)
    requireError(try Image.decode("etc1s.ktx2", nnBytes(file.toSlice())), Errors.InvalidFormatError)
}
