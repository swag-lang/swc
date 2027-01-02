#global private

using Core, Pixel, Gui, Viewers

// Puts the session choices back, so one test never opens the panel of the next.
func resetInspection()
{
    Picture.g_Inspection = {}
}

func settleAnalysis(host: *Testing.HeadlessHost, view: *Picture.Panel)
{
    while view.analysis.task.isPending() or view.analysis.task.isDone()
    {
        view.analysis.task.wait()
        host.pump()
    }
}

// Writes a 4 x 2 picture: white, red, transparent green and black, over a gray row.
func writeSample()->String
{
    let pixels: [32] u8 = [
        100, 100, 100, 255, 100, 100, 100, 255, 100, 100, 100, 255, 100, 100, 100, 255,
        255, 255, 255, 255, 255, 0, 0, 255, 0, 200, 0, 0, 0, 0, 0, 255]
    let image  = Image.create(4, 2, .RGBA8, pixels)
    let result = Testing.tempFilePath("scope-inspection-", ".png")
    let bytes  = expect image.encode(result)
    discard expect File.writeAllBytes(result, unwrap bytes.toSlice())
    return result
}

func readReport(view: *Picture.Panel, arguments: [..] const string = [])->Picture.HistogramReport
{
    var catalog: Commands.Catalog
    expect view.registerViewCommands(ref catalog, "Image")
    var report: Picture.HistogramReport
    expect catalog.run("scope.image", Picture.PictureCommands.ReadHistogram, arguments, func|result = ref report|(value) fail
    {
        deref result = try cast(Picture.HistogramReport, value)
    })
    return report
}

// The histogram opens beside the picture, counts it on a worker, and answers a named command.
#test
{
    defer resetInspection()
    let file = writeSample()
    defer expect File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    let wide = view.imageView.position.width
    Swag.require(not view.histogramPanel.isVisible() and not view.analysis.hasReading)

    view.setFocus()
    host.keyPress(.H, .Shift)
    Swag.require(view.histogramPanel.isVisible() and view.imageView.position.width < wide)
    settleAnalysis(ref host, view)
    Swag.require(view.analysis.hasReading and not view.imageView.isMirrored)
    Swag.require(Utf8.contains(view.histogramPanel.scopeLabel.text(), Picture.texts().ui_ScopeImage))
    Swag.require(Utf8.contains(view.histogramPanel.scopeLabel.text(), "4 × 2 px · 8 bit"))
    Swag.require(view.histogramPanel.rows.count == 7)
    Swag.require(Utf8.contains(view.histogramPanel.readingLabel.text(), "25%"))

    let report = readReport(view, ["bins: 4"])
    Swag.require(report.ready and report.pixels == 8 and report.width == 4 and report.height == 2)
    Swag.require(report.highlightPixels == 2 and report.shadowPixels == 1 and report.channels.count == 5)
    let red = ref report.channels[1]
    Swag.require(red.channel == .Red and
                 red.highlights == 2 and
                 red.bins.count == 4 and
                 red.bins[3] == 2 and
                 red.bins[1] == 4)

    view.sendCommandEvent(Picture.PictureCommands.Histogram)
    Swag.require(not view.histogramPanel.isVisible() and view.imageView.position.width == wide)
}

// The command answers with the panel closed: it starts the count and says when it is over.
#test
{
    defer resetInspection()
    let file = writeSample()
    defer expect File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    Swag.require(not readReport(view).ready)
    settleAnalysis(ref host, view)
    let report = readReport(view)
    Swag.require(report.ready and report.pixels == 8 and report.channels[0].bins.isEmpty())

    // A new threshold makes that reading old: the next answer counts again.
    view.sendCommandEvent(Picture.PictureCommands.ConfigureInspection, ["shadow: 40"])
    Swag.require(not readReport(view).ready)
    settleAnalysis(ref host, view)
    Swag.require(readReport(view).shadowPixels == 5)
    Swag.require(not view.histogramPanel.isVisible())
}

// A channel, the hidden colors and clipping show over the picture without touching its pixels.
#test
{
    defer resetInspection()
    let file = writeSample()
    defer expect File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.imageView.setZoom(40)

    // Returns the color drawn at the center of a pixel of the picture.
    func shown(view: *Picture.Panel, host: *Testing.HeadlessHost, window: *ViewerWindow, x, y: f32)->Color
    {
        host.paint(window)
        Swag.drainWork()
        let image   = host.renderSettled(window)
        let content = view.imageView.contentRect()
        let at      = view.imageView.localToSurface(Math.Point{content.x + (x + 0.5) * 40, content.y + (y + 0.5) * 40})
        return image.pixelColor(cast(s32, at.x), cast(s32, at.y))
    }

    view.sendCommandEvent(Picture.PictureCommands.SetChannel, ["channel: Opaque"])
    Swag.require(shown(view, ref host, window, 2, 0) == Color.fromRgb(0, 200, 0))
    Swag.require(Utf8.contains(view.shownDetails(), Picture.texts().ui_ChannelOpaque))

    view.sendCommandEvent(Picture.PictureCommands.SetChannel, ["channel: Alpha"])
    Swag.require(shown(view, ref host, window, 2, 0) == Color.fromRgb(0, 0, 0))
    Swag.require(shown(view, ref host, window, 1, 0) == Color.fromRgb(255, 255, 255))

    view.sendCommandEvent(Picture.PictureCommands.SetChannel, ["channel: Composite"])
    view.sendCommandEvent(Picture.PictureCommands.Clipping)
    let marks = ImageInspection{}
    Swag.require(shown(view, ref host, window, 0, 0) == marks.highlightColor)
    Swag.require(shown(view, ref host, window, 3, 0) == marks.shadowColor)
    Swag.require(shown(view, ref host, window, 0, 1) == Color.fromRgb(100, 100, 100))

    // A shadow threshold of 40 % takes the gray row in; the pixels themselves never change.
    view.sendCommandEvent(Picture.PictureCommands.ConfigureInspection, ["shadow: 40"])
    Swag.require(shown(view, ref host, window, 0, 1) == marks.shadowColor)
    Swag.require(view.imageView.picture()!.pixelColor(0, 1) == Color.fromRgb(100, 100, 100))

    // Thresholds that cross are refused.
    view.sendCommandEvent(Picture.PictureCommands.ConfigureInspection, ["shadow: 80", "highlight: 20"])
    Swag.require(Math.isEqualEpsilon(Picture.g_Inspection.thresholds.shadow, 0.4, 0.0001))
}

// The visible area is counted alone, and again after the view moves.
#test
{
    defer resetInspection()
    let file = writeSample()
    defer expect File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.sendCommandEvent(Picture.PictureCommands.Histogram)
    view.sendCommandEvent(Picture.PictureCommands.ConfigureInspection, ["area: Visible"])
    settleAnalysis(ref host, view)
    Swag.require(view.histogramReport(0).pixels == 8)

    view.imageView.setZoom(ImageView.MaxZoom)
    view.sendCommandEvent("scope.image.setZoom", ["percent: 6400"])
    let client = view.imageView.paddedClientRect()
    view.imageView.setPosition({view.imageView.position.x, view.imageView.position.y, view.imageView.position.width - client.width + 64, view.imageView.position.height - client.height + 64})
    view.imageView.setPanOffset({1000, 1000})
    settleAnalysis(ref host, view)
    let report = view.histogramReport(0)
    Swag.require(report.ready and
                 report.pixels == 1 and
                 report.x == 0 and
                 report.y == 0 and
                 report.highlightPixels == 1)
    Swag.require(Utf8.contains(view.histogramPanel.scopeLabel.text(), Picture.texts().ui_ScopeVisible))
}

// An animation counts the frame in view; a vector drawing has no samples to count.
#test
{
    defer resetInspection()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("gif/imageset-animation.gif"), false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.imageView.setPaused(true)
    view.sendCommandEvent(Picture.PictureCommands.Histogram)
    settleAnalysis(ref host, view)
    let last = view.imageView.movie.frameCount - 1
    view.imageView.setFrameIndex(last)
    settleAnalysis(ref host, view)
    let frame    = ref view.imageView.movie.frame
    let expected = frame.histogram()
    let counted  = ref view.analysis.reading.histogram
    Swag.require(counted.pixelCount == cast(u64, frame.width * frame.height))
    Swag.require(counted.channel(.Luminance).mean == expected.channel(.Luminance).mean)

    // While it plays, the last frame counted answers rather than a count that never catches up.
    view.imageView.setPaused(false)
    view.requestAnalysis()
    Swag.require(readReport(view).ready)
    settleAnalysis(ref host, view)
}

#test
{
    defer resetInspection()
    Picture.g_Inspection.histogramOpen = true
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("svg/sample.svg"), false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    Swag.require(not view.canAnalyze() and not view.histogramPanel.isVisible())
    Swag.require(window.sendComputeCommandStateEvent(Picture.PictureCommands.Histogram).disabled or
                 not window.sendComputeCommandStateEvent(Picture.PictureCommands.Histogram).accepted)
}

// Replacing the picture while the worker counts it releases the pixels first.
#test
{
    defer resetInspection()
    Picture.g_Inspection.histogramOpen = true
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    settleAnalysis(ref host, view)
    Swag.require(view.histogramPanel.isVisible() and view.analysis.hasReading)
    view.requestAnalysis()
    view.drainAnalysis()
    Swag.require(not view.analysis.task.isPending() and not view.analysis.hasReading)
    view.pictureReplaced()
    settleAnalysis(ref host, view)
    Swag.require(view.analysis.hasReading)
}

// Any zoom can be typed, in the prompt, in the lens or as an argument; the fits follow one side.
#test
{
    defer resetInspection()
    Swag.require(Picture.typedZoom("137%") == 137 and Picture.typedZoom(" 12.5 % ") == 12.5)
    Swag.require(Picture.typedZoom("1") == 0 and
                 Picture.typedZoom("6401") == 0 and
                 Picture.typedZoom("wide") == 0)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.sendCommandEvent(Picture.PictureCommands.SetZoom, ["percent: 137"])
    Swag.require(view.zoomPercent() == 137 and not view.imageView.isFitted)
    view.sendCommandEvent(Picture.PictureCommands.SetZoom, ["percent: 9000"])
    Swag.require(view.zoomPercent() == 137)

    let dialog = view.createZoomDialog()
    Swag.require(dialog.text() == "137")
    dialog.destroy()

    var results = Testing.lensResults("250%")
    var entries = Viewer.LensEntries.create(ref results, "Image", host.theme)
    view.describeLens(ref entries)
    var typed = false
    for ref entry in results.sections[0]!.entries where entry.id == Picture.PictureCommands.SetZoom
    {
        typed = entry.arguments.count == 1 and entry.arguments[0] == "percent: 250"
    }

    Swag.require(typed)

    view.setFocus()
    host.keyPress(.W)
    Swag.require(view.imageView.isFitted and view.imageView.fit == .Width)
    let across = view.imageView.contentRect().width
    Swag.require(Math.isEqualEpsilon(across, view.imageView.paddedClientRect().width, 0.5))
    view.sendCommandEvent(Picture.PictureCommands.FitHeight)
    Swag.require(view.imageView.fit == .Height)
    Swag.require(view.sendComputeCommandStateEvent(Picture.PictureCommands.FitHeight).checked)
    Swag.require(not view.sendComputeCommandStateEvent(Picture.PictureCommands.Fit).checked)
}

// Scaling choices reach the view and hold for the next picture.
#test
{
    defer resetInspection()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    Swag.require(view.imageView.sampling == .Pixel and view.imageView.gridZoom == 0)
    view.sendCommandEvent(Picture.PictureCommands.Smooth)
    view.sendCommandEvent(Picture.PictureCommands.PixelGrid)
    view.sendCommandEvent(Picture.PictureCommands.ConfigureInspection, ["gridZoom: 400"])
    Swag.require(view.imageView.sampling == .Linear and view.imageView.gridZoom == 4)
    view.imageView.setZoom(4)
    Swag.require(view.imageView.showsPixelGrid())
    view.imageView.setZoom(3)
    Swag.require(not view.imageView.showsPixelGrid())

    var next: Testing.HeadlessHost
    let other = framedViewerWindow(ref next, scopeTestFixturePath("png/qrcode.png"), false)
    defer next.shutdown()
    let second = assume cast(*Picture.Panel, other.currentView)
    Swag.require(second.imageView.sampling == .Linear and second.imageView.gridZoom == 4)
}

// Every inspection command has an icon, a purpose, and a handle no other command of the window shares.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), false)
    defer host.shutdown()

    let expected = [Picture.PictureCommands.Histogram, Picture.PictureCommands.Clipping, Picture.PictureCommands.SetChannel,
                    Picture.PictureCommands.ConfigureInspection, Picture.PictureCommands.ReadHistogram, Picture.PictureCommands.FitWidth,
                    Picture.PictureCommands.FitHeight, Picture.PictureCommands.SetZoom, Picture.PictureCommands.Smooth,
                    Picture.PictureCommands.PixelGrid]
    let names   = window.lens.commandNames()
    let views   = CommandLine.argumentViews(names.toSlice())
    var audited = 0
    for report, index in Lens.HandleReport.audit(views.toSlice()) where Slice.contains(expected, views[index])
    {
        Swag.require(report.hasShort and report.shared.isEmpty(), views[index])
        audited += 1
    }

    Swag.require(audited == expected.count)
    for id in expected where id != Picture.PictureCommands.ReadHistogram
    {
        let state = window.sendComputeCommandStateEvent(id)
        Swag.require(state.accepted and state.icon.isValid(), id)
        Swag.require(state.shortcut.isEmpty() == not Slice.contains([Picture.PictureCommands.Histogram, Picture.PictureCommands.FitWidth], id), id)
    }
}

// The keyboard walks the probe pixel by pixel, clamped to the picture, and the view follows it.
#test
{
    defer resetInspection()
    let file = writeSample()
    defer expect File.delete(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.setFocus()
    view.sendCommandEvent(Picture.PictureCommands.MoveProbe, ["x: -100", "y: -100"])
    Swag.require(view.probedColorText() == "#FFFFFF")

    host.keyPress(.Right, .Control)
    Swag.require(view.probedColorText() == "#FF0000")
    view.sendCommandEvent(Picture.PictureCommands.CopyProbe)
    Swag.require(Clipboard.getString() == "x 1, y 0 · #FF0000")
    host.keyPress(.Down, .Control)
    Swag.require(view.probedColorText() == "#646464")
    view.sendCommandEvent(Picture.PictureCommands.MoveProbe, ["x: 100", "y: 100"])
    view.sendCommandEvent(Picture.PictureCommands.CopyProbe)
    Swag.require(Clipboard.getString() == "x 3, y 1 · #646464")

    // Mirrored, a step to the right on screen goes to the left in the picture.
    view.mirrorHorizontally()
    host.finishAnimations()
    host.keyPress(.Right, .Control)
    view.sendCommandEvent(Picture.PictureCommands.CopyProbe)
    Swag.require(Utf8.startsWith(Clipboard.getString(), "x 2, y 1"))
    view.mirrorHorizontally()
    host.finishAnimations()
}

// Far zoomed in, the view pans to keep the probed pixel in sight.
#test
{
    defer resetInspection()
    let file = Testing.tempFilePath("scope-probe-wide-", ".png")
    defer expect File.delete(file)
    expect Image.create(100, 4, .RGBA8).save(file)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    view.imageView.setZoom(40)
    view.sendCommandEvent(Picture.PictureCommands.MoveProbe, ["x: -1000"])
    let left = view.imageView.panOffset.x
    view.sendCommandEvent(Picture.PictureCommands.MoveProbe, ["x: 1000"])
    Swag.require(view.imageView.panOffset.x < left)
    view.sendCommandEvent(Picture.PictureCommands.CopyProbe)
    Swag.require(Utf8.startsWith(Clipboard.getString(), "x 99,"))
}
