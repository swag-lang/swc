#global internal

using Core, Pixel

// PDF pages can contain many small marks. A larger tile amortizes replay of their paint order.
const PdfTileSide = 1024

#[Swag.NoCopy]
struct PdfPageTile
{
    renderer: maybe IRenderer
    target:   maybe *RenderTarget
    texture:  Texture
}

impl PdfPageTile
{
    mtd opDrop()
    {
        if .renderer and .texture.isValid()
        {
            if .target
            {
                .renderer.releaseRenderTarget(.target)
            }
            else
            {
                .renderer.removeTexture(.texture)
            }
        }
    }
}

// A fitted page can keep the pixels produced by its ordinary vector pass.
#[Swag.NoCopy]
struct PdfFittedPage
{
    image:      PdfPageTile
    pixels:     Math.Rectangle
    transform:  Math.Transform2
    density:    f32
    flatten:    f32
    targetSize: Math.Point
    params:     PaintParams
    quality:    PaintQuality
    border:     u32
    background: u32
}

#[Swag.NoCopy]
struct PdfTileLayer
{
    using cache: ViewportTileCache!{PdfPageTile}
    size:        Math.Point
    scale:       f32
    density:     f32
    flatten:     f32
    params:      PaintParams
    quality:     PaintQuality
}

impl PdfTileLayer
{
    mtd const matches(scale, density, flatten: f32, params: PaintParams, quality: PaintQuality)->bool =>
        .scale == scale and
        .density == density and
        .flatten == flatten and
        .params == params and
        .quality == quality
}

impl PdfResidentPage
{
    // Repositions the last raster while zoom steps are arriving. The fitted snapshot covers
    // newly exposed paper when zooming out, and any visible tiles supply their finer detail.
    mtd paintZoomPreview(painter: *Painter, surface: maybe *Surface, box: Math.Rectangle, scale: f32, border, background: Color, previousOnly = false)->bool
    {
        let renderer = painter.renderer()
        let base     = painter.transform()
        if not base.isTranslationOnly() or (surface and not surface.renderFailure.isEmpty())
        {
            return false
        }

        painter.pushState()
        defer painter.popState()
        painter.setBlendingMode(.Copy)
        painter.setInterpolationMode(.Linear)
        painter.setColorMaskColor()
        painter.setAntialiased(false)

        var drawn = false
        if surface and
           painter == ref surface.painter and
           .fitted.image.renderer == renderer and
           .fitted.image.texture.isValid() and
           .fitted.border == border.argb and
           .fitted.background == background.argb
        {
            let pixels    = .fitted.pixels
            let placement = .fitted.transform
            let ratio     = scale / (placement.m11 * .fitted.density)
            let rect      = Math.Rectangle{box.x + (pixels.x - placement.tx * .fitted.density) * ratio,
                                           box.y + (pixels.y - placement.ty * .fitted.density) * ratio,
                                           pixels.width * ratio, pixels.height * ratio}
            painter.drawTexture(rect, {0, 0, pixels.width, pixels.height}, .fitted.image.texture)
            drawn = true
        }

        let layer = not previousOnly and .tiles.count() ? ref .tiles : ref .previousTiles
        if layer.count() == 0
        {
            return drawn
        }

        let visible = Math.Rectangle.intersect(box, base.inverse().transformBounds(painter.clippingRect()))
        let ratio   = layer.scale * layer.density / scale
        let pixels  = Math.Rectangle{(visible.x - box.x) * ratio, (visible.y - box.y) * ratio,
                                     visible.width * ratio, visible.height * ratio}
        let grid = ViewportTileGrid.create(layer.size, pixels, PdfTileSide)
        for row in grid.firstRow until grid.endRow
        {
            for column in grid.firstColumn until grid.endColumn
            {
                let bounds = grid.bounds(column, row)
                let tile   = layer.find(bounds)
                if tile and tile.renderer == renderer and tile.texture.isValid()
                {
                    let rect = viewportTileDestination(painter,
                                                       {bounds.x, bounds.y, PdfTileSide, PdfTileSide},
                                                       {box.x, box.y},
                                                       {ratio, ratio})
                    painter.drawTexture(rect, tile.texture)
                    drawn = true
                }
            }
        }

        return drawn
    }

    // Uses the exact surface pixels from the last complete pass at this placement. Selection
    // and other overlays are painted by the caller after the snapshot.
    mtd paintFitted(painter: *Painter, surface: maybe *Surface, box: Math.Rectangle, placement: Math.Transform2, devicePerPoint, flatten: f32, border, background: Color, textures: Pdf.PageTextureSource, missing: maybe *PdfRasterRequest = null) fail
    {
        if .tiles.count()
        {
            .previousTiles = #move .tiles
        }

        let density = painter.contentScale()
        let base    = painter.transform()
        var paper   = box
        paper.offset(base.tx, base.ty)
        paper.round()
        let left       = Math.round(paper.x * density)
        let top        = Math.round(paper.y * density)
        let right      = Math.round(paper.right() * density)
        let bottom     = Math.round(paper.bottom() * density)
        let pixels     = Math.Rectangle{left, top, right - left, bottom - top}
        let targetSize = surface ? Math.Point{surface.rt.colorBuffer.width, surface.rt.colorBuffer.height} : Math.Point{}
        let params     = painter.params()
        let quality    = painter.quality()
        let canCache   = surface and
                         painter == ref surface.painter and
                         painter.renderer().needsNativeWindow() and
                         base.isTranslationOnly() and
                         pixels.width >= 1 and
                         pixels.height >= 1
        if canCache and
           .fitted.image.texture.isValid() and
           surface!.renderFailure.isEmpty() and
           .fitted.pixels == pixels and
           .fitted.transform == placement and
           .fitted.density == density and
           .fitted.flatten == flatten and
           .fitted.targetSize == targetSize and
           .fitted.params == params and
           .fitted.quality == quality and
           .fitted.border == border.argb and
           .fitted.background == background.argb
        {
            let rect = Math.Rectangle{pixels.x / density, pixels.y / density, pixels.width / density, pixels.height / density}
            painter.pushState()
            defer painter.popState()
            painter.resetTransform()
            painter.setAntialiased(false)
            painter.setBlendingMode(.Copy)
            painter.setColorMaskColor()
            painter.setInterpolationMode(.Pixel)
            painter.drawTexture(rect, {0, 0, pixels.width, pixels.height}, .fitted.image.texture)
            if missing
            {
                missing.width = -1
            }

            return
        }

        if missing
        {
            if canCache and
               painter.clippingRect().contains(paper) and
               left >= 0 and
               top >= 0 and
               right <= targetSize.x and
               bottom <= targetSize.y
            {
                missing.width      = cast(s32, targetSize.x)
                missing.height     = cast(s32, targetSize.y)
                missing.pixels     = pixels
                missing.placement  = placement
                missing.base       = base
                missing.paper      = box
                missing.border     = border
                missing.background = background
            }

            return
        }

        .fitted = {}
        try Pdf.drawPageItems(painter, ref .page, placement, devicePerPoint, flatten, ref .fonts, "", textures, textBoundsMode: .Record, resampleImages: true)

        // A partial repaint has only reconstructed its clipped pixels. Wait until the whole
        // page is painted before publishing a snapshot.
        if not canCache or not painter.clippingRect().contains(paper)
        {
            return
        }

        let renderer = painter.renderer()
        let target   = renderer.acquireRenderTarget(cast(s32, pixels.width), cast(s32, pixels.height))
        if not painter.tryCopyTargetRegion(target, pixels)
        {
            renderer.releaseRenderTarget(target)
            return
        }

        .fitted = {image: {renderer, target, target.colorBuffer}, pixels: pixels, transform: placement,
                   density: density, flatten: flatten, targetSize: targetSize,
                   params: params, quality: quality, border: border.argb, background: background.argb}
    }

    // Renders the visible paper and its marks into tiles anchored to the page's device grid.
    mtd paintTiles(painter: *Painter, box, viewport: Math.Rectangle, scale, flatten: f32, textures: Pdf.PageTextureSource, missing: maybe *Array!{PdfRasterTile} = null, cachedOnly = false) fail
    {
        let density   = painter.contentScale()
        let pageScale = scale * density
        let params    = painter.params()
        let quality   = painter.quality()
        if not .tiles.matches(scale, density, flatten, params, quality)
        {
            if .previousTiles.matches(scale, density, flatten, params, quality)
            {
                swap(ref .tiles, ref .previousTiles)
            }
            else
            {
                if .tiles.count() and (.tiles.scale != scale or .tiles.density != density)
                {
                    .previousTiles = #move .tiles
                }

                .tiles = {scale: scale, density: density, flatten: flatten, params: params, quality: quality}
            }
        }

        let base    = painter.transform()
        let visible = Math.Rectangle.intersect(box, base.inverse().transformBounds(painter.clippingRect()))
        if visible.isEmpty()
        {
            return
        }

        let size = Math.Point{box.width * density, box.height * density}
        .tiles.size = size
        let pixels = Math.Rectangle{(visible.x - box.x) * density, (visible.y - box.y) * density,
                                    visible.width * density, visible.height * density}
        let grid     = ViewportTileGrid.create(size, pixels, PdfTileSide)
        let renderer = painter.renderer()
        .tiles.begin()
        painter.pushState()
        defer painter.popState()
        painter.setBlendingMode(.Copy)
        painter.setInterpolationMode(.Pixel)
        painter.setColorMaskColor()

        for row in grid.firstRow until grid.endRow
        {
            for column in grid.firstColumn until grid.endColumn
            {
                let bounds  = grid.bounds(column, row)
                let tile    = .tiles.find(bounds)
                var texture = tile ? tile.texture : Texture{}
                let x       = bounds.x / density
                let y       = bounds.y / density
                if not texture.isValid()
                {
                    if missing
                    {
                        missing.add({bounds, column, row})
                        continue
                    }

                    if cachedOnly
                    {
                        continue
                    }

                    let target = renderer.acquireRenderTarget(PdfTileSide, PdfTileSide)
                    if not target.colorBuffer.isValid()
                    {
                        renderer.releaseRenderTarget(target)

                        // Keep the vector path available if the backend cannot reserve a tile.
                        painter.pushState()
                        defer painter.popState()
                        painter.setBlendingMode(.Alpha)
                        painter.pushClippingRect({box.x + x, box.y + y, bounds.width / density, bounds.height / density})
                        defer painter.popClippingRect()
                        let placement = Math.Transform2{scale, 0, 0, scale, base.tx + box.x, base.ty + box.y}
                        try Pdf.drawPageItems(painter, ref .page, placement, pageScale, flatten, ref .fonts, "", textures, textBoundsMode: .Measure, resampleImages: true)
                        continue
                    }

                    var adopted = false
                    defer if not adopted
                    {
                        painter.releaseRenderTarget(target)
                    }

                    try recordPdfTile(painter, target, ref .page, ref .fonts, ref .paintIndex, bounds, column, row, scale, flatten, textures)
                    if not .paintIndex.matches(scale, density)
                    {
                        .paintIndex.build(ref .page, ref .fonts, size, scale, density, PdfTileSide)
                    }

                    texture = target.colorBuffer
                    var stored = PdfPageTile{renderer, target, texture}
                    if tile
                    {
                        deref tile = #move stored
                    }
                    else
                    {
                        discard .tiles.add(bounds, #move stored)
                    }

                    adopted = true
                }

                let destination = viewportTileDestination(painter,
                                                          {bounds.x, bounds.y, PdfTileSide, PdfTileSide},
                                                          {box.x, box.y},
                                                          {density, density})
                painter.drawTexture(destination, texture)
            }
        }

        let extent = Math.Point{Math.min(size.x, viewport.width * density), Math.min(size.y, viewport.height * density)}

        // Share the existing cache budget between the new and previous zoom.
        let capacity = ViewportTileGrid.capacity(extent, PdfTileSide)
        .previousTiles.trim(capacity)
        .tiles.trim(2 * capacity - .previousTiles.count())
    }
}

func recordPdfTile(painter: *Painter, target: *RenderTarget, page: *Pdf.Page, fonts: *Pdf.RenderFontCache, paintIndex: *Pdf.TilePaintIndex, bounds: Math.Rectangle, column, row: s64, scale, flatten: f32, textures: Pdf.PageTextureSource, cancellable = false) fail
{
    let density = painter.contentScale()
    painter.bindRenderTarget(target)
    defer painter.unbindRenderTarget()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setColorMaskColor()
    painter.pushClippingSurfaceRect({0, 0, PdfTileSide / density, PdfTileSide / density})
    defer painter.popClippingRect()
    let placement = Math.Transform2{scale, 0, 0, scale, -(bounds.x / density), -(bounds.y / density)}
    var selection: Pdf.TilePaintSelection
    var selected:  maybe *const Pdf.TilePaintSelection
    if paintIndex.matches(scale, density) and paintIndex.isAvailable()
    {
        selection = paintIndex.selection(column, row)
        selected  = ref selection
    }

    // This first tile also measures the text geometry used by later queries.
    try Pdf.drawPageItems(painter, page, placement, scale * density, flatten, fonts, "", textures, textBoundsMode: .Measure, selection: selected, cancellable: cancellable, resampleImages: true)
}
