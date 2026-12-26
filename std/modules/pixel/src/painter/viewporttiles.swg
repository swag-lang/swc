#global #[Swag.StrictSafety]
#global public

using Core

// Describes the tiles of a pixel surface that intersect a viewport.
//
// The grid starts at the surface origin. Tile coordinates are column and row indices.
struct ViewportTileGrid
{
    public readonly
    {
        firstColumn, firstRow: s64     // Indices of the first column and row reached.
        endColumn, endRow:     s64     // Exclusive ends of the reached columns and rows.
    }

    size: Math.Point
    side: s32
}

impl ViewportTileGrid
{
    // Intersects a pixel rectangle with the surface and finds the tiles it reaches.
    //
    // The surface size is rounded up to whole pixels. Returns an empty grid when the
    // intersection is empty or nonfinite. `side` must be positive.
    func create(size: Math.Point, visible: Math.Rectangle, side = 512_s32)->ViewportTileGrid
    {
        Swag.assert(side > 0)
        let extent = Math.Point{Math.ceil(size.x), Math.ceil(size.y)}
        let area   = Math.Rectangle.intersect({0, 0, extent.x, extent.y}, visible)
        var result: #returntype
        if area.isEmpty() or
           not Math.isFinite(area.right()) or
           not Math.isFinite(area.bottom()) or
           area.right() >= cast(f32, Swag.S64.Max) or
           area.bottom() >= cast(f32, Swag.S64.Max)
        {
            return result
        }

        result.size        = extent
        result.side        = side
        result.firstColumn = cast(s64, Math.floor(area.x / side))
        result.firstRow    = cast(s64, Math.floor(area.y / side))
        result.endColumn   = cast(s64, Math.ceil(area.right() / side))
        result.endRow      = cast(s64, Math.ceil(area.bottom() / side))
        return result
    }

    // Returns the bounds of a tile in surface pixels, cropped at the surface edges.
    //
    // The indices must be in the ranges reported by this grid.
    mtd const bounds(column, row: s64)->Math.Rectangle
    {
        let x = cast(f32, column) * .side
        let y = cast(f32, row) * .side
        return {x, y, Math.min(.side, .size.x - x), Math.min(.side, .size.y - y)}
    }

    // Returns an upper bound on the tiles intersecting a viewport of `size` pixels.
    //
    // The bound includes partially visible edge tiles. Returns zero for an empty viewport
    // and saturates at the largest `u64` for unrepresentable counts.
    func capacity(size: Math.Point, side = 512_s32)->u64
    {
        Swag.assert(side > 0)
        if size.x <= 0 or size.y <= 0
        {
            return 0
        }

        let columns = Math.ceil(cast(f64, size.x) / side) + 1
        let rows    = Math.ceil(cast(f64, size.y) / side) + 1
        let limit   = cast(f64, Swag.U64.Max)
        if not Math.isFinite(columns) or not Math.isFinite(rows) or columns * rows >= limit
        {
            return Swag.U64.Max
        }

        return cast(u64, columns) * cast(u64, rows)
    }
}

private struct ViewportTileEntry!{T}
{
    bounds: Math.Rectangle
    value:  T
    used:   u64
}

// Retains values keyed by tile bounds on one pixel grid.
//
// A caller clears the cache when its content or sampling grid changes. Values belong
// to the cache and are dropped when evicted. Access the cache on one thread.
#[Swag.NoCopy]
struct ViewportTileCache!{T}
{
    entries: Array!{ViewportTileEntry!{T}}
    frame:   u64
}

impl ViewportTileCache
{
    // Returns the number of retained tiles.
    mtd const count()->u64 => .entries.count

    // Marks the start of a paint pass. Tiles touched in the same pass share their recency.
    mtd begin()
    {
        .frame += 1
    }

    // Borrows the value at `bounds` and marks it as used, or returns null on a miss.
    //
    // A structural change to the cache invalidates the borrowed pointer.
    mtd find(bounds: Math.Rectangle)->maybe *T
    {
        for ref entry in .entries where entry.bounds == bounds
        {
            entry.used = .frame
            return ref entry.value
        }

        return null
    }

    // Takes ownership of a value for new tile bounds and borrows the stored value.
    //
    // The bounds must be absent. A structural change to the cache invalidates the pointer.
    mtd add(bounds: Math.Rectangle, value: #move T)->*T
        where ends .entries
    {
        .entries.add({bounds: bounds, value: #move value, used: .frame})
        return ref .entries[.entries.count - 1].value
    }

    // Drops the least recently used tiles until at most `limit` remain.
    mtd trim(limit: u64)
        where ends .entries
    {
        while .entries.count > limit
        {
            var oldest = 0_u64
            for entry, index in .entries where entry.used < .entries[oldest].used
            {
                oldest = index
            }

            .entries.removeAt(oldest)
        }
    }

    // Drops all retained tiles.
    mtd clear()
        where ends .entries
    {
        .entries.clear()
    }
}
