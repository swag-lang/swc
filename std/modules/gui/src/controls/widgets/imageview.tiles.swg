#global internal

using Core, Pixel

#[Swag.NoCopy]
struct ViewportImageTile
{
    renderer: maybe IRenderer
    texture:  Texture
}

impl ViewportImageTile
{
    mtd opDrop()
    {
        if .renderer and .texture.isValid()
        {
            var texture = .texture
            .texture = {}
            .renderer.removeTexture(ref texture)
        }
    }
}

struct ImageViewTilePixels
{
    bounds: Math.Rectangle
    image:  Image
}

struct ImageViewTileLayer
{
    tiles:    ViewportTileCache!{ViewportImageTile}
    coverage: Math.Rectangle
    size:     Math.Point
    scale:    f32
}

struct ImageViewTileRender
{
    current:        ImageViewTileLayer
    previous:       ImageViewTileLayer
    requested:      Array!{Math.Rectangle}
    task:           Swag.Task!{Array!{ImageViewTilePixels}}
    taskScale:      f32
    taskViewport:   Math.Rectangle
    late rasterize: PaintImageRegion
}

impl ImageViewTileRender
{
    mtd cancel()
    {
        if .task.isPending()
        {
            .task.cancel()
        }
        else if .task.isDone()
        {
            discard catch .task.take()
        }
    }

    mtd clear()
    {
        .cancel()
        .task.wait()
        if .task.isDone()
        {
            discard catch .task.take()
        }

        .current  = {}
        .previous = {}
        .requested.clear()
    }

    mtd upload(renderer: IRenderer, bounds: Math.Rectangle, image: *const Image)->Texture
        where .current.tiles keeps renderer
        where ends .current.tiles
    {
        let texture  = image.isValid() ? renderer.addImage(deref image) : Texture{}
        var retained = ViewportImageTile{renderer, texture}
        if let tile = .current.tiles.find(bounds)
        {
            deref tile = #move retained
        }
        else
        {
            discard .current.tiles.add(bounds, #move retained)
        }

        return texture
    }
}

private alias PaintImageRegion = func||(bounds: Math.Rectangle)->Image

// Rasterizes a tile and runs the pixel filter of the view over it, when there is one.
private func presentTile(rasterize: PaintImageRegion, filter: maybe *const ImageViewFilterState, bounds: Math.Rectangle)->Image
{
    if not filter
    {
        return rasterize(bounds)
    }

    let source = rasterize(bounds)
    return filter.filtered(ref source)
}

// Returns the texels a tile holds: its own, and one more on each side when smooth sampling reads
// its neighbours, so two tiles blend alike along the edge they share.
private func borderedTile(bounds: Math.Rectangle, size: Math.Point, bordered: bool)->Math.Rectangle
{
    if not bordered
    {
        return bounds
    }

    return Math.Rectangle.intersect({bounds.x - 1, bounds.y - 1, bounds.width + 2, bounds.height + 2},
                                    {0, 0, Math.ceil(size.x), Math.ceil(size.y)})
}

private func rasterizeTiles(rasterize: PaintImageRegion, filter: maybe *const ImageViewFilterState, size: Math.Point, bordered: bool, requested: [..] const Math.Rectangle)->Array!{ImageViewTilePixels}
{
    var completed: #returntype
    if Swag.isCancelled()
    {
        return completed
    }

    completed.reserve(requested.count)
    for block in viewportTileBlocks(requested)
    {
        if Swag.isCancelled()
        {
            break
        }

        // A ready row can leave two rectangles at the new zoom. Rasterize each contiguous
        // piece once and keep its tiles independently reusable when the viewport moves.
        let tiles = requested[block.first until block.end]
        if tiles.count > 1
        {
            let whole = borderedTile(block.bounds, size, bordered)
            let image = presentTile(rasterize, filter, whole)
            if image.isValid() and not Swag.isCancelled()
            {
                for bounds in tiles
                {
                    var clip = borderedTile(bounds, size, bordered)
                    clip.x -= whole.x
                    clip.y -= whole.y
                    completed.add({bounds, image.cropped(clip)})
                }

                continue
            }
        }

        for bounds in tiles
        {
            if Swag.isCancelled()
            {
                break
            }

            var image = presentTile(rasterize, filter, borderedTile(bounds, size, bordered))
            if Swag.isCancelled()
            {
                return completed
            }

            completed.add({bounds, #move image})
        }
    }

    return completed
}

// Picks the coarsest power-of-two grid that still supplies a sample per device pixel.
// Beyond native size, every zoom and pan uses the same original texels.
private func imageSampleStep(deviceZoom: f32)->s32
{
    var step = 1_s32
    while deviceZoom * step <= 0.5 and step < 1 << 20
    {
        step *= 2
    }

    return step
}

private func sampleImageRegion(image: *const Image, bounds: Math.Rectangle, step: s32)->Image
{
    let width  = cast(s32, bounds.width)
    let height = cast(s32, bounds.height)
    let startX = cast(s64, bounds.x) * step + step / 2
    let startY = cast(s64, bounds.y) * step + step / 2
    var result = Image.create(width, height, image.pixelFormat, alphaMode: image.alphaMode)
    if not result.isValid()
    {
        return result
    }

    result.setColorEncoding(image.colorEncoding)

    let bytes = cast(u64, image.bytesPerPixel)
    for y in height
    {
        let sourceY = Math.min(startY + cast(s64, y) * step, cast(s64, image.height) - 1)
        let source  = image.pixels.storage() + cast(u64, image.height - 1 - sourceY) * cast(u64, image.rowStride)
        var target  = result.pixels.storage() + cast(u64, height - 1 - y) * cast(u64, result.rowStride)
        if step == 1
        {
            Memory.copy(target, source + cast(u64, startX) * bytes, cast(u64, width) * bytes)
            continue
        }

        for x in width
        {
            let sourceX = Math.min(startX + cast(s64, x) * step, cast(s64, image.width) - 1)
            Memory.copy(target, source + cast(u64, sourceX) * bytes, bytes)
            target += bytes
        }
    }

    return result
}

private func tilePixels(rect, source: Math.Rectangle, density: Math.Point)->Math.Rectangle
{
    return {(rect.x - source.x) * density.x, (rect.y - source.y) * density.y,
            rect.width * density.x, rect.height * density.y}
}

private func visibleTileCoverage(layer: *const ImageViewTileLayer, viewport: Math.Rectangle, scale: f32)->f32
{
    let area = layer.coverage
    if area.isEmpty()
    {
        return 0
    }

    let ratio   = scale / layer.scale
    let covered = Math.Rectangle.intersect(viewport, {area.x * ratio, area.y * ratio, area.width * ratio, area.height * ratio})
    return covered.width * covered.height
}

private func paintPreviousTiles(painter: *Painter, layer: *ImageViewTileLayer, bounds: Math.Rectangle, source: Math.Rectangle, density: Math.Point, ratio: f32, overview: Brush)
{
    let area   = Math.Rectangle{bounds.x * ratio, bounds.y * ratio, bounds.width * ratio, bounds.height * ratio}
    let shared = Math.Rectangle.intersect(area, layer.coverage)
    let origin = Math.Point{source.x, source.y}
    if shared.isEmpty()
    {
        painter.fillRect(viewportTileDestination(painter, bounds, origin, density), overview)
        return
    }

    // Draw the two resolutions in disjoint rectangles so translucent content is blended once.
    let oldDensity = Math.Point{density.x * ratio, density.y * ratio}
    let margins    = [Math.Rectangle{area.x, area.y, area.width, shared.y - area.y},
                      Math.Rectangle{area.x, shared.bottom(), area.width, area.bottom() - shared.bottom()},
                      Math.Rectangle{area.x, shared.y, shared.x - area.x, shared.height},
                      Math.Rectangle{shared.right(), shared.y, area.right() - shared.right(), shared.height}]
    for margin in margins where not margin.isEmpty()
    {
        painter.fillRect(viewportTileDestination(painter, margin, origin, oldDensity), overview)
    }

    let grid = ViewportTileGrid.create(layer.size, shared)
    for row in grid.firstRow until grid.endRow
    {
        for column in grid.firstColumn until grid.endColumn
        {
            let tileBounds  = grid.bounds(column, row)
            let clipped     = Math.Rectangle.intersect(tileBounds, shared)
            let destination = viewportTileDestination(painter, clipped, origin, oldDensity)
            let tile        = layer.tiles.find(tileBounds)
            if tile and tile.texture.isValid()
            {
                let region = Math.Rectangle{clipped.x - tileBounds.x, clipped.y - tileBounds.y, clipped.width, clipped.height}
                painter.drawTexture(destination, region, tile.texture, overview.color)
            }
            else
            {
                painter.fillRect(destination, overview)
            }
        }
    }
}

private func readImageTile(reader: *const ImageReader, index: u32, bounds: Math.Rectangle, step: s32)->Image
{
    let frame  = ref reader.info.frames[index]
    let x      = cast(s32, bounds.x * step)
    let y      = cast(s32, bounds.y * step)
    let width  = cast(s32, Math.min(cast(s64, bounds.width) * step, frame.width - x))
    let height = cast(s32, Math.min(cast(s64, bounds.height) * step, frame.height - y))
    return catch reader.readRegion(index, x, y, width, height, step) orelse Image{}
}

impl ImageView
{
    mtd clearDrawing()
    {
        .tileRender.clear()
        .tiledImage = false
        .regionReader.close()
        Swag.drop(ref .drawing, 1)
        Swag.init(ref .drawing, 1)
    }

    mtd paintTiledContent(painter: *Painter, client: Math.Rectangle)
    {
        painter.fillRect(client, .themeColors().view_Bk)
        let displayed = Math.Rectangle.intersect(client, .contentRect())
        if displayed.isEmpty()
        {
            return
        }

        painter.pushClippingRect(displayed)
        defer painter.popClippingRect()
        if painter.isEmptyClippingRect()
        {
            return
        }

        let vector = .hasDrawing()
        let frame  = .regionFrame()
        let format = frame ? frame.pixelFormat : .image.pixelFormat
        if vector or format.hasAlpha()
        {
            painter.fillRect(displayed, Brush.createHatch(.CheckBoardLarge, .themeColors().colorPicker_BackAlpha))
        }

        let source    = .sourceRect()
        let density   = painter.contentScale()
        let zoom      = .effectiveZoom()
        let base      = painter.transform()
        let transform = .transformedPaint(base, {source.horzCenter(), source.vertCenter()})
        painter.setTransform(transform)
        defer painter.setTransform(base)

        let sampling = painter.interpolationMode()
        painter.setInterpolationMode(.sampling)
        defer painter.setInterpolationMode(sampling)

        let filtered = .filteredTexture(painter)
        let overview = filtered.isValid() ? filtered : .uploadedTexture
        let tint     = .themeColors().imageRect_Fg
        if overview.isValid() and
           source.width * density <= overview.width + 0.5 and
           source.height * density <= overview.height + 0.5
        {
            .tileRender.cancel()
            painter.drawTexture(source, overview, tint)
            return
        }

        let inverse = transform.inverse()
        let visible = Math.Rectangle.intersect(source, inverse.transformBounds(painter.clippingRect()))
        if visible.isEmpty()
        {
            return
        }

        let viewport = inverse.transformBounds(base.transformBounds(displayed))
        var rasterize:   PaintImageRegion
        var scale:       f32
        var tileDensity: Math.Point
        var size:        Math.Point
        if vector
        {
            let drawing = ref .drawing
            scale       = zoom * density
            tileDensity = {density, density}
            size        = {source.width * density, source.height * density}
            rasterize   = func|drawing, scale|(bounds: Math.Rectangle)->Image =>
                drawing.rasterizeRegion(bounds.x, bounds.y, cast(s32, bounds.width), cast(s32, bounds.height), scale)
        }
        else
        {
            let image  = ref .image
            let width  = frame ? frame.width : image.width
            let height = frame ? frame.height : image.height
            let step   = imageSampleStep(Math.max(source.width / width, source.height / height) * density)
            scale       = 1.0_f32 / step
            size        = {width * scale, height * scale}
            tileDensity = {size.x / source.width, size.y / source.height}
            if frame
            {
                let reader = ref .regionReader
                let index  = .regionIndex
                rasterize = func|reader, index, step|(bounds: Math.Rectangle)->Image => readImageTile(reader, index, bounds, step)
            }
            else
            {
                rasterize = func|image, step|(bounds: Math.Rectangle)->Image => sampleImageRegion(image, bounds, step)
            }
        }

        .paintTiles(painter,
                    source,
                    tilePixels(visible, source, tileDensity),
                    tilePixels(viewport, source, tileDensity),
                    size,
                    tileDensity,
                    scale,
                    rasterize,
                    overview,
                    retainPrevious: vector and overview.isValid())
    }

    private mtd paintTiles(painter: *Painter, source, pixels, viewport: Math.Rectangle, size, density: Math.Point, scale: f32, rasterize: PaintImageRegion, overview: Texture, retainPrevious: bool)
    {
        let render   = ref .tileRender
        let renderer = painter.renderer()
        let capacity = ViewportTileGrid.capacity({viewport.width, viewport.height})
        if scale != render.current.scale
        {
            if retainPrevious and scale == render.previous.scale
            {
                swap(ref render.current, ref render.previous)
            }
            // A new scale may have only its priority row. Keep the older layer if
            // it offers more usable detail in the next viewport.
            else if retainPrevious and
                    not render.current.coverage.isEmpty() and
                    visibleTileCoverage(ref render.current, viewport, scale) >= visibleTileCoverage(ref render.previous, viewport, scale)
            {
                render.previous = #move render.current
            }
            else
            {
                render.current = {}
            }

            render.current.scale = scale
        }

        render.current.size = size
        render.current.tiles.begin()
        render.previous.tiles.trim(capacity)
        render.previous.tiles.begin()
        var coverage    = Math.Rectangle.intersect(render.current.coverage, viewport)
        let usePrevious = retainPrevious and render.previous.tiles.count() != 0

        if render.task.isPending() and (render.taskScale != scale or not render.taskViewport.intersects(viewport))
        {
            render.task.cancel()
        }

        if render.task.isDone()
        {
            let completed = catch render.task.take() orelse {}
            if render.taskScale == scale
            {
                for ref tile in completed
                {
                    discard render.upload(renderer, tile.bounds, ref tile.image)
                }
            }
        }

        let bordered   = .sampling == .Linear and not .hasDrawing()
        let filter     = .pixelFilter.isActive() and not .hasDrawing() ? ref .pixelFilter : null
        let tint       = .themeColors().imageRect_Fg
        let background = .surface != null and (overview.isValid() or .regionReader.isOpen())
        let idle       = not render.task.isPending() and not render.task.isDone()
        let canSubmit  = background and idle
        if canSubmit
        {
            render.requested.clear()
        }

        let grid     = ViewportTileGrid.create(size, pixels)
        let fallback = Brush{type: .Texture, texture: overview, color: tint, uvMode: .Fill,
                             hasPaintRect: true, paintRect: source}
        var usedFallback = false
        for row in grid.firstRow until grid.endRow
        {
            for column in grid.firstColumn until grid.endColumn
            {
                let bounds  = grid.bounds(column, row)
                let tile    = render.current.tiles.find(bounds)
                var texture = tile ? tile.texture : Texture{}
                if idle and (not tile or (texture.width > 0 and not texture.isValid()))
                {
                    if background
                    {
                        render.requested.add(bounds)
                    }
                    else
                    {
                        let image = presentTile(rasterize, filter, borderedTile(bounds, size, bordered))
                        texture = render.upload(renderer, bounds, ref image)
                    }
                }

                if texture.isValid()
                {
                    if retainPrevious
                    {
                        if coverage.isEmpty()
                        {
                            coverage = bounds
                        }
                        else
                        {
                            coverage.expandToInclude(bounds)
                        }
                    }

                    let destination = viewportTileDestination(painter, bounds, {source.x, source.y}, density)
                    if bordered
                    {
                        // The texture spans its border too, and only the tile's own area is covered.
                        let held  = borderedTile(bounds, size, bordered)
                        let brush = Brush{type: .Texture, texture: texture, color: tint, uvMode: .Fill, hasPaintRect: true,
                                          paintRect: {source.x + held.x / density.x, source.y + held.y / density.y,
                                                      held.width / density.x, held.height / density.y}}
                        painter.fillRect(destination, brush)
                    }
                    else
                    {
                        painter.drawTexture(destination, texture, tint)
                    }
                }
                else if usePrevious
                {
                    usedFallback = true
                    paintPreviousTiles(painter, ref render.previous, bounds, source, density, render.previous.scale / scale, fallback)
                }
                else if overview.isValid()
                {
                    let destination = viewportTileDestination(painter, bounds, {source.x, source.y}, density)
                    painter.fillRect(Math.Rectangle.intersect(destination, source), fallback)
                }
            }
        }

        if usePrevious and not usedFallback
        {
            let full = ViewportTileGrid.create(size, viewport)
            if grid.firstColumn == full.firstColumn and
               grid.endColumn == full.endColumn and
               grid.firstRow == full.firstRow and
               grid.endRow == full.endRow
            {
                render.previous = {}
            }
        }

        // Share the viewport's texture budget between the two zoom levels.
        render.current.coverage = coverage
        render.current.tiles.trim(2 * capacity - render.previous.tiles.count())
        if canSubmit and render.requested.count
        {
            if retainPrevious and render.current.tiles.count() == 0
            {
                .prioritizeTileRow(painter, source, pixels, density)
            }

            render.taskScale    = scale
            render.taskViewport = pixels
            render.rasterize    = rasterize
            render.task.submit(func|render, filter, size, bordered|()->Array!{ImageViewTilePixels} =>
                               rasterizeTiles(render.rasterize, filter, size, bordered, render.requested.toSlice()),
                               .taskNotifier(ref render.task))
        }
    }

    // Let the first new tiles sharpen the area the user is looking at. The next
    // paint after delivery collects the remaining rows from the current viewport.
    private mtd prioritizeTileRow(painter: *Painter, source, pixels: Math.Rectangle, density: Math.Point)
    {
        let requested = ref .tileRender.requested
        if requested.count < 2 or requested[0].y == requested.back().y
        {
            return
        }

        var focus = Math.Point{pixels.horzCenter(), pixels.vertCenter()}
        if let surface = .surface where surface.app.usesNativeWindows()
        {
            var pointer = Input.mousePosition()
            surface.screenToSurface(ref pointer)
            let local = painter.transform().inverse().transformPoint({pointer.x, pointer.y})
            let pixel = Math.Point{(local.x - source.x) * density.x, (local.y - source.y) * density.y}
            if pixels.contains(pixel)
            {
                focus = pixel
            }
        }

        let row = viewportPriorityRow(requested.toSlice(), focus)
        requested.resize(row.end)
        if row.first
        {
            requested.removeAtOrdered(0, row.first)
        }
    }
}
