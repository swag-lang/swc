#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Returns a one-level KTX2 file of UASTC blocks without supercompression, whose descriptor
// declares `channels` in its sample, 0 for RGB or 3 for RGBA, and `transfer`, 1 for linear or 2
// for sRGB.
func uastcBc7Fixture(blocks: [..] const u8, width, height: u32, channels: u8 = 3, transfer: u8 = 1)->ConcatBuffer
{
    const DescriptorSize = 44_u32
    const DataOffset     = 80_u64 + 24 + DescriptorSize
    var result: #returntype
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    for value in [0_u32, 1, width, height, 0, 0, 1, 1, 0, 104, DescriptorSize, 0, 0]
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

    result.addBytes([166_u8, 1, transfer, 0, 3, 3, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0])
    result.addBytes([0_u8, 0, 127, channels])
    for value in [0_u32, 0, 0xFFFFFFFF]
    {
        result.addNative(value)
    }

    result.addBytes(blocks)
    result.makeLinear()
    return result
}

func nextRandom(state: *u64)->u64
{
    var x = deref state
    x ^= x << 13
    x ^= x >> 7
    x ^= x << 17
    deref state = x
    return x
}

// Returns a random valid UASTC block of `mode`: its prefix code, then random fields.
func randomBlock(mode: u32, state: *u64)->[16] u8
{
    var code = 0_u8
    for i in 128 where Uastc.HuffModes[i] == mode
    {
        code = cast(u8, i)
        break
    }

    while true
    {
        var block: [16] u8
        let low  = nextRandom(state)
        let high = nextRandom(state)
        for i in 8
        {
            block[i]     = Math.byteAt(low, i)
            block[i + 8] = Math.byteAt(high, i)
        }

        block[0] = (block[0] & 0x80) | code
        if Uastc.isValidBlock(block.buffer)
        {
            return block
        }
    }

    unreachable
}

// Peak signal-to-noise ratio, over RGBA, of the texels of rows `firstY` to `firstY + 3`.
func rowsPsnr(actual, expected: Image, firstY: s32)->f64
{
    var squared: f64
    for y in firstY until firstY + 4
    {
        for x in actual.width
        {
            let a = actual.pixelColor(x, y)
            let e = expected.pixelColor(x, y)
            let channels: [4] f64 = [cast(f64, a.r) - e.r, cast(f64, a.g) - e.g, cast(f64, a.b) - e.b, cast(f64, a.a) - e.a]
            for c in channels
            {
                squared += c * c
            }
        }
    }

    let samples = cast(f64, actual.width) * 16.0
    return squared ? 10.0 * Math.log10(255.0 * 255.0 * samples / squared) : 100.0
}

// PSNR floor of each mode against the UASTC texels, about 2 dB under what 64 random blocks reach.
// Modes 3 and 7 lose endpoint precision to BC7 mode 2, and mode 18 halves its 5-bit weights.
const ModeFloors: [19] f64 = [44, 53, 48, 42, 52, 45, 53, 40, 100, 41, 43, 51, 44, 50, 50, 43, 43, 51, 40]

// Random blocks of every mode, one block row per mode, transcode to BC7 blocks that decode close
// to the UASTC texels.
#test
{
    const Columns = 64_u32
    var state = 0x2545F4914F6CDD1D_u64
    var blocks: Array!{u8}
    for mode in Uastc.ModeCount
    {
        for Columns
        {
            blocks.add(randomBlock(mode, ref state))
        }
    }

    let file   = uastcBc7Fixture(blocks.toSlice(), Columns * 4, Uastc.ModeCount * 4)
    var reader = expect ImageReader.decode("modes.ktx2", nnBytes(file.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC7 and source.hasAlpha and not source.isSrgb)
    let transcoded = expect source.decode()
    let decoded    = expect reader.read(0)
    for mode in Uastc.ModeCount
    {
        Swag.require(rowsPsnr(transcoded, decoded, cast(s32, mode * 4)) >= ModeFloors[mode])
    }
}

// The FlightHelmet normal map crop transcodes to BC7 close to its RGBA8 decoding.
#test
{
    let bytes  = expect File.readAllBytes(getTestFixturePath("uastc-leather-normal.ktx2"))
    var reader = expect ImageReader.decode("normal.ktx2", bytes.toSlice())
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .BC7 and source.width == 64 and source.height == 64)
    Swag.require(source.data().count == 16 * 16 * 16)
    let transcoded = expect source.decode()
    let decoded    = expect reader.read(0)
    var worst      = 100.0
    for row in 16
    {
        worst = Math.min(worst, rowsPsnr(transcoded, decoded, cast(s32, row * 4)))
    }

    Swag.require(worst >= 50 and not source.isSrgb and not source.hasAlpha)
}

// Solid blocks keep their exact color, whichever of BC7 modes 5 and 6 they take.
#test
{
    var state = 0x9E3779B97F4A7C15_u64
    var blocks: Array!{u8}
    var colors: Array!{u32}
    for 64
    {
        let color = cast #wrap (u32, nextRandom(ref state))
        colors.add(color)
        var block: [16] u8
        let bits = 0x17_u64 | (cast(u64, color) << 5)
        for i in 8
        {
            block[i] = Math.byteAt(bits, i)
        }

        blocks.add(block)
    }

    let file       = uastcBc7Fixture(blocks.toSlice(), 64 * 4, 4)
    var reader     = expect ImageReader.decode("solid.ktx2", nnBytes(file.toSlice()))
    let source     = expect reader.readCompressedTexture(0)
    let transcoded = expect source.decode()
    for i in 64
    {
        let color = colors[i]
        for y in 4
        {
            for x in 4
            {
                let texel = transcoded.pixelColor(cast(s32, i * 4 + x), y)
                Swag.require(texel.r == (color & 255) and texel.g == ((color >> 8) & 255))
                Swag.require(texel.b == ((color >> 16) & 255) and texel.a == (color >> 24))
            }
        }
    }
}

// An RGB descriptor marks the transcoded texture opaque, an sRGB transfer function marks it sRGB.
#test
{
    var state  = 7_u64
    let block  = randomBlock(0, ref state)
    let file   = uastcBc7Fixture(block, 4, 4, channels: 0, transfer: 2)
    var reader = expect ImageReader.decode("srgb.ktx2", nnBytes(file.toSlice()))
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.isSrgb and not source.hasAlpha and source.data().count == 16)
}

// A block whose mode is reserved fails instead of transcoding, and corrupted or truncated files
// either transcode or fail with a format error.
#test
{
    var state    = 0x2545F4914F6CDD1D_u64
    var reserved = randomBlock(1, ref state)
    reserved[0] = 0x45
    let invalid = uastcBc7Fixture(reserved, 4, 4)
    var reader  = expect ImageReader.decode("reserved.ktx2", nnBytes(invalid.toSlice()))
    var error: Swag.Error
    discard catch reader.readCompressedTexture(0) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    var decoded, rejected: u32
    for 300
    {
        var blocks: Array!{u8}
        for 16
        {
            blocks.add(randomBlock(cast(u32, nextRandom(ref state) % Uastc.ModeCount), ref state))
        }

        let file = uastcBc7Fixture(blocks.toSlice(), 16, 16)
        var bytes: Array!{u8}
        bytes.add(nnBytes(file.toSlice()))
        for 1 + nextRandom(ref state) % 4
        {
            bytes[nextRandom(ref state) % bytes.count] ^= cast(u8, 1 + nextRandom(ref state) % 255)
        }

        var count = bytes.count
        if nextRandom(ref state) % 4 == 0
        {
            count = nextRandom(ref state) % bytes.count
        }

        var failure: Swag.Error
        catch
        {
            var fuzzed = try ImageReader.decode("fuzz.ktx2", bytes.toSlice()[0 until count])
            let source = try fuzzed.readCompressedTexture(0)
            Swag.require(source.data().count == 16 * 16)
            discard try source.decode()
        } into failure

        if let value = failure.value()
        {
            Swag.require(value is Errors.InvalidFormatError or value is Errors.UnsupportedFormatError)
            rejected += 1
        }
        else
        {
            decoded += 1
        }
    }

    Swag.require(decoded > 0 and rejected > 0)
}
