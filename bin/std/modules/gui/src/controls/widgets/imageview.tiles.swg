#global internal

using Core, Pixel

#[Swag.NoCopy]
struct ViewportImageTile
{
    renderer: IRenderer?
    texture:  Texture
}

impl ViewportImageTile
{
    mtd opDrop()
    {
        if .renderer and .texture.isValid()
        {
            .renderer.removeTexture(&.texture)
        }
    }
}

struct ImageViewTilePixels
{
    bounds: Math.Rectangle
    image:  Image
}

struct ImageViewTileRender
{
    tiles:          ViewportTileCache!{ViewportImageTile}
    requested:      Array!{Math.Rectangle}
    task:           Swag.Task!{Array!{ImageViewTilePixels}}
    taskScale:      f32
    taskViewport:   Math.Rectangle
    scale:          f32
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

        .tiles.clear()
        .requested.clear()
        .scale = 0
    }

    mtd upload(renderer: IRenderer, bounds: Math.Rectangle, image: const *Image)->Texture
    {
        let texture  = image.isValid() ? renderer.addImage(image[]) : Texture{}
        var retained = ViewportImageTile{renderer, texture}
        if let tile = .tiles.find(bounds)
        {
            tile[] = #move retained
        }
        else
        {
            discard .tiles.add(bounds, #move retained)
        }

        return texture
    }
}

private alias PaintImageRegion = func||(bounds: Math.Rectangle)->Image

private func rasterizeTiles(rasterize: PaintImageRegion, requested: const [..] Math.Rectangle)->Array!{ImageViewTilePixels}
{
    var completed: #returntype
    if Swag.isCancelled()
    {
        return completed
    }

    // At a new zoom the missing tiles cover one rectangle. Render it once and split the
    // pixels for reuse when the viewport moves.
    var region = requested[0]
    var area   = 0.0_f64
    for bounds in requested
    {
        region.expandToInclude(bounds)
        area += cast(f64, bounds.width) * bounds.height
    }

    if requested.count > 1 and area == cast(f64, region.width) * region.height
    {
        let image = rasterize(region)
        if image.isValid() and not Swag.isCancelled()
        {
            completed.reserve(requested.count)
            for bounds in requested
            {
                let clip = Math.Rectangle{bounds.x - region.x, bounds.y - region.y, bounds.width, bounds.height}
                completed.add({bounds, image.cropped(clip)})
            }

            return completed
        }
    }

    for bounds in requested
    {
        if Swag.isCancelled()
        {
            break
        }

        completed.add({bounds, rasterize(bounds)})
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

private func sampleImageRegion(image: const *Image, bounds: Math.Rectangle, step: s32)->Image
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

private func readImageTile(reader: const *ImageReader, index: u32, bounds: Math.Rectangle, step: s32)->Image
{
    let frame  = &reader.info.frames[index]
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
        Swag.drop(&.drawing, 1)
        Swag.init(&.drawing, 1)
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

        let overview = .uploadedTexture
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
            let drawing = &.drawing
            scale       = zoom * density
            tileDensity = {density, density}
            size        = {source.width * density, source.height * density}
            rasterize   = func|drawing, scale|(bounds: Math.Rectangle)->Image =>
                drawing.rasterizeRegion(bounds.x, bounds.y, cast(s32, bounds.width), cast(s32, bounds.height), scale)
        }
        else
        {
            let image  = &.image
            let width  = frame ? frame.width : image.width
            let height = frame ? frame.height : image.height
            let step   = imageSampleStep(Math.max(source.width / width, source.height / height) * density)
            scale       = 1.0_f32 / step
            size        = {width * scale, height * scale}
            tileDensity = {size.x / source.width, size.y / source.height}
            if frame
            {
                let reader = &.regionReader
                let index  = .regionIndex
                rasterize  = func|reader, index, step|(bounds: Math.Rectangle)->Image => readImageTile(reader, index, bounds, step)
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
                    rasterize)
    }

    private mtd paintTiles(painter: *Painter, source, pixels, viewport: Math.Rectangle, size, density: Math.Point, scale: f32, rasterize: PaintImageRegion)
    {
        let render   = &.tileRender
        let renderer = painter.renderer()
        render.tiles.begin()
        if scale != render.scale
        {
            render.tiles.clear()
            render.scale = scale
        }

        if render.task.isPending() and (render.taskScale != scale or not render.taskViewport.intersects(viewport))
        {
            render.task.cancel()
        }

        if render.task.isDone()
        {
            let completed = catch render.task.take() orelse {}
            if render.taskScale == scale
            {
                for &tile in completed
                {
                    discard render.upload(renderer, tile.bounds, &tile.image)
                }
            }
        }

        let overview   = .uploadedTexture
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
        for row in grid.firstRow until grid.endRow
        {
            for column in grid.firstColumn until grid.endColumn
            {
                let bounds  = grid.bounds(column, row)
                let tile    = render.tiles.find(bounds)
                var texture = tile ? tile.texture : Texture{}
                if idle and (not tile or (texture.width > 0 and not texture.isValid()))
                {
                    if background
                    {
                        render.requested.add(bounds)
                    }
                    else
                    {
                        let image = rasterize(bounds)
                        texture = render.upload(renderer, bounds, &image)
                    }
                }

                let destination = Math.Rectangle{source.x + bounds.x / density.x, source.y + bounds.y / density.y,
                                                 bounds.width / density.x, bounds.height / density.y}
                if texture.isValid()
                {
                    painter.drawTexture(destination, texture, tint)
                }
                else if overview.isValid()
                {
                    painter.fillRect(Math.Rectangle.intersect(destination, source), fallback)
                }
            }
        }

        // A dirty rectangle can be smaller than the viewport and should not shrink the cache.
        render.tiles.trim(2 * ViewportTileGrid.capacity({viewport.width, viewport.height}))
        if canSubmit and render.requested.count
        {
            render.taskScale    = scale
            render.taskViewport = pixels
            render.rasterize    = rasterize
            render.task.submit(func|render|()->Array!{ImageViewTilePixels} =>
                               rasterizeTiles(render.rasterize, render.requested.toSlice()),
                               .taskNotifier(&render.task))
        }
    }
}
