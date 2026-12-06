#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A saved page shares an even-odd clip between marks and restores the surrounding stroke.
#test
{
    let content        = "0 0 1 RG 2 w 6 94 m 144 94 l S "
    let clip           = "q 15 15 95 70 re W n 10 10 110 80 re 32 28 30 33 re W* n 0 1 0 RG 7 w 9 44 m 160 44 l S 0 0 1 rg 5 5 130 24 re f Q "
    let tail           = "0 1 0 RG 7 w 8 8 m 140 8 l S"
    var stream: String = content
    stream += clip
    stream += tail
    let bytes    = singlePagePdf("", cast([..] const u8, stream.toString()), cast([..] const u8, ""), "[0 0 160 100]")
    var source   = expect Document.decode(bytes.toSlice())
    let encoded  = expect source.encode()
    var restored = expect Document.decode(encoded.toSlice())
    let page     = restored.editPage(0)
    Swag.require(page.items.count == 4)
    Swag.require(page.items[1].clipPath != InvalidClipPath)
    Swag.require(page.items[1].clipPath == page.items[2].clipPath)
    Swag.require(page.items[3].clipPath == InvalidClipPath and not page.items[3].hasClip)
    Swag.require(page.items[3].itemStrokeColor() == Color.fromRgb(0, 255, 0))
    Swag.require(page.items[3].strokeWidth == 7)

    let before = expect source.editPage(0).render({scale: 1})
    let after  = expect page.render({scale: 1})
    Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
}

// A shape clip follows an image after it has been stored in the image's unit square.
#test
{
    let red:     [12] u8 = [255, 0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0]
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8", red)
    let content   = "q 15 20 m 98 15 l 74 75 l 20 57 l h W n 100 0 0 80 10 8 cm /Im0 Do Q"
    let bytes     = singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), objects.toSlice())
    var source    = expect Document.decode(bytes.toSlice())
    let page      = source.editPage(0)
    var transform = page.items[0].itemTransform()
    transform.tx += 10
    page.setItemTransform(0, transform)
    let encoded  = expect source.encode()
    var restored = expect Document.decode(encoded.toSlice())
    let before   = expect page.render({scale: 1})
    let after    = expect restored.editPage(0).render({scale: 1})
    Swag.require(before.pixelColor(20, 54) == after.pixelColor(20, 54))
    Swag.require(before.pixelColor(47, 57) == after.pixelColor(47, 57))
    Swag.require(after.pixelColor(20, 54) == Color.fromArgb(Argb.White))
    Swag.require(after.pixelColor(47, 57) == Color.fromRgb(255, 0, 0))
}
