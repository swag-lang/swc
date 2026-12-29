#global #[Swag.StrictSafety]
#global internal

using Core, Pixel

// Evaluate every edge from the same origin. A tile's right edge and its neighbour's
// left edge must snap to the same device pixel even when the viewport is scrolled.
func viewportTileDestination(painter: *const Painter, bounds: Math.Rectangle, origin, density: Math.Point)->Math.Rectangle
{
    let left   = painter.snapToDeviceX(origin.x + bounds.x / density.x)
    let top    = painter.snapToDeviceY(origin.y + bounds.y / density.y)
    let right  = painter.snapToDeviceX(origin.x + bounds.right() / density.x)
    let bottom = painter.snapToDeviceY(origin.y + bounds.bottom() / density.y)
    return {left, top, right - left, bottom - top}
}

func viewportTilePriority(bounds: Math.Rectangle, focus: Math.Point)->f32
{
    let dx = focus.x - Math.clamp(focus.x, bounds.x, bounds.right())
    let dy = focus.y - Math.clamp(focus.y, bounds.y, bounds.bottom())
    return bounds.contains(focus) ? -1 : dx * dx + dy * dy
}

// Selects the row of requested tiles nearest the focus. Rendering it first leaves
// the rows above and below available for contiguous batches.
func viewportPriorityRow(tiles: [..] const Math.Rectangle, focus: Math.Point)->struct {first, end: u64}
{
    if not tiles.count
    {
        return {0, 0}
    }

    var closest = 0_u64
    var best    = viewportTilePriority(tiles[0], focus)
    for i in 1 until tiles.count
    {
        let priority = viewportTilePriority(tiles[i], focus)
        if priority < best
        {
            closest = i
            best    = priority
        }
    }

    let y     = tiles[closest].y
    var first = closest
    var end   = closest + 1
    while first > 0 and tiles[first - 1].y == y
    {
        first -= 1
    }

    while end < tiles.count and tiles[end].y == y
    {
        end += 1
    }

    return {first, end}
}

struct ViewportTileBlock
{
    first, end: u64
    bounds:     Math.Rectangle
}

// Partitions row-major requests into filled rectangles without rasterizing holes.
func viewportTileBlocks(tiles: [..] const Math.Rectangle)->Array!{ViewportTileBlock}
{
    var result: #returntype
    var first = 0_u64
    while first < tiles.count
    {
        var bounds = tiles[first]
        var end    = first + 1
        while end < tiles.count
        {
            let tile = tiles[end]
            if tile.y != bounds.y or tile.height != bounds.height or tile.x != bounds.right()
            {
                break
            }

            bounds.width += tile.width
            end += 1
        }

        if not result.isEmpty()
        {
            let previous = result.backPtr()
            if previous.bounds.x == bounds.x and
               previous.bounds.width == bounds.width and
               previous.bounds.bottom() == bounds.y
            {
                previous.bounds.height += bounds.height
                previous.end = end
                first        = end
                continue
            }
        }

        result.add({first, end, bounds})
        first = end
    }

    return result
}
