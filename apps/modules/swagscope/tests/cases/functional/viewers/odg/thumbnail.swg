#global private

using Core, Gui, Viewers

// Draw and Flat Draw retain authored labels from the first page of the real two-page fixtures.
#test
{
    let thumbnail = unwrap Odg.viewerPlugin().thumbnail
    for fixture in ["odg/shapes.odg", "fodg/shapes.fodg"]
    {
        let path    = scopeTestFixturePath(fixture)
        let drawing = expect Odg.loadPreviewDrawing(path)
        Swag.require(drawing.slides.count == 1)
        let labels = drawing.slides[0].readingHtml()
        Swag.require(Utf8.contains(labels, "Rectangle") and Utf8.contains(labels, "Draw text frame"))
        Swag.require(not Utf8.contains(labels, "Page two"))
        let image = expect thumbnail(path, 96)
        Swag.require(image.isValid() and Math.max(image.width, image.height) == 96)
        let scale = 96.0 / Math.max(drawing.width, drawing.height)
        Swag.require(Math.abs(cast(f32, image.width) - drawing.width * scale) < 1.1 and
                     Math.abs(cast(f32, image.height) - drawing.height * scale) < 1.1,
                     Format.toString("%: expected the authored page aspect, got % x %", fixture, image.width, image.height))
    }
}

// A drawing made of positioned shapes has a content thumbnail even without any text.
#test
{
    const Styles = """
                   <office:document-styles>
                     <office:automatic-styles>
                       <style:style style:name="solid" style:family="graphic">
                         <style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/>
                       </style:style>
                     </office:automatic-styles>
                   </office:document-styles>
                   """
    const Shape  = """<draw:rect draw:style-name="solid" svg:x="2cm" svg:y="2cm" svg:width="8cm" svg:height="6cm"/>"""
    let file = odgTestPackage(Shape, Styles)
    defer discard catch File.delete(file)

    var service: ThumbnailService
    let image = expect service.render(file)
    Swag.require(image.width == 320 and image.height == 240)
    let fill = image.pixelColor(70, 50)
    Swag.require(fill.r == 0x21 and fill.g == 0x6A and fill.b == 0x56)
}

// Image-only Draw and Flat Draw thumbnails retain the embedded map from the opening page.
#test
{
    let thumbnail = unwrap Odg.viewerPlugin().thumbnail
    for fixture in ["odg/sample.odg", "fodg/sample.fodg"]
    {
        let path    = scopeTestFixturePath(fixture)
        let drawing = expect Odg.loadPreviewDrawing(path)
        Swag.require(drawing.slides.count == 1)
        let shapes = drawing.slides[0].shapes
        Swag.require(shapes.count == 1 and
                     shapes[0].picture and
                     Utf8.contains(shapes[0].html, "data:image/png;base64,"))

        let image = expect thumbnail(path, 96)
        Swag.require(image.isValid() and Math.max(image.width, image.height) == 96)
        var riverPixels: u32
        for y in image.height
        {
            for x in image.width
            {
                let color = image.pixelColor(x, y)
                if color.r < 160 and color.b > 170
                {
                    riverPixels += 1
                }
            }
        }

        Swag.require(riverPixels >= 16, "the preview should show the blue river in the embedded map")
    }
}

// Unbalanced flat XML after a readable first page cannot produce a content thumbnail.
#test
{
    let path = Testing.tempFilePath("scope-flat-draw-preview-", ".fodg")
    defer discard catch File.delete(path)
    var content = expect File.readAllText(scopeTestFixturePath("fodg/shapes.fodg"))
    content += "<extra>"
    discard expect File.writeAllText(path, content)
    let thumbnail = unwrap Odg.viewerPlugin().thumbnail
    let image     = expect thumbnail(path, 96)
    Swag.require(not image.isValid())
}

// Later pages can exceed the normal drawing's object budget without loading into the card.
#[Swag.TestTag("stress")]
#test
{
    var pages: StrConv.StringBuilder
    pages.appendString("""<draw:page><draw:rect><text:p>First label</text:p></draw:rect></draw:page><draw:page>""")
    for 2049
    {
        pages.appendString("""<draw:rect svg:width="1cm" svg:height="1cm"/>""")
    }

    pages.appendString("</draw:page>")
    let path = odgTestPackage(pages.moveToString(), rawPages: true)
    defer discard catch File.delete(path)
    var error: Swag.Error
    discard catch Odg.load(path) into error
    Swag.require(error.value() is Errors.OverflowError)
    let drawing = expect Odg.loadPreviewDrawing(path)
    Swag.require(drawing.slides.count == 1 and Utf8.contains(drawing.slides[0].readingHtml(), "First label"))
}
