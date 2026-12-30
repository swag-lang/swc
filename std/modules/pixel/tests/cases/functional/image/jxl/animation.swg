#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

const Width  = 300
const Height = 270

func animationPath()->String => makeTempImagePath(".jxl", prefix: "jxl-animation-")

// A picture that needs more than one group, with every sample value.
func patterned(format: PixelFormat)->Image
{
    var result = Image.create(Width, Height, format)
    for i in result.pixels.count
    {
        result.pixels[i] = cast(u8, (13 * i + i / 11 + i / 1200) & 255)
    }

    return result
}

// The reader composes animations of any format on a canvas with four channels.
func requireSame(actual, source: Image)
{
    let expected = source.convertedTo(actual.pixelFormat)
    Swag.require(actual.pixelFormat == source.pixelFormat or
                 actual.pixelFormat == .RGBA8 or
                 actual.pixelFormat == .RGBA16)
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
}

// Frames keep their samples, alpha, durations and loop count, in any reading order.
func checkFrames(format: PixelFormat, crop: bool, loops: u32)->u64
{
    let path = animationPath()
    defer discard catch File.delete(path)

    let first  = patterned(format)
    var second = first
    let pixel  = second.bytesPerPixel
    let stride = cast(u32, second.rowStride)
    for y in 200 until 240
    {
        for x in 100 until 170
        {
            second.pixels[cast(u32, Height - 1 - y) * stride + cast(u32, x) * pixel] ^= 0x5A
        }
    }

    let third  = second
    var fourth = Image.create(Width, Height, format)
    for i in fourth.pixels.count
    {
        fourth.pixels[i] = 0xC3
    }

    let frames = [ref first, ref second, ref third, ref fourth, ref first]
    let times  = [17_u32, 1, 113, 70_000, 0x8000_0001]
    var writer = expect Jxl.AnimationWriter.create(path, Width, Height, {loops, format, crop})
    for i in frames.count
    {
        expect writer.addFrame(deref frames[i], times[i])
    }

    expect writer.end()
    expect writer.end()

    requireSame(expect Image.load(path), first)
    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.canvasWidth == Width and reader.info.canvasHeight == Height)
    Swag.require(reader.info.loopCount == loops and reader.info.frames.count == frames.count)
    for i in [4_u32, 0, 2, 1, 2, 3, 4]
    {
        Swag.require(reader.info.frames[i].durationSeconds == cast(f64, times[i]) / 1000)
        requireSame(expect reader.read(i), deref frames[i])
    }

    return (expect File.readAllBytes(path)).count
}

#test
{
    for format in [PixelFormat.Gray8, .GrayAlpha8, .RGB8, .RGBA8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    {
        let whole   = checkFrames(format, false, 0)
        let cropped = checkFrames(format, true, 65_536)
        Swag.require(cropped < whole)
    }
}

// Other pixel formats and premultiplied alpha convert when no sample is lost.
#test
{
    let path = animationPath()
    defer discard catch File.delete(path)

    var premultiplied = Image.create(9, 7, .GrayAlpha8)
    premultiplied.fill(Color.fromArgb(61, 93, 93, 93))
    premultiplied.convertAlphaTo(.Premultiplied)
    var swapped = Image.create(9, 7, .BGR8)
    swapped.fill(Color.fromRgb(200, 100, 50))

    var writer = expect Jxl.AnimationWriter.create(path, 9, 7)
    requireError(try writer.end(), InvalidFormatError)
    expect writer.addFrame(premultiplied, 40)
    expect writer.addFrame(swapped, 40)
    requireError(try writer.addFrame(swapped, 0), BadParameterError)
    requireError(try writer.addFrame(Image.create(9, 8, .RGBA8), 40), InvalidFormatError)
    requireError(try writer.addFrame(Image.create(9, 7, .RGB16), 40), UnsupportedFormatError)
    expect writer.end()
    requireError(try writer.addFrame(swapped, 40), InvalidFormatError)

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.frames.count == 2 and reader.info.loopCount == 0)
    requireSame(expect reader.read(0), premultiplied.convertedAlphaTo(.Straight).convertedTo(.RGBA8))
    requireSame(expect reader.read(1), swapped.convertedTo(.RGBA8))
}

// A format that cannot hold the samples is refused.
#test
{
    let path = animationPath()
    defer discard catch File.delete(path)

    requireError(try Jxl.AnimationWriter.create(path, 0, 7), InvalidFormatError)
    requireError(try Jxl.AnimationWriter.create(path, 9, 7, {pixelFormat: .RGBAF32}), UnsupportedFormatError)
    var writer = expect Jxl.AnimationWriter.create(path, 9, 7, {pixelFormat: .Gray8})
    requireError(try writer.addFrame(Image.create(9, 7, .RGB8), 40), UnsupportedFormatError)
    requireError(try writer.addFrame(Image.create(9, 7, .GrayAlpha8), 40), UnsupportedFormatError)
    expect writer.addFrame(Image.create(9, 7, .Gray8), 40)
    expect writer.end()
}
