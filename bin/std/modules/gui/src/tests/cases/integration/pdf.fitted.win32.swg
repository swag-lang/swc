#global if #os == Swag.TargetOs.Windows
#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Pdf

// A fitted page can restore the same pixels on a full or clipped repaint. A zoom change
// must replace the retained image with the new page placement.
#[Swag.TestTag("integration.host.windows")]
#test
{
    let fileName = Testing.tempFilePath("gui-pdf-fitted-", ".pdf")
    defer discard catch File.delete(fileName)

    var document = Document.create()
    var authored = Page.create(320, 220)
    authored.addText("Fitted page", 24, 28, 22)
    document.addPage(#move authored)
    expect document.save(fileName)
    var reader = #move expect Reader.open(fileName.toString())
    var page   = #move expect reader.loadPage(0)

    var app: Application
    app.frameTrace.enabled = true
    let surface = expect app.createSurface(40, 40, 640, 480)
    let view    = PdfView.create(surface.wnd.view)
    view.dockStyle = .Center
    surface.show()
    app.runFrame()
    view.exchangeDocument(ref reader, ref page)
    view.setZoom(PdfView.ActualSizeZoom * 0.6)

    surface.invalidate()
    surface.paint()
    Swag.require(surface.renderFailure.isEmpty())
    let entry = unwrap view.cache.resident(0)
    Swag.require(entry.fitted.image.texture.isValid())
    let first         = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)
    let firstVertices = surface.paintVertices
    Swag.require(first.isValid())

    surface.invalidate()
    surface.paint()
    let cached = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)
    Swag.require(surface.renderFailure.isEmpty() and cached.isValid())
    Swag.require(surface.paintVertices < firstVertices)
    Swag.require(Slice.equals(first.pixels.toSlice(), cached.pixels.toSlice()))

    let paper = entry.fitted.pixels
    surface.invalidatePhysicalRect({paper.x + 2, paper.y + 2, paper.width * 0.5, paper.height * 0.5})
    surface.paint()
    let clipped = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)
    Swag.require(surface.renderFailure.isEmpty() and clipped.isValid())
    Swag.require(Slice.equals(first.pixels.toSlice(), clipped.pixels.toSlice()))

    view.setPresentationOpacity(0.75)
    surface.invalidate()
    surface.paint()
    Swag.require(surface.renderFailure.isEmpty() and not entry.fitted.image.texture.isValid())

    view.setPresentationOpacity(1)
    view.setZoom(PdfView.ActualSizeZoom * 0.5)
    surface.invalidate()
    surface.paint()
    Swag.require(surface.renderFailure.isEmpty() and entry.fitted.image.texture.isValid())
    Swag.require(entry.fitted.pixels != paper)

    // Both zoom directions reuse the raster during a burst, then render the final placement
    // with the same pixels as a direct zoom to that scale.
    let beforeZoom = entry.fitted.pixels
    view.zoomIn()
    view.zoomIn()
    surface.paint()
    Swag.require(view.zoomTimer and entry.fitted.pixels == beforeZoom)

    view.zoomOut()
    surface.paint()
    Swag.require(view.zoomTimer and entry.fitted.pixels == beforeZoom)

    var settle = TimerEvent{timer: view.zoomTimer}
    view.sendEvent(ref settle)
    surface.paint()
    Swag.require(not view.zoomTimer and entry.fitted.pixels != beforeZoom)
    let settled = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)
    Swag.require(surface.renderFailure.isEmpty() and settled.isValid())

    entry.fitted = {}
    view.setZoom(view.effectiveZoom())
    surface.paint()
    let direct = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)
    Swag.require(surface.renderFailure.isEmpty() and direct.isValid())
    Swag.require(Slice.equals(settled.pixels.toSlice(), direct.pixels.toSlice()))
}
