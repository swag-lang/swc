#global #[Swag.StrictSafety]
#global private

using Core

// The image codecs rasterize a metafile at the size that it states, whatever its name.
#test
{
    for name in ["shapes.wmf", "shapes.emf"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        let named = expect Image.load(getTestFixturePath(name))
        let found = expect Image.decode("picture", bytes.toSlice())
        Swag.require(named.width == 400 and named.height == 300 and named.pixelFormat == .BGRA8)
        Swag.require(found.width == 400 and found.height == 300)
        Swag.require(named.pixelColor(180, 145).argb == found.pixelColor(180, 145).argb)

        let described = expect Image.decode(name, bytes.toSlice(), {decodePixels: false})
        Swag.require(described.width == 400 and described.height == 300 and not described.pixels.count)

        // A picture larger than the caller accepts fails before any drawing.
        var error: Swag.Error
        discard catch Image.decode(name, bytes.toSlice(), {maxPixels: 100}) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
    }

    let codecs: [2] ImageFileDecoder = [ImageCodecs.pngDecoder(), ImageCodecs.metafileDecoder()]
    let encoded = expect File.readAllBytes(getTestFixturePath("shapes.wmf"))
    let decoder = expect ImageFileDecoder.find("", encoded.toSlice(), codecs)
    Swag.require(decoder.format.matches("drawing.wmf") and decoder.format.matches("drawing.emf"))
}
