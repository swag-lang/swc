#global private

using Swag, Core, Core.Errors

// libOpenEXR wrote the fixtures of this file. Every channel holds simple functions of the sample
// position and of a seed: the channel's rank, plus an offset for each lower level.
func exrPattern(x, y: u64, xStep, yStep: u32, seed: u64)->f32
{
    return cast(f32, x * xStep % 64 + 2 * y * yStep + seed * 8) * 0.25
}

func assertPatternSamples(samples: Exr.Samples, channel: Exr.ChannelInfo, left, top, seed: u64, tolerance = 0.0)
{
    let halves   = samples.halves()
    let floats   = samples.floats()
    let integers = samples.integers()
    let count    = cast(u64, samples.width) * cast(u64, samples.height)
    Swag.require(halves.count + floats.count + integers.count == count)
    for row in cast(u64, samples.height)
    {
        for column in cast(u64, samples.width)
        {
            let x     = left + column
            let y     = top + row
            let index = row * cast(u64, samples.width) + column
            let value = exrPattern(x, y, channel.xSampling, channel.ySampling, seed)
            switch samples.sampleType
            {
            case .Half:  Swag.require(Math.abs(halfToFloat(halves[index]) - value) <= tolerance)
            case .Float: Swag.require(floats[index] == value * 1000 + cast(f32, seed))
            case .Uint:  Swag.require(integers[index] == x / 5 * 1000003 + y / 3 * 77 + seed)
            }
        }
    }
}

// Each layer is one image, and channels without color stay available under their own name.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("exr-layers-piz.exr"))
    const Names:   [5] string      = ["", "light", "light.key", "Z", "id"]
    const Formats: [5] PixelFormat = [.RGBAF16, .RGBF16, .RGBF32, .GrayF32, .GrayF32]
    Swag.require(reader.info.frames.count == Names.count and reader.info.representativeIndex == 0)
    for ref frame, index in reader.info.frames
    {
        Swag.require(frame.name == Names[index] and frame.pixelFormat == Formats[index])
        Swag.require(frame.kind == (index ? ImageFrameKind.Layer : ImageFrameKind.Still) and frame.layer == index)
        Swag.require(frame.width == 37 and frame.height == 41 and frame.x == -4 and frame.y == 9)
        let image = expect reader.read(cast(u32, index))
        assertImage(image, 37, 41, Formats[index])
    }

    // The bottom row comes first. Integer identifiers become floating-point values.
    let light  = expect reader.read(1)
    let key    = expect reader.read(2)
    let object = expect reader.read(4)
    let halves = cast([*] const u16, light.pixels.storage())
    let floats = cast([*] const f32, key.pixels.storage())
    let shades = cast([*] const f32, object.pixels.storage())
    for x in 37_u64
    {
        for component in 3_u64
        {
            Swag.require(halfToFloat(halves[x * 3 + component]) == exrPattern(x, 40, 1, 1, 7 + component))
        }

        Swag.require(floats[x * 3] == exrPattern(x, 40, 1, 1, 10) * 1000 + 10)
        Swag.require(floats[x * 3 + 2] == exrPattern(x, 40, 1, 1, 12))
        Swag.require(shades[x] == cast(f32, x / 5 * 1000003 + 40 / 3 * 77 + 6))
    }
}

// Every block method keeps integer channels and the reduced grid of subsampled channels.
#test
{
    const Names: [4] string = ["exr-subsampled-zip", "exr-subsampled-pxr24", "exr-subsampled-b44", "exr-subsampled-dwaa"]
    for name, method in Names
    {
        let path   = getTestFixturePath(Format.toString("%.exr", name))
        let reader = expect Exr.ChannelReader.load(path)
        let part   = ref reader.parts[0]
        Swag.require(reader.parts.count == 1 and part.channels.count == 4 and part.levels.count == 1)

        // File order is alphabetical, while the fixture seeds follow the declaration order.
        const Channels: [4] string = ["Y", "half", "wide", "id"]
        let samples = expect reader.read(0, Channels)
        for channelName, rank in Channels
        {
            for ref channel in part.channels where channel.name == channelName
            {
                Swag.require(samples[rank].width == 30 / cast(s32, channel.xSampling))
                Swag.require(samples[rank].height == 36 / cast(s32, channel.ySampling))
                Swag.require(samples[rank].sampleType == channel.sampleType)

                // B44 and DWA quantize half samples. PXR24 rounds FLOAT to 24 bits, which these keep.
                assertPatternSamples(samples[rank], channel, 0, 0, rank + 1, method >= 2 ? 1.0 : 0.0)
            }
        }

        // The same channels as images, each with its own dimensions.
        var images = expect ImageReader.load(path)
        Swag.require(images.info.frames.count == 4 and images.info.frames[0].name.count == 0)
        for ref frame, index in images.info.frames
        {
            let image = expect images.read(cast(u32, index))
            assertImage(image, frame.width, frame.height, frame.pixelFormat)
        }
    }
}

// Mipmap and ripmap levels are separate images and separately addressed sample arrays.
#test
{
    var pyramid = expect ImageReader.load(getTestFixturePath("exr-mipmap-zip.exr"))
    Swag.require(pyramid.info.frames.count == 14)
    const Widths:  [7] s32 = [45, 23, 12, 6, 3, 2, 1]
    const Heights: [7] s32 = [21, 11, 6, 3, 2, 1, 1]
    for level in 7_u32
    {
        for group in 2_u32
        {
            let frame = ref pyramid.info.frames[group * 7 + level]
            Swag.require(frame.kind == .Texture and frame.level == level and frame.layer == group)
            Swag.require(frame.width == Widths[level] and frame.height == Heights[level])
            let image = expect pyramid.read(group * 7 + level)
            assertImage(image, Widths[level], Heights[level], group ? .GrayF32 : .RGBF16)
        }
    }

    let ripmap = expect Exr.ChannelReader.load(getTestFixturePath("exr-ripmap-piz.exr"))
    let part   = ref ripmap.parts[0]
    const Luminance: [1] string = ["Y"]
    Swag.require(part.levels.count == 16)
    for level, index in part.levels
    {
        Swag.require(level.x == index % 4 and level.y == index / 4)
        Swag.require(level.width == Math.max(13 >> level.x, 1) and level.height == Math.max(9 >> level.y, 1))
        let samples = expect ripmap.read(0, Luminance, cast(u32, index))
        assertPatternSamples(samples[0], part.channels[0], 0, 0, 1 + level.x * 3 + level.y * 5)
    }
}

// Luminance and half-resolution chroma become the RGB pixels that libOpenEXR reconstructs.
#test
{
    let image     = expect Image.load(getTestFixturePath("exr-chroma-zip.exr"))
    let reference = expect Image.load(getTestFixturePath("exr-chroma-zip-reference.exr"))
    assertImage(image, 26, 22, .RGBAF16)
    assertImage(reference, 26, 22, .RGBAF16)
    let actual   = cast([*] const u16, image.pixels.storage())
    let expected = cast([*] const u16, reference.pixels.storage())
    for index in 26_u64 * 22 * 4
    {
        Swag.require(Math.abs(halfToFloat(actual[index]) - halfToFloat(expected[index])) <= 0.002)
    }
}

// Regions use data-window coordinates, and a request that names nothing stored is refused.
#test
{
    let reader = expect Exr.ChannelReader.load(getTestFixturePath("exr-layers-piz.exr"))
    let origin = reader.parts[0].windows.data
    Swag.require(origin.xMin == -4 and origin.yMin == 9)
    const Channels: [3] string = ["id", "light.G", "id"]
    let region: Exr.Window = {3, 20, 17, 44}
    let samples = expect reader.read(0, Channels, 0, ref region)
    Swag.require(samples.count == 3)
    let integer: Exr.ChannelInfo = {"id", .Uint, 1, 1}
    let half:    Exr.ChannelInfo = {"light.G", .Half, 1, 1}
    assertPatternSamples(samples[0], integer, 7, 11, 6)
    assertPatternSamples(samples[1], half, 7, 11, 8)
    assertPatternSamples(samples[2], integer, 7, 11, 6)
    Swag.require(samples[0].width == 15 and samples[0].height == 25)
    Swag.require(samples[0].halves().count == 0 and samples[0].floats().count == 0)

    const Unknown: [1] string = ["light"]
    const Known:   [1] string = ["Z"]
    let outside: Exr.Window = {-5, 9, 0, 9}
    var outcome: Swag.Error
    discard catch reader.read(0, Unknown) into outcome
    Swag.require(outcome.value() is BadParameterError)
    discard catch reader.read(1, Known) into outcome
    Swag.require(outcome.value() is BadParameterError)
    discard catch reader.read(0, Known, 1) into outcome
    Swag.require(outcome.value() is BadParameterError)
    discard catch reader.read(0, Known, 0, ref outside) into outcome
    Swag.require(outcome.value() is BadParameterError)

    // The decoded byte limit covers all requested channels together.
    let bytes  = expect File.readAllBytes(getTestFixturePath("exr-layers-piz.exr"))
    let strict = expect Exr.ChannelReader.decode(bytes.toSlice(), {maxDecodedBytes: 30000})
    const Several: [6] string = ["Z", "id", "light.key.R", "light.key.G", "Z", "id"]
    discard catch strict.read(0, Several) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}
