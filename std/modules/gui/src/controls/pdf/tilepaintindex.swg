#global internal
#global namespace Pdf

using Core, Core.Math

struct TilePaintItem
{
    index:       u32
    textureSlot: u32
}

// Both lists keep the page's paint order. A mark belongs to either a bucket or the shared list.
struct TilePaintSelection
{
    local:  [..] const TilePaintItem = []
    shared: [..] const TilePaintItem = []
}

impl TilePaintSelection
{
    mtd const count()->u64 => .local.count + .shared.count

    mtd take()->TilePaintItem
    {
        if .local.count and (not .shared.count or .local[0].index < .shared[0].index)
        {
            let item = .local[0]
            .local = .local[1 until .local.count]
            return item
        }

        let item = .shared[0]
        .shared = .shared[1 until .shared.count]
        return item
    }
}

private struct TilePaintBucket
{
    items: Array!{TilePaintItem}
}

// A bounded grid in page device pixels, independent of which tiles are resident.
struct TilePaintIndex
{
    buckets:       Array!{TilePaintBucket}
    shared:        Array!{TilePaintItem}
    scale:         f32
    density:       f32
    columns, rows: s32
    tilesPerBin:   s32
    binSide:       f32
    bytes:         u64
}

impl TilePaintIndex
{
    mtd const matches(scale, density: f32)->bool => .scale == scale and .density == density
    mtd const isAvailable()->bool => not .buckets.isEmpty()

    mtd const selection(column, row: s64)->TilePaintSelection
    {
        let bin = (row / .tilesPerBin) * .columns + column / .tilesPerBin
        return {.buckets[bin].items.toSlice(), .shared.toSlice()}
    }

    mtd const memoryUsage()->u64 => .bytes

    // The first missing tile has already measured its reusable text bounds. Clips can bound
    // the other runs, including those whose glyphs snap differently at another tile origin.
    mtd build(page: *const Page, fonts: *const RenderFontCache, pixelSize: Point, scale, density: f32, tileSide: s32)
    {
        .buckets.clear()
        .shared.clear()
        .scale   = scale
        .density = density
        defer
        {
            .bytes = .buckets.capacity * #sizeof(TilePaintBucket) + .shared.capacity * #sizeof(TilePaintItem)
            for ref bucket in .buckets
            {
                .bytes += bucket.items.capacity * #sizeof(TilePaintItem)
            }
        }

        // Keep device coordinates small enough for a conservative floating-point margin.
        // Larger pages still use the renderer's ordinary walk.
        if not (pixelSize.x > 0 and
                pixelSize.x <= MaxIndexedCoordinate and
                pixelSize.y > 0 and
                pixelSize.y <= MaxIndexedCoordinate) or
           page.items.count > Swag.U32.Max
        {
            return
        }

        const MaxBinsPerAxis = 32
        let tileColumns = cast(s32, Math.ceil(pixelSize.x / tileSide))
        let tileRows    = cast(s32, Math.ceil(pixelSize.y / tileSide))
        .tilesPerBin = (Math.max(tileColumns, tileRows) + MaxBinsPerAxis - 1) / MaxBinsPerAxis
        .columns     = (tileColumns + .tilesPerBin - 1) / .tilesPerBin
        .rows        = (tileRows + .tilesPerBin - 1) / .tilesPerBin
        .binSide     = cast(f32, tileSide * .tilesPerBin)
        if .columns * .rows <= 1
        {
            return
        }

        .buckets.resize(.columns * .rows)
        let pageScale      = scale * density
        let pageToSurface  = Transform2{scale, 0, 0, scale, 0, 0}
        let haveTextBounds = fonts.textBoundsScale == scale and
                             fonts.textBoundsDensity == density and
                             fonts.textBounds.count == page.items.count
        var textureSlot = 0_u32
        for ref item, index in page.items
        {
            let mark = TilePaintItem{cast(u32, index), textureSlot}
            textureSlot += cast(u32, item.kind == .Image or item.hasMask)
            if item.kind == .Text and (item.invisibleText or (item.text.isEmpty() and item.textCodes.isEmpty()))
            {
                continue
            }

            var bounds: IndexedBounds
            if item.kind != .Text and item.paintBoxKnown
            {
                bounds = indexedDeviceBounds(item.paintBounds(), pageScale, density)
            }
            else if item.kind == .Text and haveTextBounds
            {
                let text = ref fonts.textBounds[index]
                if text.known
                {
                    var base = item.transform
                    base.multiply(pageToSurface)
                    let placement = text.placement(base)
                    if not placement.isTranslationOnly()
                    {
                        if text.rect.isEmpty()
                        {
                            continue
                        }

                        bounds = indexedDeviceBounds(placement.transformBounds(text.rect), density, density)
                    }
                }
            }

            if item.hasClip
            {
                let clip = indexedDeviceBounds(item.clip, pageScale, density)
                if clip.known
                {
                    bounds = bounds.known ? {Rectangle.intersect(bounds.rect, clip.rect), true} : clip
                }
            }

            if bounds.known
            {
                .add(mark, bounds.rect)
            }
            else
            {
                .shared.add(mark)
            }
        }
    }

    private mtd add(mark: TilePaintItem, bounds: Rectangle)
    {
        if bounds.isEmpty()
        {
            return
        }

        let firstColumn = cast(s32, Math.clamp(Math.floor(bounds.x / .binSide), 0, .columns))
        let firstRow    = cast(s32, Math.clamp(Math.floor(bounds.y / .binSide), 0, .rows))
        let endColumn   = cast(s32, Math.clamp(Math.ceil(bounds.right() / .binSide), 0, .columns))
        let endRow      = cast(s32, Math.clamp(Math.ceil(bounds.bottom() / .binSide), 0, .rows))
        if firstColumn >= endColumn or firstRow >= endRow
        {
            return
        }

        // Store a page-wide mark once instead of multiplying its storage by the grid area.
        if (endColumn - firstColumn) * (endRow - firstRow) > 16
        {
            .shared.add(mark)
            return
        }

        for row in firstRow until endRow
        {
            for column in firstColumn until endColumn
            {
                .buckets[row * .columns + column].items.add(mark)
            }
        }
    }
}

private const MaxIndexedCoordinate = 1_048_576_f32

private struct IndexedBounds
{
    rect:  Rectangle
    known: bool
}

private func indexedDeviceBounds(rect: Rectangle, pixelsPerUnit, density: f32)->IndexedBounds
{
    var pixels = Rectangle{rect.x * pixelsPerUnit, rect.y * pixelsPerUnit, rect.width * pixelsPerUnit, rect.height * pixelsPerUnit}
    if not (pixels.x >= -MaxIndexedCoordinate and
            pixels.right() <= MaxIndexedCoordinate and
            pixels.y >= -MaxIndexedCoordinate and
            pixels.bottom() <= MaxIndexedCoordinate and
            pixels.width >= 0 and
            pixels.height >= 0)
    {
        return {}
    }

    // Allow the painter's antialiasing margin, logical scissor rounding and the rounding
    // difference between page-relative geometry and placement at a tile's translated origin.
    pixels.inflate(4 + density)
    return {pixels, true}
}
