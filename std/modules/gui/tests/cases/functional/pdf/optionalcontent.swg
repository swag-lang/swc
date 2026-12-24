using Core, Pixel, Pdf

// The default screen configuration hides a marked section, its nested sections, a membership
// requiring every group, and a form with its own optional content group. The painted samples
// match Poppler at 72 DPI. The independent text-only reader returns exactly the displayed index.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("synthetic-optional-content.pdf"))
    let layers = reader.loadInventory().layers
    Swag.require(layers.count == 2 and layers[0].visible and not layers[1].visible)

    var page        = expect reader.loadPage(0)
    let visibleText = TextIndex.build(ref page, includeRuns: false).text
    let searchText  = expect reader.loadPageText(0)
    Swag.require(searchText == visibleText)
    Swag.require(Utf8.contains(searchText.toString(), "Visible block"))
    Swag.require(Utf8.contains(searchText.toString(), "Before"))
    Swag.require(Utf8.contains(searchText.toString(), "After"))
    Swag.require(Utf8.contains(searchText.toString(), "Stored OCR"))
    Swag.require(not Utf8.contains(searchText.toString(), "Hidden"))
    Swag.require(not Utf8.contains(searchText.toString(), "123456789"))

    // Hidden text still advances the text matrix before its visible successor.
    var afterX: f32
    for ref item in page.items where item.kind == .Text and item.textValue() == "After"
    {
        afterX = item.transform.tx
    }

    Swag.require(afterX > 105)
    let image = expect reader.renderPage(0)
    Swag.require(image.pixelColor(20, 30) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(60, 30) == Color.fromArgb(0xFF0000FF))
    Swag.require(image.pixelColor(100, 30) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(140, 30) == Color.fromArgb(Argb.White))
}
