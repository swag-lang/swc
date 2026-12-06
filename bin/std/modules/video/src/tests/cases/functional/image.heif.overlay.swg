#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

const TransparentFile = "edited-hevc-overlay-alpha.heic"

#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath(TransparentFile)
    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    let image = expect Image.load(path)
    Swag.require(probe.width == 36 and
                 probe.height == 27 and
                 not probe.pixels.count and
                 probe.pixelFormat == .RGBA8)
    Swag.require(image.width == 36 and
                 image.height == 27 and
                 image.pixelFormat == .RGBA8 and
                 image.alphaMode == .Straight)
    Swag.require(image.pixelColor(2, 0) == 0x400A141E_u32)      // Background.
    Swag.require(image.pixelColor(2, 6) == 0xFF3C281E_u32)      // Left layer cropped at a negative X.
    Swag.require(image.pixelColor(18, 3) == 0xA0A2542E_u32)     // Right layer over translucent background.
    Swag.require(image.pixelColor(18, 6) == 0xFF824628_u32)     // The right layer is composited last.
}

#test
{
    Heif.registerImageDecoder()
    let image = expect Image.load(videoFixturePath("edited-hevc-overlay-nested.heic"))
    Swag.require(image.width == 38 and image.height == 29 and image.pixelFormat == .RGB8)
    Swag.require(image.pixelColor(0, 0) == 0xFF6E7882_u32)
    Swag.require(image.pixelColor(3, 1) == 0xFF545E68_u32)
    Swag.require(image.pixelColor(19, 7) == 0xFF824628_u32)
}

#test
{
    Heif.registerImageDecoder()
    let path       = videoFixturePath(TransparentFile)
    var bytes      = expect File.readAllBytes(path)
    let references = Slice.findSubslice(bytes.toSlice(), "dimg")
    Swag.require(references != U64.Max and references + 10 <= bytes.count)
    Swag.require(bytes[references + 9] == 2)
    bytes[references + 9] = 1
    var error: Swag.Error
    discard catch Image.decode(path, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
    let details = cast(*const InvalidFormatError, unwrap error.value().buffer)
    Swag.require(details.message == "HEIF overlay image references form a cycle")
}
