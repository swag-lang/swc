#global #[Swag.StrictSafety]
#global private

using Core, Gui.Testing, Gui, Viewers

// Makes a three-chapter EPUB for package rendition and viewport metadata tests.
func renditionEpub(metadata, spineAttributes, spineItems, first, second, third: string)->String
{
    const Container = """
        <?xml version="1.0"?>
        <container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>
        """
    const Manifest  = """
        <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
        <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
        <item id="three" href="Text/three.xhtml" media-type="application/xhtml+xml"/>
        """
    let package = Format.toString("<package><metadata>%</metadata><manifest>%</manifest><spine %>%</spine></package>",
                                  metadata,
                                  Manifest,
                                  spineAttributes,
                                  spineItems)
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

// Package spread defaults and spine page-side hints are retained for the layout planner.
#test
{
    const Metadata = """
        <meta property="rendition:spread" content="none"/>
        <meta property="rendition:orientation">portrait</meta>
        """
    const Page     = "<html><head/><body>Page</body></html>"
    let fileName = renditionEpub(Metadata, "page-progression-direction=\"rtl\"", """
        <itemref idref="one" properties="page-spread-left"/>
        <itemref idref="two" properties="page-spread-center"/>
        <itemref idref="three" properties="page-spread-left page-spread-right"/>
        """, Page, Page, Page)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionSpread == .None and
                 book.renditionOrientation == .Portrait and
                 book.pageProgressionDirection == .RightToLeft)
    Swag.require(book.chapters[0].pageSpreadSide == .Left and
                 book.chapters[1].pageSpreadSide == .Center and
                 book.chapters[2].pageSpreadSide == .Auto)
}

// Spread pairing follows physical left/right order for both progression directions.
#test
{
    var chapters: Array!{Epub.Chapter}
    var first:    Epub.Chapter
    first.renditionLayout = .PrePaginated
    first.pageSpreadSide  = .Left
    chapters.add(#move first)
    var second: Epub.Chapter
    second.renditionLayout = .PrePaginated
    second.pageSpreadSide  = .Right
    chapters.add(#move second)
    var third: Epub.Chapter
    third.renditionLayout = .PrePaginated
    third.pageSpreadSide  = .Left
    chapters.add(#move third)

    let ltr = Epub.planSpreads(chapters.toSlice(), .LeftToRight, .Auto, true)
    Swag.require(ltr.count == 2 and ltr[0].left == 0 and ltr[0].right == 1)
    Swag.require(ltr[1].single == 2 and ltr[1].singleSide == .Left)

    var rtlChapters: Array!{Epub.Chapter}
    var left:        Epub.Chapter
    left.renditionLayout = .PrePaginated
    left.pageSpreadSide  = .Right
    rtlChapters.add(#move left)
    var right: Epub.Chapter
    right.renditionLayout = .PrePaginated
    right.pageSpreadSide  = .Left
    rtlChapters.add(#move right)
    let rtl = Epub.planSpreads(rtlChapters.toSlice(), .RightToLeft, .Auto, true)
    Swag.require(rtl.count == 1 and rtl[0].left == 1 and rtl[0].right == 0)
}

// Spread preference and reflowable boundaries keep unrelated spine items out of fixed pairs.
#test
{
    var pairChapters: Array!{Epub.Chapter}
    var first:        Epub.Chapter
    first.renditionLayout = .PrePaginated
    first.pageSpreadSide  = .Left
    pairChapters.add(#move first)
    var second: Epub.Chapter
    second.renditionLayout = .PrePaginated
    second.pageSpreadSide  = .Right
    pairChapters.add(#move second)

    let noSpread = Epub.planSpreads(pairChapters.toSlice(), .LeftToRight, .None, true)
    Swag.require(noSpread.count == 2 and
                 noSpread[0].single == 0 and
                 noSpread[0].singleSide == .Left and
                 noSpread[1].single == 1 and
                 noSpread[1].singleSide == .Right)
    let landscape = Epub.planSpreads(pairChapters.toSlice(), .LeftToRight, .Landscape, true)
    Swag.require(landscape.count == 1 and landscape[0].left == 0 and landscape[0].right == 1)
    let portrait = Epub.planSpreads(pairChapters.toSlice(), .LeftToRight, .Portrait, false)
    Swag.require(portrait.count == 1 and portrait[0].left == 0 and portrait[0].right == 1)
    let portraitOnly = Epub.planSpreads(pairChapters.toSlice(), .LeftToRight, .Portrait, true)
    Swag.require(portraitOnly.count == 2 and portraitOnly[0].single == 0)

    var mixedChapters: Array!{Epub.Chapter}
    var fixed:         Epub.Chapter
    fixed.renditionLayout = .PrePaginated
    mixedChapters.add(#move fixed)
    var flow: Epub.Chapter
    mixedChapters.add(#move flow)
    var trailing: Epub.Chapter
    trailing.renditionLayout = .PrePaginated
    mixedChapters.add(#move trailing)
    let mixed = Epub.planSpreads(mixedChapters.toSlice(), .LeftToRight, .Auto, true)
    Swag.require(mixed.count == 3 and mixed[1].single == 1)
}

// Centered pages and odd trailing pages remain single entries in the plan.
#test
{
    var chapters: Array!{Epub.Chapter}
    for index in 0 until 3
    {
        var chapter: Epub.Chapter
        chapter.renditionLayout = .PrePaginated
        if index == 0
        {
            chapter.pageSpreadSide = .Center
        }

        chapters.add(#move chapter)
    }

    let plan = Epub.planSpreads(chapters.toSlice(), .LeftToRight, .Auto, true)
    Swag.require(plan.count == 2 and plan[0].single == 0 and plan[0].singleSide == .Center)
    Swag.require(plan[1].single == Swag.U64.Max and plan[1].left == 1 and plan[1].right == 2)

    var coverPages: Array!{Epub.Chapter}
    for _ in 2
    {
        var chapter: Epub.Chapter
        chapter.renditionLayout = .PrePaginated
        coverPages.add(#move chapter)
    }

    let coverPlan = Epub.planSpreads(coverPages.toSlice(), .LeftToRight, .Auto, true)
    Swag.require(coverPlan.count == 2 and
                 coverPlan[0].single == 0 and
                 coverPlan[0].centered and
                 coverPlan[1].single == 1)
}

// A refined rendition value does not replace the reflowable package default or automatic progression.
#test
{
    const Metadata = "<meta property=\"rendition:layout\" refines=\"#one\">pre-paginated</meta>"
    const Viewport = "<html><head><meta name=\"viewport\" content=\"width=1200,height=1600\"/></head><body/></html>"
    const Page     = "<html><head/><body>Chapter</body></html>"
    let fileName = renditionEpub(Metadata,
                                 "",
                                 "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                 Viewport,
                                 Page,
                                 Page)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .Reflowable and
                 book.pageProgressionDirection == .Default and
                 book.chapters.count == 3)
    for chapter in book.chapters
    {
        Swag.require(chapter.renditionLayout == .Reflowable and
                     chapter.viewportWidth == 0 and
                     chapter.viewportHeight == 0)
    }
}

// Itemref overrides, XHTML fixed viewport and RTL metadata survive; conflicts fall back to the package.
#test
{
    const Metadata   = "<meta property=\"rendition:layout\">reflowable</meta>"
    const FlowPage   = "<html><head><meta name=\"viewport\" content=\"width=400,height=600\"/></head><body>Flow</body></html>"
    const FixedPage  = """
        <html><head>
        <meta name="viewport" content="width=1440px; height=1920px , width=2 height=2"/>
        <meta name="viewport" content="width=2,height=2"/>
        </head><body>Fixed</body></html>
        """
    const NoViewport = "<html><head/><body>Fixed without viewport</body></html>"
    let fileName = renditionEpub(Metadata,
                                 "page-progression-direction=\"rtl\"",
                                 """
                                     <itemref idref="one" properties="unrelated	rendition:layout-pre-paginated"/>
                                     <itemref idref="two"/><itemref idref="three" properties="rendition:layout-pre-paginated rendition:layout-reflowable"/>
                                     """,
                                 FixedPage,
                                 FlowPage,
                                 NoViewport)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .Reflowable and
                 book.pageProgressionDirection == .RightToLeft)
    Swag.require(book.chapters[0].renditionLayout == .PrePaginated and
                 book.chapters[0].viewportWidth == 1440 and
                 book.chapters[0].viewportHeight == 1920)
    Swag.require(book.chapters[1].renditionLayout == .Reflowable and
                 book.chapters[2].renditionLayout == .Reflowable and
                 book.chapters[2].viewportWidth == 0 and
                 book.chapters[2].viewportHeight == 0)
}

// A pre-paginated package default is inherited except where a spine item explicitly reflows.
#test
{
    const Metadata    = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const FlowPage    = "<html><head><meta name=\"viewport\" content=\"width=400,height=600\"/></head><body>Flow</body></html>"
    const FixedPage   = "<html><head><meta name=\"viewport\" content=\"width=900,height=1200\"/></head><body>Fixed</body></html>"
    const BoundedPage = "<html><head><meta name=\"viewport\" content=\"width=100001,height=1600\"/></head><body>Bounded</body></html>"
    let fileName = renditionEpub(Metadata, "", """
        <itemref idref="one" properties="rendition:layout-reflowable"/>
        <itemref idref="two"/><itemref idref="three"/>
        """, FlowPage, FixedPage, BoundedPage)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .PrePaginated)
    Swag.require(book.chapters[0].renditionLayout == .Reflowable and
                 book.chapters[0].viewportWidth == 0 and
                 book.chapters[0].viewportHeight == 0)
    Swag.require(book.chapters[1].renditionLayout == .PrePaginated and
                 book.chapters[1].viewportWidth == 900 and
                 book.chapters[1].viewportHeight == 1200)
    Swag.require(book.chapters[2].renditionLayout == .PrePaginated and
                 book.chapters[2].viewportWidth == 0 and
                 book.chapters[2].viewportHeight == 1600)
}

// Device dimensions remain distinct from authored pixel dimensions.
#test
{
    const Metadata   = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const DevicePage = "<html><head><meta name=\"viewport\" content=\"width=device-width; height=device-height\"/></head><body>Device</body></html>"
    let fileName = renditionEpub(Metadata,
                                 "",
                                 "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                 DevicePage,
                                 DevicePage,
                                 DevicePage)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    for chapter in book.chapters
    {
        Swag.require(chapter.viewportWidth == 0 and
                     chapter.viewportWidthDevice and
                     chapter.viewportHeight == 0 and
                     chapter.viewportHeightDevice)
    }
}

// Package and spine rendition metadata select whether each chapter's viewport is read.
#test
{
    const Metadata   = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const FirstPage  = "<html><head><meta name=\"viewport\" content=\"width=640,height=960\"/></head><body>First</body></html>"
    const ReflowPage = "<html><head><meta name=\"viewport\" content=\"width=device-width,height=800\"/></head><body>Reflow</body></html>"
    const DevicePage = "<html><head><meta name=\"viewport\" content=\"width=device-width,height=device-height\"/></head><body>Third</body></html>"
    let fileName = renditionEpub(Metadata, "", """
        <itemref idref="one"/><itemref idref="two" properties="rendition:layout-reflowable"/>
        <itemref idref="three"/>
        """, FirstPage, ReflowPage, DevicePage)
    defer discard catch File.delete(fileName)

    let book = expect Epub.Book.load(fileName)
    Swag.require(book.renditionLayout == .PrePaginated and book.chapters.count == 3)
    Swag.require(book.chapters[0].id == "one" and
                 book.chapters[0].path == "Text/one.xhtml" and
                 book.chapters[0].renditionLayout == .PrePaginated and
                 book.chapters[0].viewportWidth == 640 and
                 not book.chapters[0].viewportWidthDevice and
                 book.chapters[0].viewportHeight == 960 and
                 not book.chapters[0].viewportHeightDevice)
    Swag.require(book.chapters[1].id == "two" and
                 book.chapters[1].path == "Text/two.xhtml" and
                 book.chapters[1].renditionLayout == .Reflowable and
                 book.chapters[1].viewportWidth == 0 and
                 not book.chapters[1].viewportWidthDevice and
                 book.chapters[1].viewportHeight == 0 and
                 not book.chapters[1].viewportHeightDevice)
    Swag.require(book.chapters[2].id == "three" and
                 book.chapters[2].path == "Text/three.xhtml" and
                 book.chapters[2].renditionLayout == .PrePaginated and
                 book.chapters[2].viewportWidth == 0 and
                 book.chapters[2].viewportWidthDevice and
                 book.chapters[2].viewportHeight == 0 and
                 book.chapters[2].viewportHeightDevice)
}

// Pre-paginated spine entries do not offer a Paged command in the reader lens.
#test
{
    const Metadata = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const Page     = "<html><head/><body>Fixed page</body></html>"
    let fileName = renditionEpub(Metadata,
                                 "",
                                 "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                 Page,
                                 Page,
                                 Page)
    defer discard catch File.delete(fileName)

    var host:    Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, fileName, false)
    let panel   = assume cast(*Epub.Panel, window.currentView)
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "EPUB", host.theme)
    panel.describeLens(ref entries)
    var paged: maybe *Lens.Entry
    for ref entry in results.sections[0]!.entries where entry.title == Epub.texts().ui_Paged
    {
        paged = entry
    }

    Swag.require(paged != null and paged.disabled and not panel.isPaged())
    panel.prepareResume(0, Swag.U64.Max, panel.fileIdentity, true, 0, Swag.U64.Max, 0, false)
    panel.showChapter(0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(not panel.isPaged() and not panel.status.isLocallyVisible())

    panel.prepareResume(1, 120, "stale identity", true, 1, 24, 0.5, false)
    panel.showChapter(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and not panel.isPaged() and not panel.status.isLocallyVisible())
}

// Fixed chapters use the authored viewport; mixed reflowable chapters return to the display viewport.
#test
{
    const Metadata   = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const FirstPage  = """
        <html><head><meta name="viewport" content="width=1440,height=1920"/><style>
        html,body{margin:0;width:100%;height:100%} #art{display:block;position:absolute;left:1000px;top:200px;width:300px;height:300px;background:#ff0000}
        </style></head><body><a id="art" href="two.xhtml">Continue</a></body></html>
        """
    const ReflowPage = "<html><head><meta name=\"viewport\" content=\"width=900,height=1200\"/></head><body>Flow</body></html>"
    const DevicePage = "<html><head><meta name=\"viewport\" content=\"width=device-width,height=device-height\"/></head><body>Device</body></html>"
    let fileName = renditionEpub(Metadata, "", """<itemref idref="one"/><itemref idref="two" properties="rendition:layout-reflowable"/><itemref idref="three"/>""", FirstPage, ReflowPage, DevicePage)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    var html   = unwrap panel.view
    Swag.require(html.layoutViewport().x == 1440 and
                 html.layoutViewport().y == 1920 and
                 html.documentStyle.maxContentWidth == 0)

    Swag.require(html.findText("Continue"))
    var target: Math.Rectangle
    Swag.require(html.searchMatchRect(ref target))
    var click = Math.Point{target.horzCenter(), target.vertCenter()}
    panel.surface!.surfaceToScreen(ref click)
    host.click(click)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1)
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0)
    html = panel.view

    window.captureResume()
    let resume = window.resumePoint(fileName)
    Swag.require(resume != null)
    let captured = resume
    Swag.require(captured.progress > 0 and captured.progress < 1)

    panel.setZoom(150)
    Swag.require(html.fixedViewportZoomPercent() == 150 and
                 html.documentStyle.bodyFontSize == 18)

    panel.followLink("two.xhtml")
    completeQueuedViewerFile(ref host, window)
    let flow = panel.view
    Swag.require(panel.book.chapters[1].renditionLayout == .Reflowable and
                 flow.layoutViewport().x == flow.clientRect().width and
                 flow.documentStyle.maxContentWidth == 680 and
                 flow.fixedViewportZoomPercent() == 100 and
                 flow.documentStyle.bodyFontSize == 27)

    panel.setZoom(100)
    panel.showChapter(2)
    completeQueuedViewerFile(ref host, window)
    let device  = panel.view
    let display = device.clientRect()
    Swag.require(device.layoutViewport().x == display.width and
                 device.layoutViewport().y == display.height)
}

// Inline CSS background images in a fixed page resolve from the XHTML directory inside the EPUB.
#test
{
    const Container = """<?xml version="1.0"?><container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package   = """
        <package><metadata><meta property="rendition:layout">pre-paginated</meta></metadata>
        <manifest><item id="page" href="Text/page.xhtml" media-type="application/xhtml+xml"/><item id="art" href="Images/art.svg" media-type="image/svg+xml"/></manifest>
        <spine><itemref idref="page"/></spine></package>
        """
    const Page      = """
        <html><head><meta name="viewport" content="width=8,height=4"/><style>
        html,body{margin:0;width:100%;height:100%;background:#0000ff;background-image:url("../Images/art.svg")}
        </style></head><body/></html>
        """
    const Art       = "<svg width='2' height='1'><rect width='2' height='1' fill='#ff0000'/></svg>"
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "Text/page.xhtml", bytes: cast([..] const u8, Page)},
                                {name: "Images/art.svg", bytes: cast([..] const u8, Art)}])
    let fileName = Testing.tempFilePath("scope-epub-background-", ".epub")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false, 620, 340)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    let view   = unwrap panel.view
    Swag.require(panel.book.chapters[0].renditionLayout == .PrePaginated)
    let image  = host.render(window)
    var center = view.surfaceRect().center()
    panel.surface!.surfaceToScreen(ref center)
    Swag.require(image.pixelColor(cast(s32, center.x), cast(s32, center.y)).r > 240)
}

// When HtmlView refuses a reflowable chapter's layout, Flow remains active and explains why.
#test
{
    const Page = "<html><head/><body><table><tr><td>Complex content</td></tr></table></body></html>"
    let fileName = renditionEpub("",
                                 "",
                                 "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                 Page,
                                 Page,
                                 Page)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.book.chapters[panel.chapter].renditionLayout == .Reflowable)
    panel.setPaged(true)
    Swag.require(not panel.isPaged() and panel.view!.pageCount() == 0)
    Swag.require(panel.status.isLocallyVisible() and panel.status.text() == Epub.texts().ui_PagedUnavailable)
}

// Returning from a fixed-layout spine item restores the previous reflowable Paged visit.
#test
{
    const Metadata  = "<meta property=\"rendition:layout\">pre-paginated</meta>"
    const FixedPage = "<html><head><meta name=\"viewport\" content=\"width=900,height=1200\"/></head><body>Fixed page</body></html>"
    const FlowPage  = "<html><head/><body><p>Flow text that occupies several lines.</p></body></html>"
    let fileName = renditionEpub(Metadata, "", "<itemref idref=\"one\"/><itemref idref=\"two\" properties=\"rendition:layout-reflowable\"/><itemref idref=\"three\" properties=\"rendition:layout-reflowable\"/>", FixedPage, FlowPage, FlowPage)
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, true)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.chapter == 0 and not panel.isPaged())
    panel.showChapter(1)
    completeQueuedViewerFile(ref host, window)
    panel.setPaged(true)
    Swag.require(panel.isPaged())

    panel.showChapter(0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and not panel.isPaged())
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.isPaged())
    panel.goForward()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and not panel.isPaged())
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and panel.isPaged())
}

// Local CSS references in an EPUB cannot read files beside the extracted package.
#test
{
    let outsideCss = Testing.tempFilePath("scope-epub-outside-", ".css")
    defer discard catch File.delete(outsideCss)
    expect File.writeAllText(outsideCss, "body{background:#ff0000}")

    let href  = Path.fileName(outsideCss) orelse ""
    let first = Format.toString("<html><head><link rel=\"stylesheet\" href=\"../../%\"/></head><body>Offline chapter</body></html>", href)
    const Page = "<html><head/><body>Chapter</body></html>"
    let fileName = renditionEpub("",
                                 "",
                                 "<itemref idref=\"one\"/><itemref idref=\"two\"/><itemref idref=\"three\"/>",
                                 first,
                                 Page,
                                 Page)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.view!.authoredCanvasBackground().argb != 0xFFFF0000)
}
