#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

#test
{
    var document = Document.create()
    document.metadata.title = "Mixed blank PDF pages"
    document.addPage(Page.create(120, 80))

    var body = Page.create(121, 80)
    body.addText("Body", 10, 10, 12)
    document.addPage(#move body)

    var emptyText = Page.create(122, 80)
    emptyText.addText("", 10, 10, 12)
    document.addPage(#move emptyText)
    document.addPage(Page.create(123, 80))

    let bytes  = #move expect document.encode()
    var parser = PdfParser{bytes: bytes.toSlice()}
    var metadata: Metadata
    var pages:    Array!{PageSource}
    expect indexDocument(ref parser, ref metadata, ref pages)
    Swag.require(pages.count == 4 and metadata.title == document.metadata.title)
    Swag.require(parser.dict(pages[0].objectId, "Contents") == InvalidNode)
    Swag.require(parser.dict(pages[1].objectId, "Contents") != InvalidNode)
    Swag.require(parser.dict(pages[2].objectId, "Contents") != InvalidNode)
    Swag.require(parser.dict(pages[3].objectId, "Contents") == InvalidNode)

    let reopened = #move expect Document.decode(bytes.toSlice())
    Swag.require(reopened.pages.count == 4)
    for page, index in reopened.pages
    {
        Swag.require(page.width == 120 + cast(f32, index))
    }

    Swag.require(reopened.pages[0].items.isEmpty() and reopened.pages[3].items.isEmpty())
    Swag.require(reopened.pages[1].items[0].textValue() == "Body")
}
