#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// A long text opens on its first blocks, in the markup of the whole text.
#test
{
    let path = longOdtText(styles: """<styles><page-layout-properties page-width="21cm" page-height="29.7cm" margin-left="2cm" margin-right="2cm"/><style name="Body" family="paragraph"><text-properties font-size="11pt" font-weight="bold"/></style></styles>""")
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let opening  = expect Odt.Document.loadOpening(path)
    let text     = odtOpeningText(ref opening)
    Swag.require(Utf8.startsWith(document.html, text))
    Swag.require(Utf8.endsWith(text, "</p>") and Utf8.contains(text, "Paragraph 60 goes on"))
    Swag.require(opening.html.count * 10 < document.html.count)
    Swag.require(opening.readingWidth == document.readingWidth and opening.readingHeight == document.readingHeight)
}

// Whatever part of a text is read, its opening is how the whole text begins.
#test
{
    var openings = 0_u32
    for name in ["christmas-carol", "column-flow", "columns", "frame-offsets", "frames", "image", "lists", "marks/marks", "master-pages", "next-masters", "review", "sample", "table-columns", "table-layout", "tables/complex", "text-sections"]
    {
        let path     = scopeTestFixturePath(Format.toString("odt/%.odt", name))
        let document = expect Odt.Document.load(path)
        let archive  = expect Archive.Zip.load(path)
        let size     = archive.tryFindEntry("content.xml")!.uncompressedSize
        for step in 1_u64 until 40
        {
            let opening = expect Odt.Document.loadOpeningWithin(path, [size * step / 40])
            if not opening.html.isEmpty()
            {
                Swag.require(Utf8.startsWith(document.html, odtOpeningText(ref opening)))
                openings += 1
            }
        }
    }

    Swag.require(openings > 100)
}

// A text that is read whole at once has no opening, and neither has one that starts with a block without an end in sight.
#test
{
    Swag.require((expect Odt.Document.loadOpening(scopeTestFixturePath("odt/sample.odt"))).html.isEmpty())

    var rows: String
    for i in 9000
    {
        rows += Format.toString("<table:table-row><table:table-cell><text:p>The text of the only cell of row %</text:p></table:table-cell></table:table-row>", i)
    }

    let path = odtTestPackage(Format.toString("<table:table>%</table:table>", rows))
    defer discard catch File.delete(path)
    Swag.require((expect Odt.Document.loadOpeningWithin(path, [128 * 1024])).html.isEmpty())
}

// The opening stops ahead of a comment whose range can go on past what it reads.
#test
{
    let path = longOdtText("""<text:p>Commented <office:annotation office:name="far"><text:p>A remark</text:p></office:annotation>text</text:p>""")
    defer discard catch File.delete(path)
    let opening = expect Odt.Document.loadOpening(path)
    Swag.require(Utf8.endsWith(odtOpeningText(ref opening), "Paragraph 3 of the first page</span></p>"))
}

// The reader shows the opening while the whole text is read, and ends on the whole text.
#test
{
    let path = longOdtText()
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, true)
    window.openFile(path)
    completeViewerWindowClassification(ref host, window)
    let panel = assume cast(*Odt.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref panel.opening)
    if panel.load.isPending()
    {
        Swag.require(panel.view!.isLoading() and panel.view.headings().count == 1)
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(not panel.view!.isLoading() and panel.document.paragraphs > 9000)
    Swag.require(panel.view.headings().count == 2 and
                 panel.outline!.headings.count == 2 and
                 window.instances[window.activeChoiceIndex].failureReason.isEmpty())
}
