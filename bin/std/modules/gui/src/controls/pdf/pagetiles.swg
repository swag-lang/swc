#global internal

using Core, Pixel

// PDF pages can contain many small marks. A larger tile amortizes replay of their paint order.
private const PdfTileSide = 1024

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
            .renderer.releaseRenderTarget(.target)
        }
    }
}

impl PdfResidentPage
{
    // Renders the visible paper and its marks into tiles anchored to the page's device grid.
    mtd paintTiles(painter: *Painter, box, viewport: Math.Rectangle, scale, flatten: f32, textures: Pdf.PageTextureSource) fail
    {
        let density   = painter.contentScale()
        let pageScale = scale * density
        if pageScale != .tileDensity or flatten != .tileFlatten
        {
            .tiles.clear()
            .tileDensity = pageScale
            .tileFlatten = flatten
        }

        let base    = painter.transform()
        let visible = Math.Rectangle.intersect(box, base.inverse().transformBounds(painter.clippingRect()))
        if visible.isEmpty()
        {
            return
        }

        let size   = Math.Point{box.width * density, box.height * density}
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
                        try Pdf.drawPageItems(painter, ref .page, placement, pageScale, flatten, ref .fonts, "", textures, textBoundsMode: .Measure)
                        continue
                    }

                    var adopted = false
                    defer if not adopted
                    {
                        painter.releaseRenderTarget(target)
                    }

                    painter.bindRenderTarget(target)
                    defer painter.unbindRenderTarget()
                    painter.setColorMaskFull()
                    painter.clear(Color.fromArgb(Argb.White))
                    painter.setColorMaskColor()
                    painter.pushClippingSurfaceRect({0, 0, PdfTileSide / density, PdfTileSide / density})
                    defer painter.popClippingRect()
                    let placement = Math.Transform2{scale, 0, 0, scale, -x, -y}
                    let indexed   = .paintIndex.matches(scale, density)
                    var selection: Pdf.TilePaintSelection
                    var selected:  maybe *const Pdf.TilePaintSelection
                    if indexed and .paintIndex.isAvailable()
                    {
                        selection = .paintIndex.selection(column, row)
                        selected  = ref selection
                    }

                    // This first tile also measures the text geometry used by later queries.
                    try Pdf.drawPageItems(painter, ref .page, placement, pageScale, flatten, ref .fonts, "", textures, textBoundsMode: .Measure, selection: selected)
                    if not indexed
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

                painter.drawTexture({box.x + x, box.y + y, PdfTileSide / density, PdfTileSide / density}, texture)
            }
        }

        let extent = Math.Point{Math.min(size.x, viewport.width * density), Math.min(size.y, viewport.height * density)}
        .tiles.trim(2 * ViewportTileGrid.capacity(extent, PdfTileSide))
    }
}
