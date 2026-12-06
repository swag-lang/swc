#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Identical local image names in different forms select those forms' own resources.
#test
{
    const ImageDictionary = "/Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 8 /ColorSpace /DeviceRGB"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, ImageDictionary, [255_u8, 0, 0])
    addStreamObject(ref objects, 6, ImageDictionary, [0_u8, 0, 255])
    let marks = "q 8 0 0 8 0 0 cm /I Do Q q 8 0 0 8 8 0 cm /I Do Q"
    addStreamObject(ref objects, 7, "/Type /XObject /Subtype /Form /BBox [0 0 16 8] /Resources << /XObject << /I 5 0 R >> >>", cast([..] const u8, marks))
    addStreamObject(ref objects, 8, "/Type /XObject /Subtype /Form /BBox [0 0 16 8] /Resources << /XObject << /I 6 0 R >> >>", cast([..] const u8, marks))
    let resources = "/XObject << /A 7 0 R /B 8 0 R /LongImageName 6 0 R >>"
    let content   = "/A Do q 1 0 0 1 30 0 cm /B Do Q q 1 0 0 1 60 0 cm /A Do Q q 8 0 0 8 90 0 cm /LongImageName Do Q"
    let bytes     = singlePagePdf(resources, cast([..] const u8, content), objects.toSlice())
    let document  = expect Document.decode(bytes.toSlice())
    let page      = ref document.pages[0]
    const Red    = Color.fromRgb(255, 0, 0)
    const Blue   = Color.fromRgb(0, 0, 255)
    const colors = [Red, Red, Blue, Blue, Red, Red, Blue]
    Swag.require(page.items.count == colors.count)
    for ref item, index in page.items
    {
        let image = unwrap item.imageValue()
        Swag.require(image.pixelColor(0, 0) == colors[index])
    }
}
