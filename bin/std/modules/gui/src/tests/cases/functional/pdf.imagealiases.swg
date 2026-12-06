#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A shared image object has one resource name on each page, with that page's local index.
#test
{
    let red    = Image.create(1, 1, .RGB8, [255_u8, 0, 0])
    let blue   = Image.create(1, 1, .RGB8, [0_u8, 0, 255])
    var source = Document.create()
    var first  = Page.create(40, 20)
    first.addImage(red, 0, 0, 10, 10)
    first.addImage(blue, 10, 0, 10, 10)
    first.addImage(red, 20, 0, 10, 10)
    source.addPage(#move first)

    var second = Page.create(40, 20)
    second.addImage(blue, 0, 0, 10, 10)
    second.addImage(red, 10, 0, 10, 10)
    second.addImage(blue, 20, 0, 10, 10)
    source.addPage(#move second)

    let bytes = expect source.encode()
    Swag.require(Utf8.indexOf(cast(string, bytes.toSlice()), " /Im2 ") == Swag.U64.Max)
    let decoded = expect Document.decode(bytes.toSlice())
    Swag.require(decoded.pages.count == 2)
    for ref page, pageIndex in decoded.pages
    {
        Swag.require(page.items.count == 3)
        for ref item, itemIndex in page.items
        {
            let image = unwrap item.imageValue()
            let color = (pageIndex + itemIndex) % 2 == 0 ? Color.fromRgb(255, 0, 0) : Color.fromRgb(0, 0, 255)
            Swag.require(image.pixelColor(0, 0) == color)
        }
    }
}
