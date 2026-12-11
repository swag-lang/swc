#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The reduced IDCT keeps each output edge even when a JPEG ends inside an MCU.
#test
{
    for name in ["h1v1.jpg", "h2v1.jpg", "h2v2.jpg", "gray.jpg", "sampling-thirds.jpg", "restart-sequential.jpg"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        let full  = expect Image.decode(name, bytes.toSlice())
        for factor in [4_u32, 8]
        {
            var image: Image
            Swag.require(expect Jpg.decodeReduced(ref image, bytes.toSlice(), factor, {}))
            let scale = cast(s32, factor)
            Swag.require(image.width == (full.width + scale - 1) / scale)
            Swag.require(image.height == (full.height + scale - 1) / scale)
            Swag.require(image.pixelFormat == .BGR8)
            Swag.require(image.byteCount == image.pixels.count)
            Swag.require(image.metadata.count == full.metadata.count)
            if name == "h2v1.jpg"
            {
                // Compare the clipped top-right pixel with libjpeg-turbo at the same scale.
                let corner = image.pixels.storage() + image.byteCount - 3
                let blue   = factor == 4 ? 110 : 121
                let green  = factor == 4 ? 119 : 130
                let red    = factor == 4 ? 106 : 117
                Swag.require(Math.abs(cast(s32, corner[0]) - blue) <= 3)
                Swag.require(Math.abs(cast(s32, corner[1]) - green) <= 3)
                Swag.require(Math.abs(cast(s32, corner[2]) - red) <= 3)
            }
        }
    }

    let bytes = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    var gray: Image
    Swag.require(expect Jpg.decodeReduced(ref gray, bytes.toSlice(), 8, {keepJpegGrayscale: true}))
    Swag.require(gray.width == 1 and gray.height == 1 and gray.pixelFormat == .Gray8)
    Swag.require(gray.pixels.count == 1 and gray.pixels[0] == 128)
}

// Unsupported layouts and corrupt scans leave the caller's image intact.
#test
{
    var existing = Image.create(1, 1, .BGR8)
    let storage  = existing.pixels.buffer
    for name in ["progh1v1.jpg", "cmyk.jpg"]
    {
        let bytes     = expect File.readAllBytes(getTestFixturePath(name))
        let supported = expect Jpg.decodeReduced(ref existing, bytes.toSlice(), 4, {})
        Swag.require(not supported and existing.pixels.buffer == storage)
    }

    let bytes = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    Swag.require(not (expect Jpg.decodeReduced(ref existing, bytes.toSlice(), 2, {})))
    Swag.require(existing.pixels.buffer == storage)

    var error: Swag.Error
    catch { discard try Jpg.decodeReduced(ref existing, bytes.toSlice()[until bytes.count - 2], 4, {}) } into error
    Swag.require(error.value() is InvalidFormatError and existing.pixels.buffer == storage)

    var geometry: Image
    Swag.require(expect Jpg.decodeReduced(ref geometry, bytes.toSlice(), 4, {decodePixels: false, decodeMetadata: false}))
    Swag.require(geometry.width == 165 and geometry.height == 111 and geometry.pixels.count == 0)

    const PreviewPixels = 165 * 111
    Swag.require(expect Jpg.decodeReduced(ref geometry, bytes.toSlice(), 4, {maxPixels: PreviewPixels}))
    Swag.require(geometry.pixels.count == PreviewPixels * 3)
    catch { discard try Jpg.decodeReduced(ref existing, bytes.toSlice(), 4, {maxPixels: PreviewPixels - 1}) } into error
    Swag.require(error.value() is UnsupportedFormatError and existing.pixels.buffer == storage)
}

// A reduced preview also preserves the samples of a subsampled JPEG when requested.
#test
{
    let input = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    for factor, index in [4_u32, 8]
    {
        var image: Image
        Swag.require(expect Jpg.decodeReduced(ref image, input.toSlice(), factor, {keepJpegRgbSamples: true}))
        let corner = image.pixelColor(0, 0)
        assertNearByte(corner.r, 31 + cast(u8, index), 1)
        assertNearByte(corner.g, 130, 1)
        assertNearByte(corner.b, 127, 1)
    }
}
