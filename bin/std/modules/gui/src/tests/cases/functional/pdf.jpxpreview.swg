#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func previewImageData(isGray: bool)->Array!{u8} fail
{
    const Width  = 64
    const Height = 48
    var colors: [Width * Height * 3] u8
    for i in Width * Height
    {
        let x = i % Width
        let y = i / Width
        colors[i * 3]     = cast(u8, (11 * x + 17 * y + x * y) & 255)
        colors[i * 3 + 1] = cast(u8, (5 * x + 29 * y) & 255)
        colors[i * 3 + 2] = cast(u8, (7 * x + 31 * y) & 255)
    }

    var image = Image.create(Width, Height, .RGB8, colors)
    if isGray
    {
        image.convertTo(.Gray8)
    }

    return (try image.encode(".jp2")).toArray()
}

// A reader can keep separate native and reduced samples for multiple placements of one XObject.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-jpx-preview-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    let rgb  = expect previewImageData(false)
    let gray = expect previewImageData(true)
    const Rgb   = "/Type /XObject /Subtype /Image /Width 64 /Height 48 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /JPXDecode"
    const Gray  = "/Type /XObject /Subtype /Image /Width 64 /Height 48 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /JPXDecode"
    const Alpha = "/Type /XObject /Subtype /Image /Width 64 /Height 48 /ColorSpace /DeviceGray /BitsPerComponent 8"
    var opaque: [64 * 48] u8
    for i in opaque.count
    {
        opaque[i] = 255
    }

    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Rgb, rgb.toSlice())
    addStreamObject(ref objects, 6, Gray, gray.toSlice())
    addStreamObject(ref objects, 7, Format.toString("% /SMask 8 0 R", Rgb).toString(), rgb.toSlice())
    addStreamObject(ref objects, 8, Alpha, opaque)
    addStreamObject(ref objects, 9, Format.toString("% /Decode [1 0 1 0 1 0]", Rgb).toString(), rgb.toSlice())
    const Resources = "/XObject << /Rgb 5 0 R /Gray 6 0 R /Mask 7 0 R /Decoded 9 0 R >>"
    const Content   = "q 25 0 0 18 2 5 cm /Rgb Do Q q 28 0 0 21 29 5 cm /Rgb Do Q q 12 0 0 9 60 5 cm /Rgb Do Q q 64 0 0 48 78 30 cm /Rgb Do Q q 0 25 -18 0 185 40 cm /Gray Do Q q 25 0 0 35 188 38 cm /Gray Do Q q 25 0 0 18 214 10 cm /Mask Do Q q 25 0 0 18 241 10 cm /Decoded Do Q"
    let bytes = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 280 90]")
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = #move expect Reader.open(fileName)
    const Options = RenderOptions{reduceJpeg2000Images: true}
    let preview = expect reader.renderPage(0, Options)
    Swag.require(reader.parser.jpxPreviewScale == 0)
    Swag.require(reader.parser.jpxPreviewCache.count == 3)
    Swag.require(reader.parser.jpxPreviewCacheBytes == 32 * 24 * 4 + 16 * 12 * 3)
    var retained: [3] maybe *const Image
    var index:    u64
    for key, reference in reader.parser.jpxPreviewCache
    {
        let image = unwrap reference.value()
        Swag.require(key.width == image.width and key.height == image.height)
        retained[index] = image
        index += 1
    }

    let repeated = expect reader.renderPage(0, Options)
    Swag.require(Slice.equals(repeated.pixels.toSlice(), preview.pixels.toSlice()))
    index = 0
    for key, reference in reader.parser.jpxPreviewCache
    {
        Swag.require(key.width == reference.value()!.width and reference.value() == retained[index])
        index += 1
    }

    var page = #move expect reader.loadPage(0)
    for item in page.items
    {
        let full = unwrap item.imageValue()
        Swag.require(full.width == 64 and full.height == 48)
    }

    let pageRaster = expect page.render(Options)
    let native     = expect reader.renderPage(0)
    Swag.require(Slice.equals(native.pixels.toSlice(), pageRaster.pixels.toSlice()))
    Swag.require(not Slice.equals(native.pixels.toSlice(), preview.pixels.toSlice()))

    const Region = RenderOptions{sourceRect: {120, 25, 30, 20}, scale: 2, maxDimension: 60, maxPixels: 2400}
    let fromReader = expect reader.renderPage(0, Region)
    let fromPage   = expect page.render(Region)
    Swag.require(fromReader.width == 60 and fromReader.height == 40)
    Swag.require(Slice.equals(fromReader.pixels.toSlice(), fromPage.pixels.toSlice()))
}

// Raster limits take precedence over a malformed image stream, with or without preview mode.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-jpx-limits-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    const ImageProperties = "/Type /XObject /Subtype /Image /Width 64 /Height 48 /ColorSpace /DeviceRGB /Filter /JPXDecode"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, ImageProperties, cast([..] const u8, "invalid"))
    let bytes = singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, "q 20 0 0 16 0 0 cm /Im Do Q"), objects.toSlice())
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = #move expect Reader.open(fileName)
    for reduced in [false, true]
    {
        var error: Swag.Error
        discard catch reader.renderPage(0, {reduceJpeg2000Images: reduced, maxDimension: 0}) into error
        Swag.require(error.value() is Errors.BadParameterError)
        discard catch reader.renderPage(0, {reduceJpeg2000Images: reduced, maxPixels: 0}) into error
        Swag.require(error.value() is Errors.BadParameterError)
        discard catch reader.renderPage(0, {reduceJpeg2000Images: reduced, maxDimension: 10}) into error
        Swag.require(Errors.message(error.value()) == "rendered PDF page exceeds the configured dimension limit")
        discard catch reader.renderPage(0, {reduceJpeg2000Images: reduced, maxPixels: 10}) into error
        Swag.require(Errors.message(error.value()) == "rendered PDF page exceeds the configured pixel limit")
    }

    var malformed: Swag.Error
    discard catch reader.renderPage(0, {reduceJpeg2000Images: true}) into malformed
    Swag.require(malformed.value() is Errors.InvalidFormatError)
    Swag.require(reader.parser.jpxPreviewScale == 0 and not reader.parser.jpxPreviewCache.count)
}
