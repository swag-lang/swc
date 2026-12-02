#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageDecoder()
    let path      = videoFixturePath("edited-heif-jpeg-still.heif")
    let data      = expect File.readAllBytes(path)
    let image     = expect Image.load(path)
    let probe     = expect Image.load(path, DecodeOptions{decodePixels: false})
    let jpeg      = data.toSlice()[data.count - 1066 until data.count]
    var reference = expect Image.decode("source.jpg", jpeg)
    reference.convertTo(.RGB8)

    Swag.require(image.width == 40 and image.height == 32 and image.pixelFormat == .RGB8)
    Swag.require(probe.width == image.width and probe.height == image.height and not probe.pixels.count)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))

    let split = expect Image.load(videoFixturePath("edited-heif-jpeg-split.heif"))
    reference.orient(8)
    Swag.require(reference.width == split.width and reference.height == split.height)
    Swag.require(Slice.equals(split.pixels.toSlice(), reference.pixels.toSlice()))
}
