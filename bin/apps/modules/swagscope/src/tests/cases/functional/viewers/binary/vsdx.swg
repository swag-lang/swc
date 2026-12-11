#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

private const DrawingUri = "http://schemas.microsoft.com/office/visio/2012/main"
private const OpcUri     = "http://schemas.openxmlformats.org/package/2006/relationships"
private const RelUri     = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

private func vsdxFixture(pages, relationships, contents: string)->Array!{u8}
{
    const Types         = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Override PartName="/visio/document.xml" ContentType="application/vnd.ms-visio.drawing.main+xml"/>
          <Override PartName="/visio/pages/pages.xml" ContentType="application/vnd.ms-visio.pages+xml"/>
        </Types>
        """
    const Root          = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="document" Type="http://schemas.microsoft.com/visio/2010/relationships/document" Target="visio/document.xml"/>
        </Relationships>
        """
    const DocumentLinks = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="pages" Type="http://schemas.microsoft.com/visio/2010/relationships/pages" Target="pages/pages.xml"/>
        </Relationships>
        """
    const PageLinks     = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="image" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/image.xml"/>
          <Relationship Id="site" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.invalid/drawing" TargetMode="External"/>
        </Relationships>
        """
    const Omitted       = """
        <PageContents xmlns="http://schemas.microsoft.com/office/visio/2012/main">
          <Shapes><Shape><Text>Omitted resource content</Text></Shape></Shapes>
        </PageContents>
        """
    let document = Format.toString("""<VisioDocument xmlns="%"/>""", DrawingUri)
    let manifest = Format.toString("""<Pages xmlns="%" xmlns:rel="%">%</Pages>""", DrawingUri, RelUri, pages)
    let links    = Format.toString("""<Relationships xmlns="%">%</Relationships>""", OpcUri, relationships)
    let page     = Format.toString("""<PageContents xmlns="%">%</PageContents>""", DrawingUri, contents)
    return storedZipBytes([
        {name: "[Content_Types].xml",                bytes: cast([..] const u8, Types)},
        {name: "_rels/.rels",                        bytes: cast([..] const u8, Root)},
        {name: "visio/document.xml",                 bytes: cast([..] const u8, document)},
        {name: "visio/_rels/document.xml.rels",      bytes: cast([..] const u8, DocumentLinks)},
        {name: "visio/pages/pages.xml",              bytes: cast([..] const u8, manifest)},
        {name: "visio/pages/_rels/pages.xml.rels",   bytes: cast([..] const u8, links)},
        {name: "visio/pages/drawing.xml",            bytes: cast([..] const u8, page)},
        {name: "visio/pages/external.xml",           bytes: cast([..] const u8, Omitted)},
        {name: "visio/wrong.xml",                    bytes: cast([..] const u8, Omitted)},
        {name: "visio/media/image.xml",              bytes: cast([..] const u8, Omitted)},
        {name: "visio/pages/_rels/drawing.xml.rels", bytes: cast([..] const u8, PageLinks)}])
}

private func visioRowCount(report: *const Binary.Report, label: string, value: string = "")->u64
{
    var count = 0_u64
    for ref row in report.rows where row.label == label and (not value.count or row.value == value)
    {
        count += 1
    }

    return count
}

// North Basin follows the page manifest even when the ZIP stores the second page first.
#test
{
    let path  = scopeTestFixturePath("qualification/vsdx/north-basin.vsdx")
    let texts = Binary.texts()
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.kind == .Zip and doc.report.formatName == "VSDX")
    Swag.require(doc.previews.isEmpty())
    let report   = doc.report.toText()
    let overview = Utf8.indexOf(report, "Overview")
    let basin    = Utf8.indexOf(report, "North Basin")
    let detail   = Utf8.indexOf(report, "Sample detail")
    let reeds    = Utf8.indexOf(report, "Reed bed")
    Swag.require(overview < basin and basin < detail and detail < reeds and reeds < report.count)
    Swag.require(visioRowCount(ref doc.report, texts.visio_Pages, "2") == 1)
    Swag.require(visioRowCount(ref doc.report, texts.visio_OmittedShapes, "1") == 2)
    Swag.require(visioRowCount(ref doc.report, texts.visio_OmittedResources, "0") == 2)

    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring() and explorer.listing.isArchive)
    window.setFileViewer(path, "archive", "binary")
    defer window.setFileViewer(path, "binary", "archive")
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Binary.Panel)
    let binary = assume cast(*Binary.Panel, window.currentView)
    binary.loadTask.wait()
    host.fireTimers()
    Swag.require(binary.doc.report.formatName == "VSDX")
}

// External, out-of-directory, and wrong-namespace references leave their pages unexpanded.
#test
{
    const Pages   = """
        <Page Name="External"><Rel rel:id="remote"/></Page>
        <Page Name="Outside the pages directory"><Rel rel:id="escape"/></Page>
        <Page Name="Foreign binding"><Rel xmlns:rel="urn:other" rel:id="main"/></Page>
        <Page NameU="Available"><Rel rel:id="main"/></Page>
        """
    const Links   = """
        <Relationship Id="remote" Type="http://schemas.microsoft.com/visio/2010/relationships/page" Target="external.xml" TargetMode="External"/>
        <Relationship Id="escape" Type="http://schemas.microsoft.com/visio/2010/relationships/page" Target="../wrong.xml"/>
        <Relationship Id="main" Type="http://schemas.microsoft.com/visio/2010/relationships/page" Target="drawing.xml"/>
        """
    const Content = """
        <Shapes><Shape><Text>Visible parent</Text>
          <Shapes><Shape><Text>Visible child</Text></Shape></Shapes>
        </Shape><foreign:Shape xmlns:foreign="urn:other"><Text>Foreign label</Text></foreign:Shape></Shapes>
        """
    let path = Testing.tempFilePath("scope-visio-omissions-", ".vsdx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, vsdxFixture(Pages, Links, Content).toSlice())

    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "VSDX")
    let texts = Binary.texts()
    let rows  = doc.report.toText()
    Swag.require(visioRowCount(ref doc.report, texts.visio_InvalidPage) == 3)
    Swag.require(visioRowCount(ref doc.report, "Available") == 1)
    Swag.require(visioRowCount(ref doc.report, texts.visio_ShapeLabel, "Visible parent") == 1)
    Swag.require(visioRowCount(ref doc.report, texts.visio_ShapeLabel, "Visible child") == 1)
    Swag.require(visioRowCount(ref doc.report, texts.visio_OmittedShapes, "2") == 1)
    Swag.require(visioRowCount(ref doc.report, texts.visio_OmittedResources, "2") == 1)
    Swag.require(not Utf8.contains(rows, "Omitted resource content") and not Utf8.contains(rows, "Foreign label"))
}

// Pages and labels stop at their limits, and repeated bounded parts exhaust the document budget.
#test
{
    const Link = """<Relationship Id="main" Type="http://schemas.microsoft.com/visio/2010/relationships/page" Target="drawing.xml"/>"""
    var pages: String
    for index in 33
    {
        pages += Format.toString("""<Page Name="Drawing %"><Rel rel:id="main"/></Page>""", index + 1)
    }

    var content: String = "<Shapes>"
    for index in 18
    {
        content += Format.toString("<Shape><Text>Label %</Text></Shape>", index + 1)
    }

    content += "</Shapes><!--"
    for 200 * 1024
    {
        content += 'x'
    }

    content += "-->"
    let path = Testing.tempFilePath("scope-visio-limits-", ".vsdx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, vsdxFixture(pages, Link, content).toSlice())
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "VSDX")
    let texts = Binary.texts()
    Swag.require(visioRowCount(ref doc.report, texts.visio_Pages, "33") == 1)
    Swag.require(visioRowCount(ref doc.report, "Drawing 32") == 1 and visioRowCount(ref doc.report, "Drawing 33") == 0)
    Swag.require(visioRowCount(ref doc.report, texts.visio_ShapeLabel) == 160)
    Swag.require(visioRowCount(ref doc.report, texts.visio_ShapeLabel, "Label 17") == 0)
    Swag.require(visioRowCount(ref doc.report, texts.visio_InspectionLimit) == 22)

    content += "<!--"
    for 64 * 1024
    {
        content += 'x'
    }

    content += "-->"
    const SinglePage = """<Page Name="Large part"><Rel rel:id="main"/></Page>"""
    discard expect File.writeAllBytes(path, vsdxFixture(SinglePage, Link, content).toSlice())
    Swag.require(doc.open(path) and doc.report.formatName == "VSDX")
    Swag.require(visioRowCount(ref doc.report, "Large part") == 1)
    Swag.require(visioRowCount(ref doc.report, texts.visio_ShapeLabel) == 0)
    Swag.require(visioRowCount(ref doc.report, texts.visio_InspectionLimit) == 1)
}
