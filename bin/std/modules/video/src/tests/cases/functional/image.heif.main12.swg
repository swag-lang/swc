#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

const Main12Still = "edited-hevc-main12-still.heic"
const Main12Grid  = "edited-hevc-main12-grid.heic"
const Main12Alpha = "edited-hevc-main12-alpha.heic"

func reducedMain12(reference: const [*] u8, sample: u64)->u8
{
    let low = cast(u32, reference[2 * sample])
    let high = cast(u32, reference[2 * sample + 1])
    return cast(u8, Math.min(255_u32, ((low | (high << 8)) + 8) >> 4))
}

func expectedMain12(width, height: s32)->Image
{
    // The first source picture's 12-bit samples were reconstructed by FFmpeg.
    let bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main12.yuv"))
    let source = bytes.storage()
    var frame: PlanarFrame
    frame.resize(width, height)
    frame.studioRange = false
    frame.matrix = .Bt709
    for y in cast(u64, height)
    {
        for x in cast(u64, width)
        {
            frame.luma[y * frame.strideLuma + x] = reducedMain12(source, (y % 64) * 96 + x % 96)
        }
    }

    let chromaB = source + 96 * 64 * 2
    let chromaR = chromaB + 48 * 32 * 2
    for y in cast(u64, height / 2)
    {
        for x in cast(u64, width / 2)
        {
            let at = (y % 32) * 48 + x % 48
            let destination = y * frame.strideChroma + x
            frame.chromaB[destination] = reducedMain12(chromaB, at)
            frame.chromaR[destination] = reducedMain12(chromaR, at)
        }
    }

    var expected: Image
    frame.view().convertToRgb(&expected)
    return #move expected
}

#test
{
    Heif.registerImageDecoder()
    let path = videoFixturePath(Main12Still)
    let still = expect Image.load(path)
    let reference = expectedMain12(96, 64)
    let thumbnail = expect Heif.loadThumbnail(path)
    let cropped = reference.cropped(24, 16, 48, 32)
    let grid = expect Image.load(videoFixturePath(Main12Grid))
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
    let image = expect Image.load(videoFixturePath(Main12Alpha))
    let reference = expectedMain12(96, 64)
    Swag.require(image.width == 96 and image.height == 64 and image.pixelFormat == .RGBA8 and image.alphaMode == .Straight)
    for y in image.height
    {
        for x in image.width
        {
            let at = cast(u64, (image.height - y - 1) * image.width + x)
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
    let path = videoFixturePath(Main12Still)
    var bytes = expect File.readAllBytes(path)
    // The primary item's nclx property originally describes BT.709 transfer characteristics.
    const Transfer = 0xA3E_u64
    Swag.require(bytes[Transfer] == 0 and bytes[Transfer + 1] == 1)
    var error: Swag.Error
    for transfer in [16_u8, 18]
    {
        bytes[Transfer + 1] = transfer
        discard catch Image.decode(path, bytes.toSlice()) as error
        Swag.require(error.value() is UnsupportedFormatError)
        let details = cast(const *UnsupportedFormatError, unwrap error.value().buffer)
        Swag.require(details.message == "HEIF image uses an HDR transfer function")
    }

    discard catch Image.load(videoFixturePath("edited-hevc-main12-hlg.heic")) as error
    Swag.require(error.value() is UnsupportedFormatError)
    let details = cast(const *UnsupportedFormatError, unwrap error.value().buffer)
    Swag.require(details.message == "HEIF image uses an HDR transfer function")
}
