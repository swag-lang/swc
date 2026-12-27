#global if #os == Swag.TargetOs.Windows
#global private

using Core, Pixel, Pdf

// Full and clipped repaints preserve a fitted page, and a settled zoom repaints its new placement.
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
    let surface = expect app.createSurface(40, 40, 640, 480)
    let view    = PdfView.create(surface.wnd.view)
    view.dockStyle = .Center
    surface.show()
    app.runFrame()
    view.exchangeDocument(ref reader, ref page)
    view.setZoom(PdfView.ActualSizeZoom * 0.6)

    surface.invalidate()
    surface.paint()
    Swag.require(surface.renderFailure.isEmpty(), surface.renderFailure.toString())
    let width  = surface.rc.width
    let height = surface.rc.height
    let first  = surface.captureFrame(0, 0, width, height)
    Swag.require(first.isValid())

    surface.invalidate()
    surface.paint()
    let full = surface.captureFrame(0, 0, width, height)
    Swag.require(surface.renderFailure.isEmpty() and full.isValid())
    Swag.require(Slice.equals(first.pixels.toSlice(), full.pixels.toSlice()))

    let region = view.surfaceRect()
    surface.invalidateRect({region.x + 2, region.y + 2, region.width / 2, region.height / 2})
    surface.paint()
    let clipped = surface.captureFrame(0, 0, width, height)
    Swag.require(surface.renderFailure.isEmpty() and clipped.isValid())
    Swag.require(Slice.equals(first.pixels.toSlice(), clipped.pixels.toSlice()))

    view.zoomIn()
    view.zoomIn()
    view.zoomOut()
    var settle = TimerEvent{timer: unwrap view.zoomTimer}
    view.sendEvent(ref settle)
    surface.paint()
    let zoomed = surface.captureFrame(0, 0, width, height)
    Swag.require(not view.zoomTimer and surface.renderFailure.isEmpty() and zoomed.isValid())
    Swag.require(not Slice.equals(first.pixels.toSlice(), zoomed.pixels.toSlice()))
}
