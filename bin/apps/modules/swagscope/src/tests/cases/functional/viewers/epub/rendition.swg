#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui.Testing, Viewers

// Makes a three-chapter EPUB for package rendition and viewport metadata tests.
func renditionEpub(metadata, spineAttributes, spineItems, first, second, third: string)->String
{
    const Container = """<?xml version="1.0"?>
<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Manifest = """<item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
<item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
<item id="three" href="Text/three.xhtml" media-type="application/xhtml+xml"/>"""
    let package = Format.toString("<package><metadata>%</metadata><manifest>%</manifest><spine %>%</spine></package>",
                                  metadata, Manifest, spineAttributes, spineItems)
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: package.toSlice()},
                                {name: "Text/one.xhtml", bytes: cast([..] const u8, first)},
                                {name: "Text/two.xhtml", bytes: cast([..] const u8, second)},
                                {name: "Text/three.xhtml", bytes: cast([..] const u8, third)}])
    let fileName = Testing.tempFilePath("scope-epub-rendition-", ".epub")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

// A refined rendition value does not replace the reflowable package default or automatic progression.
#test
{
    const Metadata = "<meta property=\"rendition:layout\" refines=\"#one\">pre-paginated</meta>"
    const Viewport = "<html><head><meta name=\"viewport\" content=\"width=1200,height=1600\"/></head><body/></html>"
    const Page = "<html><head/><body>Chapter</body></html>"
    let fileName = renditionEpub(Metadata, "", "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                Viewport, Page, Page)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .Reflowable and
                 book.pageProgressionDirection == .Default and book.chapters.count == 3)
    for chapter in book.chapters
    {
        Swag.require(chapter.renditionLayout == .Reflowable and
                     chapter.viewportWidth == 0 and chapter.viewportHeight == 0)
    }
}

// Itemref overrides, XHTML fixed viewport and RTL metadata survive; conflicts fall back to the package.
#test
{
    const Metadata = "<meta property=\"rendition:layout\">reflowable</meta>"
    const FlowPage = "<html><head><meta name=\"viewport\" content=\"width=400,height=600\"/></head><body>Flow</body></html>"
    const FixedPage = """<html><head>
<meta name="viewport" content="width=1440px; height=1920px , width=2 height=2"/>
<meta name="viewport" content="width=2,height=2"/>
</head><body>Fixed</body></html>"""
    const NoViewport = "<html><head/><body>Fixed without viewport</body></html>"
    let fileName = renditionEpub(Metadata,
                                "page-progression-direction=\"rtl\"",
                                """<itemref idref="one" properties="unrelated	rendition:layout-pre-paginated"/>
<itemref idref="two"/><itemref idref="three" properties="rendition:layout-pre-paginated rendition:layout-reflowable"/>""",
                                FixedPage, FlowPage, NoViewport)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .Reflowable and
                 book.pageProgressionDirection == .RightToLeft)
    Swag.require(book.chapters[0].renditionLayout == .PrePaginated and
                 book.chapters[0].viewportWidth == 1440 and book.chapters[0].viewportHeight == 1920)
    Swag.require(book.chapters[1].renditionLayout == .Reflowable and
                 book.chapters[2].renditionLayout == .Reflowable and
                 book.chapters[2].viewportWidth == 0 and book.chapters[2].viewportHeight == 0)
}

// A pre-paginated package default is inherited except where a spine item explicitly reflows.
#test
{
    const Metadata = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const FlowPage = "<html><head><meta name=\"viewport\" content=\"width=400,height=600\"/></head><body>Flow</body></html>"
    const FixedPage = "<html><head><meta name=\"viewport\" content=\"width=900,height=1200\"/></head><body>Fixed</body></html>"
    const BoundedPage = "<html><head><meta name=\"viewport\" content=\"width=100001,height=1600\"/></head><body>Bounded</body></html>"
    let fileName = renditionEpub(Metadata, "",
                                """<itemref idref="one" properties="rendition:layout-reflowable"/>
<itemref idref="two"/><itemref idref="three"/>""",
                                FlowPage, FixedPage, BoundedPage)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .PrePaginated)
    Swag.require(book.chapters[0].renditionLayout == .Reflowable and
                 book.chapters[0].viewportWidth == 0 and book.chapters[0].viewportHeight == 0)
    Swag.require(book.chapters[1].renditionLayout == .PrePaginated and
                 book.chapters[1].viewportWidth == 900 and book.chapters[1].viewportHeight == 1200)
    Swag.require(book.chapters[2].renditionLayout == .PrePaginated and
                 book.chapters[2].viewportWidth == 0 and book.chapters[2].viewportHeight == 1600)
}

// Device dimensions remain distinct from authored pixel dimensions.
#test
{
    const Metadata = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const DevicePage = "<html><head><meta name=\"viewport\" content=\"width=device-width; height=device-height\"/></head><body>Device</body></html>"
    let fileName = renditionEpub(Metadata, "", "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                DevicePage, DevicePage, DevicePage)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    for chapter in book.chapters
    {
        Swag.require(chapter.viewportWidth == 0 and chapter.viewportWidthDevice and
                     chapter.viewportHeight == 0 and chapter.viewportHeightDevice)
    }
}

// Pre-paginated spine entries do not offer a Paged command in the reader lens.
#test
{
    const Metadata = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const Page = "<html><head/><body>Fixed page</body></html>"
    let fileName = renditionEpub(Metadata, "", "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                Page, Page, Page)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "EPUB", host.theme)
    panel.describeLens(ref entries)
    var paged: maybe *Lens.Entry
    for ref entry in results.sections[0]!.entries where entry.title == Epub.texts().ui_Paged
    {
        paged = entry
    }

    Swag.require(paged != null and paged.disabled and not panel.isPaged())
}

// When HtmlView refuses a reflowable chapter's layout, Flow remains active and explains why.
#test
{
    const Page = "<html><head/><body><table><tr><td>Complex content</td></tr></table></body></html>"
    let fileName = renditionEpub("", "", "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                Page, Page, Page)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.book.chapters[panel.chapter].renditionLayout == .Reflowable)
    panel.setPaged(true)
    Swag.require(not panel.isPaged() and panel.view!.pageCount() == 0)
    Swag.require(panel.status.isLocallyVisible() and panel.status.text() == Epub.texts().ui_PagedUnavailable)
}
