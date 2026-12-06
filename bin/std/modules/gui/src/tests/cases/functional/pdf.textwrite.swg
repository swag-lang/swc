#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A shared text object still gives each run its own matrix and keeps its visibility and face.
#test
{
    var page  = Page.create(220, 160)
    let black = Color.fromArgb(Argb.Black)
    let red   = Color.fromRgb(255, 0, 0)
    page.addText("one", 10, 10, 12, black, font: .Helvetica)
    page.addText("two", 60, 10, 12, black, font: .Helvetica)
    page.addText("hidden", 20, 40, 12, black, font: .Helvetica)
    page.addText("OCR", 75, 40, 12, black, font: .Helvetica)
    page.itemAt(2).invisibleText = true
    page.itemAt(3).invisibleText = true
    page.addText("red", 10, 70, 18, red, font: .Courier)

    var shape: LinePathList
    let path = shape.newPath()
    path.start(8, 92)
    path.lineTo(110, 92)
    page.addPath(shape, stroke: true, fill: false)
    page.addText("last", 20, 110, 18, red, font: .Courier)

    var document = Document.create()
    document.addPage(#move page)
    let bytes    = expect document.encode()
    let restored = expect Document.decode(bytes.toSlice())
    let result   = ref restored.pages[0]
    Swag.require(result.items.count == 7)
    Swag.require(result.items[0].textValue() == "one" and result.items[0].itemTransform().tx == 10)
    Swag.require(result.items[1].textValue() == "two" and result.items[1].itemTransform().tx == 60)
    Swag.require(result.items[2].invisibleText and result.items[3].invisibleText)
    Swag.require(not result.items[4].invisibleText and result.items[4].standardFont == .Courier)
    Swag.require(result.items[5].kind == .Path and result.items[5].hasStroke)
    Swag.require(result.items[6].textValue() == "last" and result.items[6].itemFillColor() == red)
}
