#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Two fill colors share one retained image mask. An attenuated paint needs its raster source.
#test
{
    let rows: [4] u8 = [0xAA, 0x55, 0x0F, 0xF0]
    var zlib: Compress.ZLib
    let samples = expect zlib.compress(rows)
    var objects: Array!{u8}
    addStreamObject(&objects, 5, "/Type /XObject /Subtype /Image /Width 8 /Height 4 /ImageMask true /BitsPerComponent 1 /Decode [1 0] /Filter /FlateDecode", samples.toSlice())
    addObject(&objects, 6, "<< /Type /ExtGState /ca 0.5 >>")
    let content = "q 1 0 0 rg 32 0 0 16 4 4 cm /M Do Q q 0 1 0 rg 32 0 0 16 42 4 cm /M Do Q q /Half gs 0 0 1 rg 32 0 0 16 82 4 cm /M Do Q"
    let bytes = singlePagePdf("/XObject << /M 5 0 R >> /ExtGState << /Half 6 0 R >>", cast(const [..] u8, content), objects.toSlice())
    var source = expect Document.decode(bytes.toSlice())
    let page = source.editPage(0)
    let red = Color.fromRgb(255, 0, 0)
    let green = Color.fromRgb(0, 255, 0)
    Swag.require(page.items.count == 3)
    Swag.require(page.items[0].image.encoded().stencilTint == red.argb)
    Swag.require(page.items[1].image.encoded().stencilTint == green.argb)
    Swag.require(not page.items[2].image.encoded().stencilTint)

    // Group opacity can change after two items have taken references to the same image.
    var copy = page.items[0]
    copy.fillColor = Color.fromArgb(127, 255, 255, 255)
    copy.transform.tx += 40
    copy.transform.ty += 40
    page.appendItem(#move copy)

    let saved = expect source.encode()
    let restored = expect Document.decode(saved.toSlice())
    let result = &restored.pages[0]
    Swag.require(result.items.count == 4)
    Swag.require(result.items[0].image.encoded().stencilTint == red.argb)
    Swag.require(result.items[1].image.encoded().stencilTint == green.argb)
    Swag.require(result.items[0].image.encoded().invertedSamples == 1)
    Swag.require(Slice.equals(result.items[0].image.encoded().bytes.toSlice(), samples.toSlice()))
    Swag.require(not result.items[2].image.encoded().stencilTint and not result.items[3].image.encoded().stencilTint)
    for i in 2
    {
        let before = unwrap page.items[i].imageValue()
        let after = unwrap result.items[i].imageValue()
        Swag.require(before.pixelFormat == after.pixelFormat)
        Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
    }
}
