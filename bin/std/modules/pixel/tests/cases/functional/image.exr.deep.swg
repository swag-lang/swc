#global private

using Swag, Core, Core.Errors

// libOpenEXR wrote the fixtures of this file with the sample counts and values of these functions.
func deepCount(x, y: u64, seed: u32)->u64
{
    var hash = cast #wrap(u32, x * 73856093) ^
               cast #wrap(u32, y * 19349663) ^
               cast #wrap(u32, cast(u64, seed) * 83492791)
    hash ^= hash >> 13
    hash = cast #wrap(u32, cast(u64, hash) * 0x5BD1_E995)
    hash ^= hash >> 15
    if hash % 7 == 0
    {
        return 0
    }

    return hash % 4 + (y % 5 == 4 ? 0 : 1)
}

func deepValue(name: string, x, y, sample, channel: u64)->f32
{
    let near = 1 + cast(f32, sample) * 2 + cast(f32, (x * 3 + y) % 8) * 0.25
    switch name
    {
    case "Z":     return near
    case "ZBack": return near + 0.5
    case "A":     return 0.25 + cast(f32, (x + sample) % 3) * 0.25
    default:      return cast(f32, (x + 2 * y + sample * 5 + channel * 3) % 32) * 0.03125
    }
}

func assertDeepSamples(samples: Exr.DeepSamples, names: [..] const string, first: u64, left, top: u64, seed: u32)
{
    let width = cast(u64, samples.width)
    Swag.require(samples.channels.count == names.count)
    Swag.require(samples.offsets.count == width * cast(u64, samples.height) + 1 and samples.offsets[0] == 0)
    for row in cast(u64, samples.height)
    {
        for column in width
        {
            let x     = left + column
            let y     = top + row
            let start = samples.offsets[row * width + column]
            let count = samples.offsets[row * width + column + 1] - start
            Swag.require(count == deepCount(x, y, seed))
            for sample in count
            {
                for name, index in names
                {
                    let channel  = ref samples.channels[index]
                    let expected = deepValue(name, x, y, sample, first + index)
                    switch channel.sampleType
                    {
                    case .Half:  Swag.require(halfToFloat(channel.halves()[start + sample]) == expected)
                    case .Float: Swag.require(channel.floats()[start + sample] == expected)
                    case .Uint:  Swag.require(channel.integers()[start + sample] == x * 1000 + y * 7 + sample)
                    }
                }
            }
        }
    }
}

// Typed reads return every sample of the requested pixels, and flat reads refuse the part.
#test
{
    const Names: [7] string = ["R", "G", "B", "A", "Z", "ZBack", "id"]
    let reader = expect Exr.ChannelReader.load(getTestFixturePath("exr-deep-scanlines.exr"))
    Swag.require(reader.parts.count == 1 and reader.parts[0].deep and reader.parts[0].channels.count == 7)
    assertDeepSamples(expect reader.readDeep(0, Names), Names, 0, 0, 0, 1)

    // The data window starts at (-3, 5).
    let region: Exr.Window = {2, 9, 20, 26}
    let part = expect reader.readDeep(0, Names, 0, ref region)
    Swag.require(part.width == 19 and part.height == 18)
    assertDeepSamples(part, Names, 0, 5, 4, 1)

    // An empty selection still returns the counts.
    let counts = expect reader.readDeep(0, [])
    Swag.require(counts.channels.isEmpty() and counts.offsets[29 * 23] > 600)

    var outcome: Swag.Error
    discard catch reader.read(0, Names) into outcome
    Swag.require(outcome.value() is BadParameterError)
    let flat = expect Exr.ChannelReader.load(getTestFixturePath("exr-layers-piz.exr"))
    discard catch flat.readDeep(0, ["Z"]) into outcome
    Swag.require(outcome.value() is BadParameterError)

    // The byte limit applies to the selection before its allocation.
    let bytes  = expect File.readAllBytes(getTestFixturePath("exr-deep-scanlines.exr"))
    let strict = expect Exr.ChannelReader.decode(bytes.toSlice(), {maxDecodedBytes: 12000})
    discard catch strict.readDeep(0, Names) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

// Deep tiles keep their own counts at every ripmap level, including clipped tiles.
#test
{
    const Names: [7] string = ["R", "G", "B", "Z", "light.R", "light.G", "light.B"]
    let reader = expect Exr.ChannelReader.load(getTestFixturePath("exr-deep-ripmap.exr"))
    let part   = ref reader.parts[0]
    Swag.require(part.deep and part.levels.count == 25)
    for level, index in part.levels
    {
        assertDeepSamples(expect reader.readDeep(0, Names, cast(u32, index)), Names, 0, 0, 0, 1 + level.x + level.y * 7)
    }
}

// Images composite the samples of each pixel from the nearest one. Other channels show the nearest value.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("exr-deep-scanlines.exr"))
    Swag.require(reader.info.frames.count == 4 and reader.info.frames[0].pixelFormat == .RGBAF16)
    let color = expect reader.read(0)
    assertImage(color, 29, 23, .RGBAF16)
    let colors = cast([*] const u16, color.pixels.storage())
    var depth: Image
    for index in 1_u32 until 4
    {
        if reader.info.frames[index].name == "Z"
        {
            depth = expect reader.read(index)
        }
    }

    assertImage(depth, 29, 23, .GrayF32)
    let depths = cast([*] const f32, depth.pixels.storage())
    const Components: [4] string = ["R", "G", "B", "A"]
    for y in 23_u64
    {
        for x in 29_u64
        {
            let pixel = (22 - y) * 29 + x
            let count = deepCount(x, y, 1)
            var opacity:  f32
            var expected: [4] f32
            for sample in count
            {
                let visible = 1 - opacity
                for name, index in Components
                {
                    expected[index] += visible * deepValue(name, x, y, sample, index)
                }

                opacity = expected[3]
            }

            for value, index in expected
            {
                Swag.require(Math.abs(halfToFloat(colors[pixel * 4 + index]) - value) <= 0.0005)
            }

            Swag.require(depths[pixel] == (count ? deepValue("Z", x, y, 0, 0) : 0))
        }
    }

    // Without opacity, the nearest sample hides the others.
    let opaque = expect Image.load(getTestFixturePath("exr-deep-ripmap.exr"))
    assertImage(opaque, 29, 23, .RGBF32)
    let nearest = cast([*] const f32, opaque.pixels.storage())
    Swag.require(nearest[2] == (deepCount(0, 22, 1) ? deepValue("B", 0, 22, 0, 2) : 0))
}

// Damaged counts, sizes and streams are refused.
#test
{
    let bytes  = expect File.readAllBytes(getTestFixturePath("exr-deep-scanlines.exr"))
    var offset = 8_u64
    var part   = expect Exr.Part.parse(bytes.toSlice(), ref offset, false, false, {})
    discard expect part.readChunkTable(bytes.count, offset)
    let chunk = Math.readLittleEndian!{u64}(bytes.storage() + part.tableOffset)

    // Fields: row, table size, packed size, unpacked size, then the table itself.
    const Edits: [5] u64 = [0, 6, 14, 20, 30]
    for edit in Edits
    {
        var damaged = bytes
        damaged[chunk + edit] ^= 0x41
        var outcome: Swag.Error
        discard catch Image.decode("damaged.exr", damaged.toSlice()) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }
}
