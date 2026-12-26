#global private

using Core, Pixel, Gui, Viewers

#[Swag.TestTag("golden")]
#test
{
    picturedViewer(picturedFixture("webp/synthetic-review.webp"), false, "pictured.image")
    picturedViewer(picturedFixture("csv/sample.csv"), true, "pictured.table.paper")
    picturedViewer(picturedFixture("html/page.html"), true, "pictured.html.paper")
    picturedViewer(picturedFixture("ttf/arabic.ttf"), true, "pictured.font.paper", 1280, 800)

    var binaryHost: Testing.HeadlessHost
    photographViewer(ref binaryHost, picturedWindowAs(ref binaryHost, picturedFixture("ttf/arabic.ttf"), "binary", false), "pictured.binary")
}

// The return action sits after the application glyph and stays centred across viewers.
// Each viewer records its own strip so changes in its caption controls remain visible.
#[Swag.TestTag("golden")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    let files = [picturedFixture("txt/comprehensive.txt"),
                 picturedFixture("md/comprehensive.md"),
                 picturedFixture("cpp/sample.cpp"),
                 picturedFixture("png/title.png"),
                 picturedFixture("csv/sample.csv"),
                 picturedFixture("html/page.html"),
                 picturedFixture("ttf/arabic.ttf"),
                 picturedFixture("pdf/sample.pdf"),
                 picturedFixture("mkv/ffmpeg-h264-two-aac.mkv"),
                 picturedFixture("wav/pacman-beginning.wav"),
                 picturedFixture("srt/sample.srt"),
                 picturedFixture("mid/groove.mid"),
                 picturedFixture("hex/sample.hex"),
                 picturedFixture("exe/console.exe")]

    for file, index in files
    {
        let light  = index % 2 == 1
        var host: Testing.HeadlessHost
        let height = Utf8.endsWith(file.toString(), ".mkv") ? 800 : 420
        let window = openFramedViewerWindow(ref host, file.toString(), light, 1280, height)
        Swag.require(window.choices.count != 0 and window.activeChoiceIndex < window.choices.count,
                     "return strip fixture must open in a document viewer")
        if window.choices[window.activeChoiceIndex].key == "video"
        {
            let view = assume cast(*Film.Panel, window.currentView)
            pinVideoFrame(view, 0)

            // This golden measures the return command's window placement. Keep decoded video
            // out of its backdrop so a browser or GPU load cannot choose pixels behind the strip.
            view.imageView.show(false)
        }

        window.explorer = Explorer.create(window.documentPanel, window)
        window.explorer.setShown(false)
        window.explorerActive = true
        window.refreshExplorerCaption()
        host.surface.setTitle("Swag Scope")
        host.surfaceWnd.sendResizeEvent()

        window.refreshPaneBar()
        window.applyLayout()
        let button = window.paneBar.back
        Swag.require(button.isLocallyVisible())

        var image = host.renderSettled(ref host.surfaceWnd)
        checkPaneBar(window.paneBar)
        let bar   = window.paneBar.surfaceRect()
        image.crop({cast(s32, bar.x), cast(s32, bar.y), cast(s32, bar.width), cast(s32, bar.height)})
        var golden = Format.toString("viewer.return.%", Path.fileName(file.toString()) orelse "document")
        golden += light ? ".paper" : ".ink"
        Pixel.Testing.assertImageGolden(ref image, golden.toString())
    }
}
