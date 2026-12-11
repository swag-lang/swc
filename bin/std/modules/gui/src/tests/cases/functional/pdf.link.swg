#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

private func linkFixture()->Array!{u8}
{
    var bytes: #returntype
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R /URI << /Base (https://example.test/) >> /Names << /Dests 5 0 R >> /Dests << /loop << /D /loop >> >> >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /CropBox [10 20 210 120] /Rotate 90 /Annots [6 0 R 7 0 R 8 0 R 9 0 R 10 0 R 11 0 R] >>")
    addObject(ref bytes, 4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 500 350] /CropBox [100 60 400 260] /Rotate 270 >>")
    addObject(ref bytes, 5, "<< /Names [(chapter) [4 0 R /XYZ 120 220 null]] >>")
    addObject(ref bytes, 6, "<< /Type /Annot /Subtype /Link /Rect [55 42 20 30] /A << /S /URI /URI (articles/a(1)) >> >>")
    addObject(ref bytes, 7, "<< /Type /Annot /Subtype /Link /Rect [20 50 55 60] /A << /S /GoTo /D (chapter) >> >>")
    addObject(ref bytes, 8, "<< /Type /Annot /Subtype /Link /Rect [20 65 55 75] /Dest [4 0 R /XYZ 140 210 null] >>")
    addObject(ref bytes, 9, "<< /Type /Annot /Subtype /Link /Rect [20 80 55 90] /A << /S /Launch >> >>")
    addObject(ref bytes, 10, "<< /Type /Annot /Subtype /Link /Rect [(bad) 80 55 90] /Dest [4 0 R /Fit] >>")
    addObject(ref bytes, 11, "<< /Type /Annot /Subtype /Link /Rect [20 95 55 105] /Dest /loop >>")
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))
    return bytes
}

// Links can be read independently, and supported targets survive a full document rewrite.
#test
{
    let source   = linkFixture()
    let fileName = Testing.tempFilePath("pdf-link-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, source.toSlice())

    var reader = expect Reader.open(fileName)
    let links  = expect reader.loadPageLinks(0)
    Swag.require(links.count == 5)
    Swag.require(links[0].kind == .Uri and links[0].uri == "articles/a(1)")
    Swag.require(links[0].bounds == Math.Rectangle{10, 10, 12, 35})
    Swag.require(links[1].kind == .Page and links[1].pageIndex == 1 and links[1].position == Math.Point{40, 280})
    Swag.require(links[2].kind == .Page and links[2].pageIndex == 1 and links[2].position == Math.Point{50, 260})
    Swag.require(links[3].kind == .Unsupported and links[4].kind == .Unsupported)
    Swag.require((expect reader.loadPageLinks(1)).isEmpty())

    Swag.require((expect reader.loadPage(0)).links.isEmpty())
    let annotated = expect reader.loadPage(0, includeLinks: true)
    Swag.require(annotated.links.count == links.count and annotated.links[1].position == links[1].position)
    let document = expect Document.load(fileName)
    Swag.require(document.uriBase == "https://example.test/" and document.pages[0].links.count == links.count)
    let output  = expect document.encode()
    let decoded = expect Document.decode(output.toSlice())
    Swag.require(decoded.uriBase == document.uriBase and decoded.pages[0].links.count == 3)
    for ref link, index in decoded.pages[0].links
    {
        let expected = ref links[index]
        Swag.require(link.kind == expected.kind and link.bounds == expected.bounds and link.uri == expected.uri)
        Swag.require(link.pageIndex == expected.pageIndex and link.position == expected.position)
    }
}

// Authored URI strings are literal data. Local destinations track page removal.
#test
{
    var source = Document.create()
    var first  = Page.create(300, 240)
    const Uri = "https://example.test/a(1)\\b?q=100%25"
    first.addUriLink({3, 5, 100, 25}, Uri)
    first.addPageLink({3, 40, 100, 25}, 1)
    first.addPageLink({3, 70, 100, 25}, 3, {30, 45})
    source.addPage(#move first)
    source.addPage(Page.create(310, 250))
    source.addPage(Page.create(320, 260))
    source.addPage(Page.create(330, 270))
    source.removePage(1)
    Swag.require(source.pages.count == 3 and source.pages[1].width == 320 and source.pages[2].width == 330)

    let fileName = Testing.tempFilePath("pdf-authored-link-", ".pdf")
    defer discard catch File.delete(fileName)
    expect source.save(fileName)
    let result = expect Document.load(fileName)
    let links  = result.pages[0].links
    Swag.require(links.count == 2)
    Swag.require(links[0].kind == .Uri and
                 links[0].uri == Uri and
                 links[0].bounds == Math.Rectangle{3, 5, 100, 25})
    Swag.require(links[1].kind == .Page and links[1].pageIndex == 2 and links[1].position == Math.Point{30, 45})
}
