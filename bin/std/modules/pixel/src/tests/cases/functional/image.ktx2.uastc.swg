#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Returns a one-level KTX2 file of UASTC blocks without supercompression, or with `supercompression`.
func uastcFixture(blocks: [..] const u8, width, height: u32, supercompression: u32 = 0)->ConcatBuffer
{
    const DescriptorSize = 44_u32
    const DataOffset     = 80_u64 + 24 + DescriptorSize
    var result: #returntype
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    for value in [0_u32, 1, width, height, 0, 0, 1, 1, supercompression, 104, DescriptorSize, 0, 0]
    {
        result.addNative(value)
    }

    for value in [0_u64, 0, DataOffset, blocks.count, blocks.count]
    {
        result.addNative(value)
    }

    // A basic data format descriptor with one sample: color model 166 is UASTC.
    for value in [DescriptorSize, 0, 2 | (40 << 16)]
    {
        result.addNative(value)
    }

    result.addBytes([166_u8, 1, 1, 0, 3, 3, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0])
    for value in [0x7F_u32 << 16, 0, 0, 0xFFFFFFFF]
    {
        result.addNative(value)
    }

    result.addBytes(blocks)
    return result
}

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
    for 4
    {
        blocks.addBytes(uastcSolidBlock(10, 200, 30, 128))
    }

    let file  = uastcFixture(nnBytes(blocks.toSlice()), 6, 5)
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
    let invalid = uastcFixture(reserved, 4, 4)
    var error: Swag.Error
    discard catch Image.decode("reserved.ktx2", nnBytes(invalid.toSlice())) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    let solid     = uastcSolidBlock(1, 2, 3, 4)
    let truncated = uastcFixture(solid[until 8], 4, 4)
    error.reset()
    discard catch Image.decode("truncated.ktx2", nnBytes(truncated.toSlice())) into error
    Swag.require(error.value() != null)
}

// BasisLZ supercompression carries ETC1S, which is reported as unsupported rather than as malformed.
#test
{
    let solid = uastcSolidBlock(1, 2, 3, 4)
    let file  = uastcFixture(solid, 4, 4, supercompression: 1)
    var error: Swag.Error
    discard catch Image.decode("etc1s.ktx2", nnBytes(file.toSlice())) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}
