#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Retained image masks share their packed samples across fill, opacity, and blend changes.
#test
{
    let rows:    [4] u8 = [0xAA, 0x55, 0x0F, 0xF0]
    var zlib:    Compress.ZLib
    let samples         = expect zlib.compress(rows)
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 8 /Height 4 /ImageMask true /BitsPerComponent 1 /Decode [1 0] /Filter /FlateDecode", samples.toSlice())
    addObject(ref objects, 6, "<< /Type /ExtGState /ca 0.502 /BM /Multiply >>")
    let content = "q 1 0 0 rg 32 0 0 16 4 4 cm /M Do Q q 0 1 0 rg 32 0 0 16 42 4 cm /M Do Q q /Half gs 0 0 1 rg 32 0 0 16 82 4 cm /M Do Q"
    let bytes   = singlePagePdf("/XObject << /M 5 0 R >> /ExtGState << /Half 6 0 R >>", cast([..] const u8, content), objects.toSlice())
    var source  = expect Document.decode(bytes.toSlice())
    let page    = source.editPage(0)
    let red     = Color.fromRgb(255, 0, 0)
    let green   = Color.fromRgb(0, 255, 0)
    let blue    = Color.fromRgb(0, 0, 255)
    Swag.require(page.items.count == 3)
    Swag.require(page.items[0].image.encoded().stencilTint == red.argb)
    Swag.require(page.items[1].image.encoded().stencilTint == green.argb)
    Swag.require(page.items[2].image.encoded().stencilTint == blue.argb)
    Swag.require(page.items[2].fillColor.a == 128 and page.items[2].blend == .Multiply)

    // Group opacity can change after two items have taken references to the same image.
    var copy = page.items[0]
    copy.fillColor    = Color.fromArgb(127, 255, 255, 255)
    copy.transform.tx += 40
    copy.transform.ty += 40
    page.appendItem(#move copy)

    let saved    = expect source.encode()
    let restored = expect Document.decode(saved.toSlice())
    let result   = ref restored.pages[0]
    Swag.require(result.items.count == 4)
    Swag.require(result.items[0].image.encoded().stencilTint == red.argb)
    Swag.require(result.items[1].image.encoded().stencilTint == green.argb)
    Swag.require(result.items[0].image.encoded().invertedSamples == 1)
    Swag.require(Slice.equals(result.items[0].image.encoded().bytes.toSlice(), samples.toSlice()))
    Swag.require(result.items[2].image.encoded().stencilTint == blue.argb)
    Swag.require(result.items[2].fillColor.a == 128 and result.items[2].blend == .Multiply)
    Swag.require(result.items[3].image.encoded().stencilTint == red.argb)
    Swag.require(result.items[3].fillColor.a == 127 and result.items[3].blend == .Alpha)
    for i in result.items.count
    {
        let before = unwrap page.items[i].imageValue()
        let after  = unwrap result.items[i].imageValue()
        Swag.require(before.pixelFormat == after.pixelFormat)
        Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
    }
}

// A graphics soft mask changes the stencil's samples and keeps its raster fallback.
#test
{
    var zlib:    Compress.ZLib
    let samples = expect zlib.compress([0xAA_u8, 0x55, 0x0F, 0xF0])
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 8 /Height 4 /ImageMask true /BitsPerComponent 1 /Filter /FlateDecode", samples.toSlice())
    addObject(ref objects, 6, "<< /Type /ExtGState /SMask << /S /Luminosity /G 7 0 R >> >>")
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Form /BBox [0 0 32 16] /Group << /S /Transparency /CS /DeviceGray >>", cast([..] const u8, "1 g 0 0 16 16 re f"))
    let content = "q /Fade gs 1 0 0 rg 32 0 0 16 0 0 cm /M Do Q"
    let bytes   = singlePagePdf("/XObject << /M 5 0 R >> /ExtGState << /Fade 6 0 R >>", cast([..] const u8, content), objects.toSlice())
    let source  = expect Document.decode(bytes.toSlice())
    let item    = onlyItem(source.pages[0], .Image)
    Swag.require(not item.image.encoded().stencilTint)

    let stable   = expect source.encode()
    let restored = expect Document.decode(stable.toSlice())
    let painted  = onlyItem(restored.pages[0], .Image)
    Swag.require(not painted.image.encoded().stencilTint)
    let before = unwrap item.imageValue()
    let after  = unwrap painted.imageValue()
    Swag.require(before.pixelFormat == after.pixelFormat)
    Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
}
