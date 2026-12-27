#global if #os == Swag.TargetOs.Windows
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
    app.useOpenGl()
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
    Swag.require(surface.renderFailure.isEmpty(), surface.renderFailure.toString())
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
    surface.invalidateRect({Math.floor((paper.x + 2) / surface.dpiScale), Math.floor((paper.y + 2) / surface.dpiScale), Math.ceil(paper.width * 0.5 / surface.dpiScale), Math.ceil(paper.height * 0.5 / surface.dpiScale)})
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

// After rejecting an oversized vertex stream, the worker still publishes the fitted page
// and all visible tiles without making the window paint the vector scene on OpenGL.
#[Swag.TestTag("integration.host.windows.stress")]
#test
{
    let fileName = Testing.tempFilePath("gui-pdf-raster-budget-", ".pdf")
    defer discard catch File.delete(fileName)

    var document = Document.create()
    var paper    = Page.create(360, 300)
    document.addPage(#move paper)
    expect document.save(fileName)
    var reader = #move expect Reader.open(fileName.toString())
    var page   = Page.create(360, 300)
    for row in 92
    {
        for column in 92
        {
            let x    = 20 + cast(f32, column) * 3
            let y    = 16 + cast(f32, row) * 2.8
            var shape: LinePathList
            let line = shape.newPath()
            line.start(x, y)
            for segment in 20
            {
                line.lineTo(x + cast(f32, segment + 1) * 0.14, y + ((segment & 1) == 0 ? 1.6 : 0))
            }

            page.addPath(shape, fill: false, stroke: true, strokeWidth: 0.6)
        }
    }

    var app: Application
    app.useOpenGl()
    let surface = expect app.createSurface(40, 40, 640, 480)
    let view    = PdfView.create(surface.wnd.view)
    view.dockStyle = .Center
    surface.show()
    app.runFrame()
    view.exchangeDocument(ref reader, ref page)

    view.setZoom(PdfView.ActualSizeZoom * 0.6)
    surface.paint()
    let entry = unwrap view.cache.resident(0)
    Swag.require(view.raster.page == entry and not view.raster.useCpu)
    finishRaster(ref app, view)
    Swag.require(entry.rasterOnCpu and not entry.rasterFailed and entry.fitted.image.texture.isValid())

    view.setZoom(PdfView.ActualSizeZoom * 3.4)
    view.showPosition(0, {32, 28})
    surface.paint()
    Swag.require(view.raster.page == entry and view.raster.useCpu and view.raster.tiles.count > 0)
    let requested = view.raster.tiles.count
    finishRaster(ref app, view)
    Swag.require(entry.tiles.count() == requested and not entry.rasterFailed)
    Swag.require(surface.renderFailure.isEmpty() and app.rendererOgl.deviceResets == 0)
}

func finishRaster(app: *Application, view: *PdfView)
{
    Threading.waitUntil("the rasterization of the page", func|app, view|()->bool
    {
        app.runFrame()
        return not view.raster.page
    })

    Swag.require(view.surface!.renderFailure.isEmpty())
}

#[Swag.TestTag("integration.host.windows")]
#test
{
    var job: PdfRasterJob
    for column in 3
    {
        job.tiles.add({bounds: {column * PdfTileSide, 0, PdfTileSide, PdfTileSide}, column: cast(s64, column)})
    }

    // The pixel on a shared edge belongs to the tile on its right.
    job.orderTiles({PdfTileSide, PdfTileSide / 2})
    Swag.require(job.tiles[0].column == 1)
    Swag.require(job.tiles[1].column == 0)
    Swag.require(job.tiles[2].column == 2)
}

// Exercise the offscreen worker at the same density threshold as the view, then draw the
// same fitted page and tiles synchronously to compare the complete native target.
#[Swag.TestTag("integration.host.windows.stress")]
#test
{
    let fileName = Testing.tempFilePath("gui-pdf-raster-worker-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Document.create()
    var authored = Page.create(360, 300)
    for row in 92
    {
        for column in 92
        {
            let x    = 20 + cast(f32, column) * 3
            let y    = 16 + cast(f32, row) * 2.8
            var shape: LinePathList
            let line = shape.newPath()
            line.start(x, y)
            line.lineTo(x + 2.3, y + 1.7)
            authored.addPath(shape, fill: false, stroke: true, strokeWidth: 0.6)
        }
    }

    authored.addText("Offscreen", 24, 268, 14)
    document.addPage(#move authored)
    expect document.save(fileName)
    var reader = #move expect Reader.open(fileName.toString())
    var page   = #move expect reader.loadPage(0)

    var app: Application
    app.useOpenGl()
    let surface = expect app.createSurface(40, 40, 640, 480)
    let view    = PdfView.create(surface.wnd.view)
    view.dockStyle = .Center
    surface.show()
    app.runFrame()
    view.exchangeDocument(ref reader, ref page)

    let entry = unwrap view.cache.resident(0)
    for scale in [0.85_f32, 3.4_f32]
    {
        entry.rasterFailed = false
        if scale > 1
        {
            // Supersede an active request before the final zoom receives its tiles.
            view.setZoom(scale - 0.25)
            surface.paint()
            Swag.require(view.raster.page == entry)
            view.raster.dispatch()
        }

        view.setZoom(scale)
        view.showPosition(0, {32, 28})
        surface.paint()
        Swag.require(view.raster.page == entry)
        finishRaster(ref app, view)
        Swag.require(not entry.rasterFailed and surface.renderFailure.isEmpty())
        let background = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)

        entry.rasterFailed  = true
        entry.preparedScale = view.flattenScale()
        entry.fitted        = {}
        entry.tiles         = {}
        entry.previousTiles = {}
        surface.invalidate()
        surface.paint()
        let direct = surface.captureFrame(0, 0, surface.rc.width, surface.rc.height)
        Swag.require(direct.isValid() and background.isValid())
        Swag.require(Slice.equals(background.pixels.toSlice(), direct.pixels.toSlice()))
    }
}
