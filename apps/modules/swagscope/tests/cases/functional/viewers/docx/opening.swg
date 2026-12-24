#global private

using Core, Gui, Viewers

private const Paragraph = """<w:p><w:pPr><w:spacing w:before="120" w:after="80"/><w:jc w:val="both"/></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">Paragraph % </w:t></w:r><w:r><w:rPr><w:i/><w:sz w:val="26"/></w:rPr><w:t>keeps the text of a long report going, word after word, so that the opening of the document covers its first screens.</w:t></w:r></w:p>"""

private func openingOf(path: string)->Docx.Document
{
    defer discard catch File.delete(path)
    return expect Docx.Document.loadOpening(path)
}

// The opening of a long document is the beginning of its whole text, in the same page.
#test
{
    const Cases: [3] string = [
        Paragraph,
        """<w:sdt><w:sdtContent><w:p><w:r><w:t>Entry % of a list of several thousand controls that hold one paragraph each.</w:t></w:r></w:p></w:sdtContent></w:sdt><w:p><w:r><w:t>A paragraph between two content controls, as an ordinary part of the text of this document. It is long enough to reach the size of a long document soon.</w:t></w:r></w:p>""",
        """<w:tbl><w:tblPr><w:tblW w:w="5000" w:type="pct"/></w:tblPr><w:tr><w:tc><w:p><w:r><w:t>Row %</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>A cell whose table is never cut in two</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p><w:r><w:t>A paragraph after the table, with enough words in it to be a line of the text of the document.</w:t></w:r></w:p>"""]
    for blocks in Cases
    {
        let path    = longWordDocument(blocks)
        let whole   = expect Docx.Document.load(path)
        let opening = openingOf(path)
        Swag.require(opening.html.count > 12 * 1024 and opening.html.count < whole.html.count / 4)
        Swag.require(opening.pageWidth == whole.pageWidth and opening.pageHeight == whole.pageHeight)
        Swag.require(opening.usePaperColors == whole.usePaperColors)

        let body = Utf8.lastIndexOf(opening.html, "</div></div></body>")
        Swag.require(body != Swag.U64.Max)
        Swag.require(Utf8.startsWith(whole.html, opening.html.toString()[until body]))
    }
}

// A document that is short, or whose rest can change how its beginning looks, is only read whole.
#test
{
    Swag.require((expect Docx.Document.loadOpening(scopeTestFixturePath("docx/sample.docx"))).html.isEmpty())

    // The first colored text gives the page of a document without styles the colors of paper.
    let colored = """<w:p><w:r><w:rPr><w:color w:val="C00000"/></w:rPr><w:t>Red</w:t></w:r></w:p>"""
    Swag.require(openingOf(longWordDocument(Paragraph, last: colored)).html.isEmpty())

    // Notes are placed on complete sheets, and nothing says where the sheets of this one end.
    let note = """<w:p><w:r><w:footnoteReference w:id="2"/></w:r></w:p>"""
    Swag.require(openingOf(longWordDocument(Paragraph, last: note)).html.isEmpty())

    // One table holds the whole text, and is never cut.
    const Row = """<w:tr><w:tc><w:p><w:r><w:t>Row % of the only table of this document, whose cells hold all of its text.</w:t></w:r></w:p></w:tc></w:tr>"""
    Swag.require(openingOf(longWordDocument(Row, first: "<w:tbl>", last: "</w:tbl>", copies: 9000)).html.isEmpty())
}

// The page of a long document shows its opening, then the whole document, under the same view.
#test
{
    let path = longWordDocument(Paragraph)
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false, 900, 600)
    let page   = assume cast(*Docx.Panel, window.currentView)
    for 10_000 where page.view!.isLoading()
    {
        Swag.drainWork()
        host.pump()
    }

    Swag.require(not page.load.isPending() and not page.opening.isPending())
    Swag.require(page.document.paragraphs == 2500)

    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(unwrap window.instances[window.activeChoiceIndex].collectMatches, "Paragraph 2499", ref matches)
    Swag.require(matches.count == 1)
}

// Nothing is printed from a document that is still being read.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("docx/sample.docx"), false)
    let page   = assume cast(*Docx.Panel, window.currentView)
    Swag.require(window.printView() == page)

    var release = Sync.Event.create()
    page.load.start(func|ref release|()->Docx.Document fail
    {
        Swag.require(try release.waitFor(30_s))
        return {}
    },
                    page)
    Swag.require(not window.printView())
    release.signal()
    completeViewerBackgroundLoad(ref host, ref page.load)
    Swag.require(window.printView() == page)
}
