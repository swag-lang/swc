#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

#test
{
    var document = Document.create()
    for index in 4
    {
        document.addPage(Page.create(240 + cast(f32, index), 160))
    }

    document.outline.add({title: "Chapitre (夏 🌞)", pageIndex: 1, position: {10, 12}})
    document.outline.add({title: "Options", level: 2, pageIndex: 2, expanded: false})
    document.outline.add({title: "Details", level: 3, pageIndex: 3, position: {5, 17}})
    document.outline.add({title: "", level: 2, pageIndex: 0})
    document.outline.add({title: "Index", pageIndex: 3})
    let bytes    = #move expect document.encode()
    var restored = #move expect Document.decode(bytes.toSlice())
    Swag.require(restored.outline.count == 5)
    for ref entry, index in restored.outline
    {
        let source = ref document.outline[index]
        Swag.require(entry.title == source.title and
                     entry.level == source.level and
                     entry.pageIndex == source.pageIndex and
                     entry.expanded == source.expanded and
                     entry.position.x == source.position.x and
                     entry.position.y == source.position.y)
    }

    var parser = PdfParser{bytes: bytes.toSlice()}
    var metadata: Metadata
    var pages:    Array!{PageSource}
    expect indexDocument(ref parser, ref metadata, ref pages)
    let root    = parser.dict(parser.catalogId, "Outlines")
    let chapter = parser.dict(root, "First")
    let options = parser.dict(chapter, "First")
    Swag.require(parser.integer(parser.dict(root, "Count")) == 4)
    Swag.require(parser.integer(parser.dict(chapter, "Count")) == 2)
    Swag.require(parser.integer(parser.dict(options, "Count")) == -1)
    Swag.require(parser.dict(options, "Parent") == chapter)
    Swag.require(parser.dict(parser.dict(options, "Next"), "Prev") == options)

    restored.removePage(1)
    let updated  = #move expect restored.encode()
    let reopened = #move expect Document.decode(updated.toSlice())
    Swag.require(reopened.pages.count == 3 and reopened.pages[1].width == 242)
    Swag.require(reopened.outline[0].pageIndex == Swag.U64.Max and reopened.outline[0].title == restored.outline[0].title)
    Swag.require(reopened.outline[1].pageIndex == 1 and reopened.outline[2].pageIndex == 2)
    Swag.require(reopened.outline[3].pageIndex == 0 and reopened.outline[4].pageIndex == 2)
}
