#global #[Swag.StrictSafety]

#global private

using Swag, Core, Core.Errors, Pixel, Core.Math

const Main12Still = "edited-hevc-main12-still.heic"
const Main12Grid  = "edited-hevc-main12-grid.heic"
const Main12Alpha = "edited-hevc-main12-alpha.heic"

func reducedMain12(reference: [..] const u8, sample: u64)->u8
{
    let value = cast(u32, Math.readLittleEndian!{u16}(reference, sample * #sizeof(u16)))
    return cast(u8, Math.min(255_u32, (value + 8) >> 4))
}

func expectedMain12(width, height: s32, sourceWidth = 96_s32, sourceHeight = 64_s32, sampling = 1_u32, referenceName = "ffmpeg-hevc-main12.yuv", matrix = YuvMatrix.Bt709)->Image
{
    // The first source picture's 12-bit samples were reconstructed by FFmpeg.
    let bytes  = expect File.readAllBytes(videoFixturePath(referenceName))
    let source = bytes.toSlice()
    var frame: PlanarFrame
    frame.resize(width, height, chromaShift: sampling == 3 ? 0 : 1, fullHeightChroma: sampling == 2)
    frame.studioRange = false
    frame.matrix      = matrix
    for y in cast(u64, height)
    {
        for x in cast(u64, width)
        {
            let at = (y % cast(u64, sourceHeight)) * cast(u64, sourceWidth) + x % cast(u64, sourceWidth)
            frame.luma[y * frame.strideLuma + x] = reducedMain12(source, at)
        }
    }

    let subWidth           = sampling == 3 ? 1_u64 : 2_u64
    let subHeight          = sampling == 1 ? 2_u64 : 1_u64
    let sourceChromaWidth  = (cast(u64, sourceWidth) + subWidth - 1) / subWidth
    let sourceChromaHeight = (cast(u64, sourceHeight) + subHeight - 1) / subHeight
    let chromaWidth        = (cast(u64, width) + subWidth - 1) / subWidth
    let chromaHeight       = (cast(u64, height) + subHeight - 1) / subHeight
    let blueOffset         = cast(u64, sourceWidth * sourceHeight) * #sizeof(u16)
    let redOffset          = blueOffset + sourceChromaWidth * sourceChromaHeight * #sizeof(u16)
    let chromaB            = source[blueOffset until redOffset]
    let chromaR            = source[redOffset to]
    for y in chromaHeight
    {
        for x in chromaWidth
        {
            let at = (y % sourceChromaHeight) * sourceChromaWidth + x % sourceChromaWidth
            let destination = y * frame.strideChroma + x
            frame.chromaB[destination] = reducedMain12(chromaB, at)
            frame.chromaR[destination] = reducedMain12(chromaR, at)
        }
    }

    var expected: Image
    frame.view().convertToRgb(ref expected)
    return #move expected
}

struct HighRangeReference
{
    primaries, transfer: u8
    light: [4] Math.Vector3
}

// Linear light of four pixels. A separate program computed it from the reference samples and the
// curves and primaries of the recommendations.
const HighRangeReferences: [3] HighRangeReference = [
    HighRangeReference{9, 16, [{-0.0005954, 0.0011208, 0.0001035}, {0.42417, -0.031842, -0.0025552}, {-0.2663, 0.99212, 0.40853}, {-0.0054787, 0.01055, -0.0008438}]},
    HighRangeReference{9, 18, [{-0.0018859, 0.0035271, 0.0005031}, {0.23841, -0.017996, 0.0065595}, {0.065138, 0.36587, 0.24789}, {-0.012509, 0.024045, -0.0015986}]},
    HighRangeReference{1, 16, [{0, 0.0009907, 0.0001816}, {0.25553, 0, 0.0018618}, {0.1773, 0.89853, 0.44884}, {0, 0.0093129, 0.000083}]}]

func requireLight(image: *const Image, x, y: s32, expected: Math.Vector3)
{
    var line = image.cropped(x, y, 1, 1)
    line.convertTo(.RGBAF32)
    let pixels = line.pixels.toSlice()
    for value, channel in [expected.x, expected.y, expected.z]
    {
        let light = Slice.loadAt!{f32}(pixels, channel * #sizeof(f32))
        Swag.require(Math.abs(light - value) <= 0.0002 + 0.002 * Math.abs(value))
    }
}

#test
{
    Heif.registerImageDecoder()
    let path          = videoFixturePath(Main12Still)
    let still         = expect Image.load(path)
    let reference     = expectedMain12(96, 64)
    let thumbnail     = expect Heif.loadThumbnail(path)
    let cropped       = reference.cropped(24, 16, 48, 32)
    let grid          = expect Image.load(videoFixturePath(Main12Grid))
    let gridReference = expectedMain12(190, 126)
    Swag.require(still.width == 96 and still.height == 64 and thumbnail.width == 48 and thumbnail.height == 32)
    Swag.require(grid.width == 190 and grid.height == 126)
    Swag.require(Slice.equals(still.pixels.toSlice(), reference.pixels.toSlice()))
    Swag.require(Slice.equals(thumbnail.pixels.toSlice(), cropped.pixels.toSlice()))
    Swag.require(Slice.equals(grid.pixels.toSlice(), gridReference.pixels.toSlice()))
}

#test
{
    Heif.registerImageDecoder()
    let image     = expect Image.load(videoFixturePath(Main12Alpha))
    let reference = expectedMain12(96, 64)
    Swag.require(image.width == 96 and
                 image.height == 64 and
                 image.pixelFormat == .RGBA8 and
                 image.alphaMode == .Straight)
    for y in image.height
    {
        for x in image.width
        {
            let at       = cast(u64, (image.height - y - 1) * image.width + x)
            let expected = Math.min(4095, 32 * x + 19 * y + 7) >> 4
            Swag.require(image.pixels[4 * at + 3] == expected)
            Swag.require(Slice.equals(image.pixels.toSlice()[4 * at until 4 * at + 3],
                                      reference.pixels.toSlice()[3 * at until 3 * at + 3]))
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath(Main12Still)
    var bytes = expect File.readAllBytes(path)

    // The primary item's nclx property originally describes BT.709 primaries and transfer characteristics.
    const Primaries = 0xA3C_u64
    const Transfer  = 0xA3E_u64
    Swag.require(bytes[Primaries + 1] == 1 and bytes[Transfer] == 0 and bytes[Transfer + 1] == 1)
    let positions: [4] Point = [{0, 0}, {17, 5}, {50, 33}, {95, 63}]
    for reference in HighRangeReferences
    {
        bytes[Primaries + 1] = reference.primaries
        bytes[Transfer + 1]  = reference.transfer
        var image = expect Image.decode(path, bytes.toSlice())
        Swag.require(image.width == 96 and
                     image.height == 64 and
                     image.pixelFormat == .RGBF16 and
                     image.colorEncoding == .Linear)
        for position, index in positions
        {
            requireLight(ref image, cast(s32, position.x), cast(s32, position.y), reference.light[index])
        }
    }

    bytes[Primaries + 1] = 22
    var error: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    // The transfer function comes from the coded picture when the container does not declare it.
    Heif.registerImageDecoder()
    let path  = videoFixturePath("edited-hevc-main12-hlg.heic")
    let image = expect Image.load(path)
    let probe = expect Image.load(path, {decodePixels: false})
    Swag.require(image.width == 32 and image.height == 32 and image.pixelFormat == .RGBF16)
    Swag.require(probe.pixelFormat == .RGBF16 and probe.colorEncoding == .Linear and not probe.pixels.count)
}

#test
{
    // Grids share the conversion, and opacity stays outside of it.
    Heif.registerImageDecoder()
    for name in [Main12Still, Main12Grid, Main12Alpha]
    {
        let path           = videoFixturePath(name)
        var bytes          = expect File.readAllBytes(path)
        let still          = expect Image.load(path)
        var patched        = false
        let marker: [8] u8 = ['c', 'o', 'l', 'r', 'n', 'c', 'l', 'x']
        for i in bytes.count - 11 where Slice.equals(bytes.toSlice()[i until i + 8], marker)
        {
            bytes[i + 9]  = 9
            bytes[i + 11] = 16
            patched       = true
        }

        Swag.require(patched)
        let image = expect Image.decode(path, bytes.toSlice())
        Swag.require(image.width == still.width and image.height == still.height)
        Swag.require(image.pixelFormat == (name == Main12Alpha ? .RGBAF16 : .RGBF16) and image.colorEncoding == .Linear)
        requireLight(ref image, 17, 5, HighRangeReferences[0].light[1])
        requireLight(ref image, 50, 33, HighRangeReferences[0].light[2])
        if name == Main12Alpha
        {
            var opacity = image
            opacity.convertTo(.RGBA8)
            for i in cast(u64, image.width) * cast(u64, image.height)
            {
                Swag.require(opacity.pixels[4 * i + 3] == still.pixels[4 * i + 3])
            }
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    let path      = videoFixturePath("edited-hevc-main422-12-still.heic")
    let still     = expect Image.load(path)
    let thumbnail = expect Heif.loadThumbnail(path)
    let reference = expectedMain12(110, 71, 110, 71, 2, "ffmpeg-hevc-main422-12.yuv", .Bt601)
    let crop      = reference.cropped(27, 18, 56, 35)
    Swag.require(still.width == 110 and still.height == 71 and thumbnail.width == 56 and thumbnail.height == 35)
    Swag.require(Slice.equals(still.pixels.toSlice(), reference.pixels.toSlice()))
    Swag.require(Slice.equals(thumbnail.pixels.toSlice(), crop.pixels.toSlice()))
}

#test
{
    Heif.registerImageDecoder()
    let grid      = expect Image.load(videoFixturePath("edited-hevc-main444-12-grid.heic"))
    let reference = expectedMain12(213, 145, 107, 73, 3, "ffmpeg-hevc-main444-12.yuv", .Bt601)
    Swag.require(grid.width == 213 and grid.height == 145)
    Swag.require(Slice.equals(grid.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    Heif.registerImageDecoder()
    let image = expect Image.load(videoFixturePath("edited-hevc-main444-12-gbr.heic"))
    Swag.require(image.width == 40 and image.height == 32 and image.pixelFormat == .RGB8)

    // Independently decoded by FFmpeg, rounded to RGB8, and stored bottom-up.
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(image.pixels.toSlice())) == "1F2A8646EDD82E1373447C95C7572D67")
}
