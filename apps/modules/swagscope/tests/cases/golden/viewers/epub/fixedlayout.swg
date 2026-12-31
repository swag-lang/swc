#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

#[Swag.TestTag("golden")]
#test
{
    const Container = """<?xml version="1.0"?><container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package   = """
        <package><metadata><meta property="rendition:layout">pre-paginated</meta></metadata>
        <manifest><item id="page" href="page.xhtml" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="page"/></spine></package>
        """
    const Page      = """
        <html><head><meta name="viewport" content="width=1440,height=1920"/><style>
        html,body{margin:0;width:100%;height:100%}.page{position:relative;width:100%;height:100%;background:#1b2735}
        .art{position:absolute;left:1000px;top:200px;width:300px;height:300px;background:#d94747}
        .caption{position:absolute;left:80px;top:100px;width:300px;height:72px;background:#42678c}
        </style></head><body><div class="page"><div class="caption"></div><div class="art"></div></div></body></html>
        """
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "page.xhtml", bytes: cast([..] const u8, Page)}])
    let fileName = goldenTempFile("scope-epub-fixed-layout.epub")
    defer discardIsolatedScopeFixture(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false, 900, 600)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.view!.documentStyle.maxContentWidth == 0)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.epub.fixedlayout")
}
