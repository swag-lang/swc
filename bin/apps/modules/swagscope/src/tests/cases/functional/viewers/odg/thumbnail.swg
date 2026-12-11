#global if #command == Swag.CompilerCommand.Test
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
        Swag.require(image.isValid() and image.height == 96 and image.width < image.height)
    }
}

// Image-only drawings keep the neutral preview and never load embedded pictures for their labels.
#test
{
    let thumbnail = unwrap Odg.viewerPlugin().thumbnail
    for fixture in ["odg/sample.odg", "fodg/sample.fodg"]
    {
        let path    = scopeTestFixturePath(fixture)
        let drawing = expect Odg.loadPreviewDrawing(path)
        Swag.require(drawing.slides.count == 1)
        for shape in drawing.slides[0].shapes
        {
            Swag.require(not shape.picture and not Utf8.contains(shape.html, "data:image"))
        }

        let image = expect thumbnail(path, 96)
        Swag.require(not image.isValid())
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
