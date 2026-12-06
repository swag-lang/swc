#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

const Main12Still = "edited-hevc-main12-still.heic"
const Main12Grid  = "edited-hevc-main12-grid.heic"
const Main12Alpha = "edited-hevc-main12-alpha.heic"

func reducedMain12(reference: [*] const u8, sample: u64)->u8
{
    let low  = cast(u32, reference[2 * sample])
    let high = cast(u32, reference[2 * sample + 1])
    return cast(u8, Math.min(255_u32, ((low | (high << 8)) + 8) >> 4))
}

func expectedMain12(width, height: s32, sourceWidth = 96_s32, sourceHeight = 64_s32, sampling = 1_u32, referenceName = "ffmpeg-hevc-main12.yuv", matrix = YuvMatrix.Bt709)->Image
{
    // The first source picture's 12-bit samples were reconstructed by FFmpeg.
    let bytes  = expect File.readAllBytes(videoFixturePath(referenceName))
    let source = bytes.storage()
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
    let chromaB            = source + cast(u64, sourceWidth * sourceHeight * 2)
    let chromaR            = chromaB + sourceChromaWidth * sourceChromaHeight * 2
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

    // The primary item's nclx property originally describes BT.709 transfer characteristics.
    const Transfer = 0xA3E_u64
    Swag.require(bytes[Transfer] == 0 and bytes[Transfer + 1] == 1)
    var error: Swag.Error
    for transfer in [16_u8, 18]
    {
        bytes[Transfer + 1] = transfer
        discard catch Image.decode(path, bytes.toSlice()) into error
        Swag.require(error.value() is UnsupportedFormatError)
        let details = cast(*const UnsupportedFormatError, unwrap error.value().buffer)
        Swag.require(details.message == "HEIF image uses an HDR transfer function")
    }

    discard catch Image.load(videoFixturePath("edited-hevc-main12-hlg.heic")) into error
    Swag.require(error.value() is UnsupportedFormatError)
    let details = cast(*const UnsupportedFormatError, unwrap error.value().buffer)
    Swag.require(details.message == "HEIF image uses an HDR transfer function")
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
