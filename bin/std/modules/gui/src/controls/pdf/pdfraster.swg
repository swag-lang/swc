#global internal

using Core, Pixel

struct PdfRasterTile
{
    bounds: Math.Rectangle
    column, row: s64
    image: Image
}

// All coordinates and paint settings are captured on the window thread.
struct PdfRasterRequest
{
    tiled:     bool
    width, height: s32
    scale, density, flatten: f32
    params:    PaintParams
    quality:   PaintQuality
    gridSize:  Math.Point
    placement: Math.Transform2
    base:      Math.Transform2
    paper:     Math.Rectangle
    pixels:    Math.Rectangle
    border, background, shadow: Color
    shadowBlur, shadowOffset: f32
}

impl PdfRasterRequest
{
    mtd const matches(other: *const PdfRasterRequest)->bool
    {
        if .tiled != other.tiled or .scale != other.scale or .density != other.density or
           .flatten != other.flatten or .params != other.params or .quality != other.quality
        {
            return false
        }

        if .tiled
        {
            return .gridSize == other.gridSize
        }

        return .width == other.width and .height == other.height and
               .placement == other.placement and .paper == other.paper and
               .border == other.border and .background == other.background and .shadow == other.shadow and
               .shadowBlur == other.shadowBlur and .shadowOffset == other.shadowOffset
    }
}

// The job borrows a resident page. Only this worker prepares its mutable vector geometry.
// The window can still read text and present previously completed textures.
#[Swag.NoCopy]
struct PdfRasterJob
{
    task:    Swag.Task
    page:    maybe *PdfResidentPage
    request: PdfRasterRequest
    tiles:   Array!{PdfRasterTile}
    fitted:  Image
    failed:  bool
    bytes:   u64
    dispatched: bool
}

impl PdfView
{
    mtd paintOnWorker(painter: *Painter, surface: maybe *Surface, entry: *PdfResidentPage, box, viewport: Math.Rectangle,
                      scale, flatten: f32, border, background: Color, tiled, singlePage: bool)->bool
    {
        let renderer = painter.renderer()
        let base     = painter.transform()
        let density  = painter.contentScale()
        let theme    = .theme()
        let eligible = surface and painter == ref surface.painter and renderer.needsNativeWindow() and renderer is RenderOgl and
                       base.isTranslationOnly() and not entry.rasterFailed and
                       (tiled or (singlePage and background.a == 255 and viewport.contains(box)))
        var request = PdfRasterRequest{
            tiled: tiled, scale: scale, density: density, flatten: flatten,
            params: painter.params(), quality: painter.quality(),
            width: tiled ? PdfTileSide : (surface ? surface.rt.colorBuffer.width : 0),
            height: tiled ? PdfTileSide : (surface ? surface.rt.colorBuffer.height : 0),
            gridSize: {box.width * density, box.height * density},
            placement: {scale, 0, 0, scale, base.tx + box.x, base.ty + box.y}, base: base, paper: box,
            border: border, background: background, shadow: theme.colors.floating_Shadow,
            shadowBlur: theme.metrics.floating_ShadowBlur, shadowOffset: theme.metrics.floating_ShadowOffsetY,
        }

        if .raster.page == entry
        {
            let current = eligible and .raster.request.matches(ref request)
            if not .raster.isDone()
            {
                if not current
                {
                    .raster.cancel()
                    if not .raster.page
                    {
                        .invalidate()
                    }
                }

                if surface
                {
                    surface.deferFramePresentation = true
                }

                discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
                return true
            }

            if current
            {
                .adoptRaster(entry, renderer)
                surface!.deferFramePresentation = true
            }

            .raster.clear()
        }

        if not eligible or entry.rasterFailed or entry.page.items.count < 8192 or
           (.preparing and .preparingPage == entry) or Swag.workerCount() == 0
        {
            return false
        }

        if .zoomTimer
        {
            discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
            return true
        }

        if .raster.page
        {
            surface!.deferFramePresentation = true
            discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
            return true
        }

        let unusedTextures: Pdf.PageTextureSource = func(_: *const Pdf.Item, _: u64)->Texture => Texture{}
        if tiled
        {
            expect entry.paintTiles(painter, box, viewport, scale, flatten, unusedTextures, ref .raster.tiles)
            if not .raster.tiles.count
            {
                return true
            }
        }
        else
        {
            request.width = 0
            expect entry.paintFitted(painter, surface, box, request.placement, scale * density, flatten, border,
                                     background, unusedTextures, ref request)
            if request.width <= 0
            {
                if request.width < 0
                {
                    entry.rasterNeedsFullPaint = false
                    return true
                }

                // Request a full repaint once for a partially damaged page. A parent can
                // permanently clip the paper, in which case the surface path draws it.
                if entry.rasterNeedsFullPaint or not surface!.renderFailure.isEmpty()
                {
                    entry.rasterNeedsFullPaint = false
                    return false
                }

                entry.rasterNeedsFullPaint = true
                .invalidate()
                return true
            }

            entry.rasterNeedsFullPaint = false
        }

        .raster.queue(entry, request)
        .ensurePollTimer()
        surface!.deferFramePresentation = true
        discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
        return true
    }

    private mtd adoptRaster(entry: *PdfResidentPage, renderer: IRenderer)
    {
        if .raster.failed
        {
            entry.rasterFailed = true
            return
        }

        let request = ref .raster.request
        if request.tiled
        {
            for ref tile in .raster.tiles where tile.image.isValid()
            {
                let texture = renderer.addImage(tile.image)
                if not texture.isValid()
                {
                    entry.rasterFailed = true
                    return
                }

                var stored = PdfPageTile{renderer, null, texture}
                if let previous = entry.tiles.find(tile.bounds)
                {
                    deref previous = #move stored
                }
                else
                {
                    discard entry.tiles.add(tile.bounds, #move stored)
                }
            }
        }
        else if .raster.fitted.isValid()
        {
            let texture = renderer.addImage(.raster.fitted)
            if not texture.isValid()
            {
                entry.rasterFailed = true
                return
            }

            entry.fitted = {image: {renderer, null, texture}, pixels: request.pixels, transform: request.placement,
                            density: request.density, flatten: request.flatten, targetSize: {request.width, request.height},
                            params: request.params, quality: request.quality, border: request.border.argb,
                            background: request.background.argb}
        }

        entry.bytes = .raster.bytes
    }
}

impl PdfRasterJob
{
    mtd queue(page: *PdfResidentPage, request: PdfRasterRequest)
    {
        .page    = page
        .request = request
        .failed  = false
        .bytes   = page.bytes
    }

    // The paint that queued this job presents its paper or preview before the worker can
    // compete with the window for graphics resources.
    mtd dispatch()
    {
        if .page and not .dispatched
        {
            .dispatched = true
            let job = me
            .task.submit(func|job|() { job.run() })
        }
    }

    mtd const isDone()->bool => .dispatched and .task.isDone()

    mtd cancel()
    {
        if .dispatched
        {
            .task.cancel()
        }
        else
        {
            .clear()
        }
    }

    mtd clear()
    {
        .page       = null
        .dispatched = false
        .tiles.clear()
        .fitted = {}
    }

    mtd stop()
    {
        if .dispatched
        {
            .task.cancel()
            .task.wait()
        }

        .clear()
    }

    private mtd run()
    {
        catch .rasterize() { .failed = true }
    }

    private mtd rasterize() fail
    {
        let request = ref .request
        let page    = ref .page!.page
        defer if not Swag.isCancelled()
        {
            .bytes = page.memoryUsage()
        }

        if not Swag.isCancelled() and not request.tiled and page.parallelPrepareWorkers() > 1
        {
            page.prepare(request.flatten)
        }

        if Swag.isCancelled()
        {
            return
        }

        var ogl: RenderOgl
        ogl.setOffscreen()
        let renderer: IRenderer = ref ogl
        var context = try renderer.createContext(null, request.width, request.height)
        defer renderer.deleteContext(ref context)
        renderer.begin(context)
        renderer.init()
        defer renderer.end()

        var fonts: Pdf.RenderFontCache
        fonts.reset(page.fonts.count)
        var textures: Array!{Texture}
        for ref item in page.items where item.kind == .Image or item.hasMask
        {
            textures.add({})
        }

        defer
        {
            for ref texture in textures
            {
                renderer.removeTexture(texture)
            }
        }

        let slots = textures.toSlice()
        let textureSource = func|renderer, slots|(item: *const Pdf.Item, index: u64)->Texture
        {
            let texture = ref slots[index]
            if not texture.isValid()
            {
                let image = item.kind == .Image ? (unwrap item.imageValue()) : ref item.maskImage
                deref texture = renderer.addImage(deref image)
            }

            return deref texture
        }

        var target: RenderTarget
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.setContentScale(request.density)
        if request.tiled
        {
            var paintIndex: Pdf.TilePaintIndex
            var targets: Array!{*RenderTarget}
            defer
            {
                for owned in targets
                {
                    renderer.releaseRenderTarget(owned)
                }
            }

            painter.begin()
            for ref tile in .tiles
            {
                if Swag.isCancelled()
                {
                    painter.end()
                    return
                }

                let owned = renderer.acquireRenderTarget(request.width, request.height)
                targets.add(owned)
                if not owned.colorBuffer.isValid()
                {
                    painter.end()
                    .failed = true
                    return
                }

                try recordPdfTile(ref painter, owned, page, ref fonts, ref paintIndex, request.gridSize,
                                  tile.bounds, tile.column, tile.row, request.scale, request.flatten, textureSource,
                                  cancellable: true)
            }

            painter.end()
            if Swag.isCancelled()
            {
                return
            }

            try renderer.draw(ref painter)
            for ref tile, index in .tiles
            {
                if Swag.isCancelled()
                {
                    return
                }

                tile.image = renderer.readRenderTarget(targets[index], 0, 0, request.width, request.height)
                if not tile.image.isValid()
                {
                    .failed = true
                    return
                }
            }
        }
        else
        {
            target = renderer.createRenderTarget(request.width, request.height)
            if not target.colorBuffer.isValid()
            {
                .failed = true
                return
            }

            painter.begin()
            painter.bindRenderTarget(ref target)
            painter.setColorMaskFull()
            painter.clear(request.background)
            painter.setColorMaskColor()
            painter.setParams(request.params, PaintParams.Default & ~request.params)
            painter.setQuality(request.quality)
            painter.setTransform(request.base)
            var theme: Theme
            theme.colors.floating_Shadow          = request.shadow
            theme.metrics.floating_ShadowBlur     = request.shadowBlur
            theme.metrics.floating_ShadowOffsetY  = request.shadowOffset
            theme.drawFloatingShadow(ref painter, request.paper, 0)
            painter.fillRect(request.paper, Color.fromArgb(Argb.White))
            painter.drawRect(request.paper, request.border, 1)
            painter.pushClippingRect(request.paper)
            try Pdf.drawPageItems(ref painter, page, request.placement, request.scale * request.density,
                                  request.flatten, ref fonts, "", textureSource, textBoundsMode: .Record, cancellable: true)
            painter.popClippingRect()
            painter.unbindRenderTarget()
            painter.end()
            if Swag.isCancelled()
            {
                return
            }

            try renderer.draw(ref painter)
            let pixels = request.pixels
            .fitted = renderer.readRenderTarget(ref target, cast(s32, pixels.x), cast(s32, pixels.y),
                                                cast(s32, pixels.width), cast(s32, pixels.height))
            .failed = not .fitted.isValid()
        }
    }
}
