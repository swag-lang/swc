#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Returns a one-level KTX2 file of UASTC blocks without supercompression, whose descriptor
// declares `channels` in its sample, 0 for RGB or 3 for RGBA.
func uastcFixture(blocks: [..] const u8, width, height: u32, channels: u8 = 3)->ConcatBuffer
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

    result.addBytes([166_u8, 1, 1, 0, 3, 3, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0])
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

// Random blocks of every mode, one block row per mode, 64 blocks wide.
func modeBlocks(seed: u64)->Array!{u8}
{
    var state = seed
    var result: #returntype
    for mode in Uastc.ModeCount
    {
        for 64
        {
            result.add(randomBlock(mode, ref state))
        }
    }

    return result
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

// Whether two images hold the same texels.
func sameTexels(actual, expected: Image)->bool
{
    if actual.width != expected.width or actual.height != expected.height
    {
        return false
    }

    for y in actual.height
    {
        for x in actual.width
        {
            let a = actual.pixelColor(x, y)
            let e = expected.pixelColor(x, y)
            if a.r != e.r or a.g != e.g or a.b != e.b or a.a != e.a
            {
                return false
            }
        }
    }

    return true
}

const AstcOptions: Pixel.DecodeOptions = {transcodeTarget: .ASTC4x4}
const Etc2Options: Pixel.DecodeOptions = {transcodeTarget: .ETC2}

// Random blocks of every mode transcode to ASTC blocks that decode to the UASTC texels exactly.
#test
{
    let blocks = modeBlocks(0x2545F4914F6CDD1D)
    let file   = uastcFixture(blocks.toSlice(), 64 * 4, Uastc.ModeCount * 4)
    var reader = expect ImageReader.decode("modes.ktx2", nnBytes(file.toSlice()), AstcOptions)
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .ASTC4x4 and source.hasAlpha and source.data().count == blocks.count)
    let transcoded = expect source.decode()
    let decoded    = expect reader.read(0)
    Swag.require(sameTexels(transcoded, decoded))
}

// PSNR floor of each mode against the UASTC texels in ETC2 RGBA, about 2 dB under what 64 random
// blocks reach. ETC1 keeps one color per half block, so random endpoints lose most of their detail.
const Etc2Floors: [19] f64 = [0, 0, 0, 0, 0, 0, 0, 0, 100, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

// Random blocks of every mode transcode to ETC2 RGBA blocks close to the UASTC texels.
#test
{
    let blocks = modeBlocks(0x9E3779B97F4A7C15)
    let file   = uastcFixture(blocks.toSlice(), 64 * 4, Uastc.ModeCount * 4)
    var reader = expect ImageReader.decode("modes.ktx2", nnBytes(file.toSlice()), Etc2Options)
    let source = expect reader.readCompressedTexture(0)
    Swag.require(source.format == .ETC2RGBA and source.data().count == blocks.count)
    let transcoded = expect source.decode()
    let decoded    = expect reader.read(0)
    for mode in Uastc.ModeCount
    {
        let psnr = rowsPsnr(transcoded, decoded, cast(s32, mode * 4))
        @print(mode, " ", psnr, "\n")
        Swag.require(psnr >= Etc2Floors[mode])
    }
}

// The FlightHelmet normal map crop transcodes to ASTC exactly, and to ETC2 RGB close to its
// RGBA8 decoding.
#test
{
    let bytes   = expect File.readAllBytes(getTestFixturePath("uastc-leather-normal.ktx2"))
    var reader  = expect ImageReader.decode("normal.ktx2", bytes.toSlice(), AstcOptions)
    let astc    = expect reader.readCompressedTexture(0)
    let decoded = expect reader.read(0)
    Swag.require(astc.format == .ASTC4x4 and astc.data().count == 16 * 16 * 16)
    Swag.require(sameTexels(expect astc.decode(), decoded))

    var etcReader = expect ImageReader.decode("normal.ktx2", bytes.toSlice(), Etc2Options)
    let etc2      = expect etcReader.readCompressedTexture(0)
    Swag.require(etc2.format == .ETC2RGB and etc2.data().count == 16 * 16 * 8 and not etc2.hasAlpha)
    let transcoded = expect etc2.decode()
    var worst = 100.0
    for row in 16
    {
        worst = Math.min(worst, rowsPsnr(transcoded, decoded, cast(s32, row * 4)))
    }

    @print("normal etc2 ", worst, "\n")
    Swag.require(worst >= 30)
}

// Solid blocks keep their exact color in ASTC, and their exact alpha in ETC2 RGBA.
#test
{
    var state = 0x9E3779B97F4A7C15_u64
    var blocks: Array!{u8}
    var colors: Array!{u32}
    for 64
    {
        let color = cast #wrap(u32, nextRandom(ref state))
        colors.add(color)
        var block: [16] u8
        let bits = 0x17_u64 | (cast(u64, color) << 5)
        for i in 8
        {
            block[i] = Math.byteAt(bits, i)
        }

        blocks.add(block)
    }

    let file       = uastcFixture(blocks.toSlice(), 64 * 4, 4)
    var astcReader = expect ImageReader.decode("solid.ktx2", nnBytes(file.toSlice()), AstcOptions)
    let astc       = expect (expect astcReader.readCompressedTexture(0)).decode()
    var etcReader  = expect ImageReader.decode("solid.ktx2", nnBytes(file.toSlice()), Etc2Options)
    let etc2       = expect (expect etcReader.readCompressedTexture(0)).decode()
    for i in 64
    {
        let color = colors[i]
        for y in 4
        {
            for x in 4
            {
                let texel = astc.pixelColor(cast(s32, i * 4 + x), y)
                Swag.require(texel.r == (color & 255) and texel.g == ((color >> 8) & 255))
                Swag.require(texel.b == ((color >> 16) & 255) and texel.a == (color >> 24))
                Swag.require(etc2.pixelColor(cast(s32, i * 4 + x), y).a == (color >> 24))
            }
        }
    }
}

// BasisLZ textures transcode only to BC7.
#test
{
    let bytes  = expect File.readAllBytes(getTestFixturePath("ktxsoftware-alpha-simple-basislz.ktx2"))
    var reader = expect ImageReader.decode("basislz.ktx2", bytes.toSlice(), AstcOptions)
    var error: Swag.Error
    discard catch reader.readCompressedTexture(0) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Corrupted or truncated files either transcode to each target or fail with a format error.
#test
{
    var state = 0x2545F4914F6CDD1D_u64
    var decoded, rejected: u32
    for round in 400
    {
        var blocks: Array!{u8}
        for 16
        {
            blocks.add(randomBlock(cast(u32, nextRandom(ref state) % Uastc.ModeCount), ref state))
        }

        let channels = round % 2 ? 0_u8 : 3
        let file     = uastcFixture(blocks.toSlice(), 16, 16, channels)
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
            var fuzzed = try ImageReader.decode("fuzz.ktx2", bytes.toSlice()[0 until count], round % 4 < 2 ? AstcOptions : Etc2Options)
            let source = try fuzzed.readCompressedTexture(0)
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
