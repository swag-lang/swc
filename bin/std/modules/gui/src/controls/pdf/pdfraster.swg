#global internal

using Core, Pixel

const PdfRasterItemThreshold = 8_192

struct PdfRasterTile
{
    bounds:      Math.Rectangle
    column, row: s64
    image:       Image
    texture:     Texture
    priority:    f32
}

// All coordinates and paint settings are captured on the window thread.
struct PdfRasterRequest
{
    tiled:                      bool
    width, height:              s32
    scale, density, flatten:    f32
    params:                     PaintParams
    quality:                    PaintQuality
    gridSize:                   Math.Point
    placement:                  Math.Transform2
    base:                       Math.Transform2
    paper:                      Math.Rectangle
    pixels:                     Math.Rectangle
    border, background, shadow: Color
    shadowBlur, shadowOffset:   f32
}

impl PdfRasterRequest
{
    mtd const matches(other: *const PdfRasterRequest)->bool
    {
        if .tiled != other.tiled or
           .scale != other.scale or
           .density != other.density or
           .flatten != other.flatten or
           .params != other.params or
           .quality != other.quality
        {
            return false
        }

        if .tiled
        {
            return .gridSize == other.gridSize
        }

        return .width == other.width and
               .height == other.height and
               .placement == other.placement and
               .paper == other.paper and
               .border == other.border and
               .background == other.background and
               .shadow == other.shadow and
               .shadowBlur == other.shadowBlur and
               .shadowOffset == other.shadowOffset
    }
}

// The job borrows a resident page. Only this worker prepares its mutable vector geometry.
// The window can still read text and present previously completed textures.
#[Swag.NoCopy, Swag.ReflectPublic]
struct PdfRasterJob
{
    task:    Swag.Task
    page:    maybe *PdfResidentPage
    request: PdfRasterRequest
    tiles:   Array!{PdfRasterTile}

    // The worker publishes an immutable prefix after each tile is ready to present.
    published:     Swag.AtomicValue!{u64}
    adopted:       u64
    signalled:     u64
    underPointer:  bool
    fitted:        Image
    fittedTexture: Texture
    owner:         maybe *RenderOgl
    ownerContext:  RenderContext
    #static if #os == Swag.TargetOs.Windows
    {
        peer:           RenderOglPeerContext
        executor:       Swag.Executor
        workerRenderer: RenderOgl
        workerContext:  RenderContext
        workerEpoch, requestedEpoch: u32
        sharedContext:  bool
    }

    failed:     bool
    useCpu:     bool
    bytes:      u64
    dispatched: bool
}

impl PdfView
{
    mtd paintOnWorker(painter: *Painter, surface: maybe *Surface, entry: *PdfResidentPage, box, viewport: Math.Rectangle, scale, flatten: f32, border, background: Color, tiled, singlePage: bool)->bool
    {
        let renderer = painter.renderer()
        let base     = painter.transform()
        let density  = painter.contentScale()
        let theme    = .theme()
        let eligible = surface and
                       painter == ref surface.painter and
                       renderer.needsNativeWindow() and
                       renderer is RenderOgl and
                       base.isTranslationOnly() and
                       (tiled or (singlePage and background.a == 255 and viewport.contains(box)))
        var request = PdfRasterRequest{
            tiled: tiled, scale: scale, density: density, flatten: flatten,
            params: painter.params(), quality: painter.quality(),
            width: tiled ? PdfTileSide : (surface ? surface.rt.colorBuffer.width : 0),
            height: tiled ? PdfTileSide : (surface ? surface.rt.colorBuffer.height : 0),
            gridSize: {box.width * density, box.height * density},
            placement: {scale, 0, 0, scale, base.tx + box.x, base.ty + box.y}, base: base, paper: box,
            border: border, background: background, shadow: theme.colors.floating_Shadow,
            shadowBlur: theme.metrics.floating_ShadowBlur, shadowOffset: theme.metrics.floating_ShadowOffsetY}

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

                if current and tiled
                {
                    .adoptRasterTiles(entry, renderer, .raster.signalled)
                    .paintPendingTiles(painter, surface, entry, box, viewport, scale, flatten, border, background)
                }
                else
                {
                    discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
                }

                return true
            }

            if current
            {
                .adoptRaster(entry, renderer)
                surface!.deferFramePresentation = true
            }

            .raster.clear()
        }

        if eligible and entry.rasterOnCpu and entry.rasterFailed
        {
            if tiled
            {
                .paintPendingTiles(painter, surface, entry, box, viewport, scale, flatten, border, background)
            }
            else
            {
                discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
            }

            return true
        }

        if not eligible or
           entry.rasterFailed or
           entry.page.items.count < PdfRasterItemThreshold or
           (.preparing and .preparingPage == entry) or
           Swag.workerCount() == 0
        {
            return false
        }

        if .zoomTimer
        {
            discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
            return true
        }

        let visible      = Math.Rectangle.intersect(box, viewport)
        var pointer: Math.Point
        let underPointer = tiled and surface and .tilePointer(surface, base, visible, ref pointer)

        // A page encountered earlier in paint order may have queued work for this frame.
        let canReplace = underPointer and not .raster.dispatched and not .raster.underPointer
        if .raster.page and not canReplace
        {
            surface!.deferFramePresentation = true
            discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
            return true
        }

        let unusedTextures: Pdf.PageTextureSource = func(_: *const Pdf.Item, _: u64, _: Pdf.PageImageSize)->Texture => Texture{}
        if tiled
        {
            var missing: Array!{PdfRasterTile}
            expect entry.paintTiles(painter, box, viewport, scale, flatten, unusedTextures, ref missing)
            if not missing.count
            {
                return true
            }

            if .raster.page
            {
                .raster.clear()
            }

            .raster.tiles = #move missing
            if not underPointer
            {
                pointer = {visible.x + visible.width * 0.5, visible.y + visible.height * 0.5}
            }

            .raster.orderTiles({(pointer.x - box.x) * density, (pointer.y - box.y) * density})
        }
        else
        {
            request.width = 0
            expect entry.paintFitted(painter,
                                     surface,
                                     box,
                                     #copy request.placement,
                                     scale * density,
                                     flatten,
                                     border,
                                     background,
                                     unusedTextures,
                                     ref request)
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

        if renderer is RenderOgl as owner
        {
            .raster.queue(entry, request, owner, surface!.renderingContext())
            .raster.underPointer = underPointer
        }

        .ensurePollTimer()
        surface!.deferFramePresentation = true
        if tiled
        {
            .paintPendingTiles(painter, surface, entry, box, viewport, scale, flatten, border, background)
        }
        else
        {
            discard entry.paintZoomPreview(painter, surface, box, scale, border, background)
        }

        return true
    }

    private mtd tilePointer(surface: *Surface, base: Math.Transform2, visible: Math.Rectangle, point: *Math.Point)->bool
    {
        var pos = Input.mousePosition()
        surface.screenToSurface(ref pos)
        deref point = {pos.x - base.tx, pos.y - base.ty}
        return visible.contains(deref point)
    }

    private mtd paintPendingTiles(painter: *Painter, surface: maybe *Surface, entry: *PdfResidentPage, box, viewport: Math.Rectangle, scale, flatten: f32, border, background: Color)
    {
        discard entry.paintZoomPreview(painter, surface, box, scale, border, background, previousOnly: true)
        let unusedTextures: Pdf.PageTextureSource = func(_: *const Pdf.Item, _: u64, _: Pdf.PageImageSize)->Texture => Texture{}
        expect entry.paintTiles(painter, box, viewport, scale, flatten, unusedTextures, cachedOnly: true)
    }

    mtd invalidateRasterTiles()
    {
        let published = .raster.published.loadAcquire()
        if published == .raster.signalled
        {
            return
        }

        let density  = .raster.request.density
        let rect     = .pageRect(.raster.page!.index)
        let origin   = .documentOrigin() + Math.Point{rect.x, rect.y}
        let size     = .viewportSize()
        let viewport = Math.Rectangle{0, 0, size.x, size.y}
        for index in .raster.signalled until published
        {
            let bounds = .raster.tiles[index].bounds
            let tile   = Math.Rectangle{origin.x + bounds.x / density, origin.y + bounds.y / density,
                                        PdfTileSide / density, PdfTileSide / density}
            let visible = Math.Rectangle.intersect(viewport, tile)
            if not visible.isEmpty()
            {
                // Surface paint rounds its logical damage. Enclose the tile before that
                // rounding so the previous preview cannot survive along its last pixel.
                let area = .canvas.localToSurface(visible)
                let x    = Math.floor(area.x)
                let y    = Math.floor(area.y)
                .surface?.invalidateRect({x, y, Math.ceil(area.right()) - x, Math.ceil(area.bottom()) - y})
            }
        }

        .raster.signalled = published
    }

    private mtd adoptRasterTiles(entry: *PdfResidentPage, renderer: IRenderer, published: u64)
    {
        for index in .raster.adopted until published
        {
            let tile    = ref .raster.tiles[index]
            let texture = tile.image.isValid() ? renderer.addImage(tile.image) : tile.texture
            tile.texture    = {}
            tile.image      = {}
            .raster.adopted = index + 1
            if not texture.isValid()
            {
                .handleRasterFailure(entry)
                continue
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

    private mtd adoptRaster(entry: *PdfResidentPage, renderer: IRenderer)
    {
        let request = ref .raster.request
        if request.tiled
        {
            .adoptRasterTiles(entry, renderer, .raster.published.loadAcquire())
        }
        else if .raster.failed
        {
            .handleRasterFailure(entry)
        }
        else if .raster.fittedTexture.isValid() or .raster.fitted.isValid()
        {
            let texture = .raster.fittedTexture.isValid() ? .raster.fittedTexture : renderer.addImage(.raster.fitted)
            .raster.fittedTexture = {}
            if not texture.isValid()
            {
                .handleRasterFailure(entry)
                return
            }

            entry.fitted = {image: {renderer, null, texture}, pixels: request.pixels, transform: request.placement,
                            density: request.density, flatten: request.flatten, targetSize: {request.width, request.height},
                            params: request.params, quality: request.quality, border: request.border.argb,
                            background: request.background.argb}
        }

        if request.tiled and .raster.failed
        {
            .handleRasterFailure(entry)
        }

        entry.bytes = .raster.bytes
    }

    private mtd handleRasterFailure(entry: *PdfResidentPage)
    {
        if .raster.useCpu
        {
            entry.rasterFailed = true
        }
        else
        {
            entry.rasterOnCpu = true
        }
    }
}

impl PdfRasterJob
{
    mtd orderTiles(point: Math.Point)
    {
        for ref tile in .tiles
        {
            tile.priority = viewportTilePriority(tile.bounds, point)
        }

        .tiles.sort(func(a, b) => a.priority <=> b.priority)
    }

    mtd queue(page: *PdfResidentPage, request: PdfRasterRequest, owner: *RenderOgl, ownerContext: RenderContext)
    {
        .page         = page
        .request      = request
        .failed       = false
        .useCpu       = page.rasterOnCpu
        .bytes        = page.bytes
        .owner        = owner
        .ownerContext = ownerContext
    }

    // The paint that queued this job presents its paper or preview before the worker can
    // compete with the window for graphics resources.
    mtd dispatch()
    {
        if .page and not .dispatched
        {
            #static if #os == Swag.TargetOs.Windows
            {
                .dispatchOnExecutor()
            }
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
        if .owner
        {
            let renderer: IRenderer = .owner
            for ref tile in .tiles where tile.texture.isValid()
            {
                renderer.removeTexture(ref tile.texture)
            }

            if .fittedTexture.isValid()
            {
                renderer.removeTexture(ref .fittedTexture)
            }
        }

        .owner        = null
        .page         = null
        .dispatched   = false
        .underPointer = false
        .published.storeRelaxed(0)
        .adopted   = 0
        .signalled = 0
        .tiles.clear()
        .fitted        = {}
        .fittedTexture = {}
        #static if #os == Swag.TargetOs.Windows
        {
            .peer = {}
        }
    }

    mtd stop()
    {
        if .dispatched
        {
            .task.cancel()
            .task.wait()
            if .owner
            {
                let renderer: IRenderer = .owner
                renderer.setCurrentContext(.ownerContext)
            }
        }

        #static if #os == Swag.TargetOs.Windows
        {
            .closeExecutor()
        }

        .clear()
    }
}
