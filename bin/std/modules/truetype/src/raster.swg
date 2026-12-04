using Swag, Core

const OVERSAMPLE = 4_u32

struct RasterCell
{
    area:  f64
    cover: f64
}

struct Edge
{
    x0:       f64
    y0:       f64
    x1:       f64
    y1:       f64
    minY:     f64
    maxY:     f64
    firstRow: s32
    lastRow:  s32
    inverseY: f64
}

func quadraticFlatEnough(p0x, p0y, p1x, p1y, p2x, p2y: f64, tolerance: f64)->bool
{
    let dx = p0x - 2.0 * p1x + p2x
    let dy = p0y - 2.0 * p1y + p2y
    return dx * dx + dy * dy <= tolerance * tolerance
}

func addEdge(edges: *Array!{Edge}, x0, y0, x1, y1: f64)
{
    if Math.isEqualEpsilon(x0, x1, 0.000001) and Math.isEqualEpsilon(y0, y1, 0.000001)
    {
        return
    }

    var edge: Edge
    edge.x0       = x0
    edge.y0       = y0
    edge.x1       = x1
    edge.y1       = y1
    edge.minY     = Math.min(y0, y1)
    edge.maxY     = Math.max(y0, y1)
    edge.firstRow = 0
    edge.lastRow  = 0
    edge.inverseY = y1 != y0 ? 1.0 / (y1 - y0) : 0.0
    edges.add(edge)
}

func flattenQuadratic(edges: *Array!{Edge}, x0, y0, x1, y1, x2, y2, tolerance: f64, depth: u32 = 0)
{
    if depth >= 12 or quadraticFlatEnough(x0, y0, x1, y1, x2, y2, tolerance)
    {
        addEdge(edges, x0, y0, x2, y2)
        return
    }

    let x01  = (x0 + x1) * 0.5
    let y01  = (y0 + y1) * 0.5
    let x12  = (x1 + x2) * 0.5
    let y12  = (y1 + y2) * 0.5
    let x012 = (x01 + x12) * 0.5
    let y012 = (y01 + y12) * 0.5

    flattenQuadratic(edges, x0, y0, x01, y01, x012, y012, tolerance, depth + 1)
    flattenQuadratic(edges, x012, y012, x12, y12, x2, y2, tolerance, depth + 1)
}

// Flatness of a cubic measured as the larger of the two control-point deviations from
// the chord, which is the bound de Casteljau subdivision halves at every step.
func cubicFlatEnough(p0x, p0y, p1x, p1y, p2x, p2y, p3x, p3y: f64, tolerance: f64)->bool
{
    let ax = 3.0 * p1x - 2.0 * p0x - p3x
    let ay = 3.0 * p1y - 2.0 * p0y - p3y
    let bx = 3.0 * p2x - p0x - 2.0 * p3x
    let by = 3.0 * p2y - p0y - 2.0 * p3y
    let dx = Math.max(ax * ax, bx * bx)
    let dy = Math.max(ay * ay, by * by)
    return dx + dy <= 16.0 * tolerance * tolerance
}

func flattenCubic(edges: *Array!{Edge}, x0, y0, x1, y1, x2, y2, x3, y3, tolerance: f64, depth: u32 = 0)
{
    if depth >= 16 or cubicFlatEnough(x0, y0, x1, y1, x2, y2, x3, y3, tolerance)
    {
        addEdge(edges, x0, y0, x3, y3)
        return
    }

    let x01   = (x0 + x1) * 0.5
    let y01   = (y0 + y1) * 0.5
    let x12   = (x1 + x2) * 0.5
    let y12   = (y1 + y2) * 0.5
    let x23   = (x2 + x3) * 0.5
    let y23   = (y2 + y3) * 0.5
    let x012  = (x01 + x12) * 0.5
    let y012  = (y01 + y12) * 0.5
    let x123  = (x12 + x23) * 0.5
    let y123  = (y12 + y23) * 0.5
    let x0123 = (x012 + x123) * 0.5
    let y0123 = (y012 + y123) * 0.5

    flattenCubic(edges, x0, y0, x01, y01, x012, y012, x0123, y0123, tolerance, depth + 1)
    flattenCubic(edges, x0123, y0123, x123, y123, x23, y23, x3, y3, tolerance, depth + 1)
}

func buildEdgesInto(outline: const *Outline, commands: *Array!{OutlineCommand}, edges: *Array!{Edge})
{
    edges.clear()
    buildOutlineCommandsInto(outline, commands)

    var currentX  = 0.0
    var currentY  = 0.0
    var havePos   = false
    let tolerance = 0.20 / OVERSAMPLE

    for cmd in commands.toSlice()
    {
        switch cmd.op
        {
        case .MoveTo:
            currentX = cmd.point.x / 64.0
            currentY = cmd.point.y / 64.0
            havePos  = true

        case .LineTo:
            if havePos
            {
                let x = cmd.point.x / 64.0
                let y = cmd.point.y / 64.0
                addEdge(edges, currentX, currentY, x, y)
                currentX = x
                currentY = y
            }

        case .ConicTo:
            if havePos
            {
                let cx = cmd.conic.control.x / 64.0
                let cy = cmd.conic.control.y / 64.0
                let x  = cmd.conic.endPoint.x / 64.0
                let y  = cmd.conic.endPoint.y / 64.0
                flattenQuadratic(edges, currentX, currentY, cx, cy, x, y, tolerance)
                currentX = x
                currentY = y
            }

        case .CubicTo:
            if havePos
            {
                let c0x = cmd.cubic.control0.x / 64.0
                let c0y = cmd.cubic.control0.y / 64.0
                let c1x = cmd.cubic.control1.x / 64.0
                let c1y = cmd.cubic.control1.y / 64.0
                let x   = cmd.cubic.endPoint.x / 64.0
                let y   = cmd.cubic.endPoint.y / 64.0
                flattenCubic(edges, currentX, currentY, c0x, c0y, c1x, c1y, x, y, tolerance)
                currentX = x
                currentY = y
            }
        }
    }
}

func buildEdges(outline: const *Outline)->Array!{Edge}
{
    var commands: Array!{OutlineCommand}
    var edges:    Array!{Edge}
    buildEdgesInto(outline, &commands, &edges)
    return edges
}

// Accumulate the exact coverage contribution of one edge piece, already clipped to
// a single scanline band, into the per-column 'area' and 'cover' buffers.
//   - cover[x] : signed vertical extent of the edge inside column x (0..1 of the band)
//   - area[x]  : that extent weighted by the edge's average x position inside the cell
// The piece runs from (xa, ya) to (xb, yb) in pixel space with ya < yb; 's' is the
// winding sign (+1 for an upward edge, -1 for a downward one). Final per-pixel
// coverage is reconstructed as: running_cover + cover[x] - area[x].
func accumulateSpan(cells: [*] RasterCell, width: s32, xa, ya, xb, yb, s: f64)
{
    let dyTotal = yb - ya

    // Vertical sub-segment: a single column.
    if Math.abs(xb - xa) < 1e-9
    {
        var cx = Math.floorS32(xa)
        if cx < 0
        {
            cx = 0
        }

        if cx > width - 1
        {
            cx = width - 1
        }

        var xf = xa - cast(f64, cx)
        if xf < 0.0
        {
            xf = 0.0
        }
        else if xf > 1.0
        {
            xf = 1.0
        }

        cells[cx].cover += s * dyTotal
        cells[cx].area  += s * dyTotal * xf
        return
    }

    let xL      = Math.min(xa, xb)
    let xR      = Math.max(xa, xb)
    var cxStart = Math.floorS32(xL)
    var cxEnd   = Math.floorS32(xR)
    if cxEnd < 0 or cxStart > width - 1
    {
        return
    }

    if cxStart < 0
    {
        cxStart = 0
    }

    if cxEnd > width - 1
    {
        cxEnd = width - 1

        // x varies linearly with y along the segment, so y at a given x is exact.
    }

    let invDx = 1.0 / (xb - xa)

    for cx in cxStart until cxEnd + 1
    {
        let cxf = cast(f64, cx)
        let sx0 = Math.max(xL, cxf)
        let sx1 = Math.min(xR, cxf + 1.0)
        if sx1 <= sx0
        {
            continue
        }

        let ys0 = ya + (yb - ya) * (sx0 - xa) * invDx
        let ys1 = ya + (yb - ya) * (sx1 - xa) * invDx
        let dh  = Math.abs(ys1 - ys0)
        if dh <= 0.0
        {
            continue
        }

        var xf = (sx0 + sx1) * 0.5 - cxf
        if xf < 0.0
        {
            xf = 0.0
        }
        else if xf > 1.0
        {
            xf = 1.0
        }

        cells[cx].cover += s * dh
        cells[cx].area  += s * dh * xf
    }
}

func renderCurrentOutline(slot: *GlyphSlot, allowEmbeddedBitmap = false) fail
{
    let faceData = try getSlotImpl(slot)
    let safeSlot = slot
    clearBitmap(safeSlot)

    if safeSlot.format != .Outline
    {
        try fault(0x13)
    }

    if safeSlot.outline.pointCount <= 0
    {
        if allowEmbeddedBitmap and
           not faceData.embeddedBitmapTables.disabled and
           faceData.outlineSource == .Glyf
        {
            renderEmbeddedBitmap(faceData, safeSlot)
        }

        return
    }

    let bounds = computeOutlineBounds(&safeSlot.outline)
    let left   = Math.floorS32(bounds.minX / 64.0)
    let right  = Math.ceilS32(bounds.maxX / 64.0)
    let bottom = Math.floorS32(bounds.minY / 64.0)
    let top    = Math.ceilS32(bounds.maxY / 64.0)
    let width  = Math.max(0, right - left)
    let rows   = Math.max(0, top - bottom)
    if not width or not rows
    {
        return
    }

    buildEdgesInto(&safeSlot.outline, &faceData.rasterCommands, &faceData.rasterEdges)
    let edges = faceData.rasterEdges.toSlice()
    if not edges.count
    {
        return
    }

    faceData.bitmapPixels.resize(cast(u64, width) * cast(u64, rows))
    let bitmapBuffer = faceData.bitmapPixels.storage()
    var dst = bitmapBuffer

    // Per-row signed-area accumulation buffers (analytic anti-aliasing).
    faceData.rasterCells.resize(cast(u64, width))
    let cellBuffer = faceData.rasterCells.storage()

    let leftF = cast(f64, left)
    let topF  = cast(f64, top)

    // Bucket edge indices by scanline in contour order. This avoids rescanning
    // every edge for every row while retaining the original accumulation order.
    faceData.rasterRowOffsets.resize(cast(u64, rows) + 1)
    faceData.rasterRowCursors.resize(cast(u64, rows))
    let rowOffsets = faceData.rasterRowOffsets.storage()
    let rowCursors = faceData.rasterRowCursors.storage()
    Memory.clear(rowOffsets, faceData.rasterRowOffsets.count * #sizeof(u64))

    for edgeIndex in edges.count
    {
        let edge = edges[edgeIndex]
        if edge.y0 == edge.y1
        {
            continue
        }

        let firstRow = Math.max(0, Math.floorS32(topF - edge.maxY))
        let lastRow  = Math.min(rows, Math.ceilS32(topF - edge.minY))
        faceData.rasterEdges[edgeIndex].firstRow = firstRow
        faceData.rasterEdges[edgeIndex].lastRow  = lastRow
        for py in firstRow until lastRow
        {
            rowOffsets[py + 1] += 1
        }
    }

    for py in rows
    {
        rowOffsets[py + 1] += rowOffsets[py]
        rowCursors[py]     = rowOffsets[py]
    }

    faceData.rasterRowEdgeIndices.resize(rowOffsets[rows])
    let rowEdgeIndices = faceData.rasterRowEdgeIndices.storage()
    for edgeIndex in edges.count
    {
        let edge = edges[edgeIndex]
        if edge.y0 == edge.y1
        {
            continue
        }

        for py in edge.firstRow until edge.lastRow
        {
            rowEdgeIndices[rowCursors[py]] = edgeIndex
            rowCursors[py] += 1
        }
    }

    for py in rows
    {
        Memory.clear(cellBuffer, faceData.rasterCells.count * #sizeof(RasterCell))

        for spanIndex in rowOffsets[py] until rowOffsets[py + 1]
        {
            let edge   = edges[rowEdgeIndices[spanIndex]]
            let bandHi = topF - cast(f64, py)
            let bandLo = bandHi - 1.0
            let elo    = Math.max(edge.minY, bandLo)
            let ehi    = Math.min(edge.maxY, bandHi)
            let inv    = edge.inverseY
            let xAtLo  = edge.x0 + (edge.x1 - edge.x0) * (elo - edge.y0) * inv
            let xAtHi  = edge.x0 + (edge.x1 - edge.x0) * (ehi - edge.y0) * inv
            let s      = edge.inverseY > 0.0 ? 1.0 : -1.0
            // The cached row interval guarantees ehi > elo.
            accumulateSpan(cellBuffer, width, xAtLo - leftF, elo, xAtHi - leftF, ehi, s)
        }

        var running: f64 = 0.0
        for px in width
        {
            let val = running + cellBuffer[px].cover - cellBuffer[px].area
            running += cellBuffer[px].cover

            var c = Math.abs(val)
            if c > 1.0
            {
                c = 1.0
            }

            dst[] = cast(u8, (c * 255.0 + 0.5))
            dst   += 1
        }
    }

    safeSlot.setBitmap(rows, width, cast(s32, width), bitmapBuffer, .Gray, left, top)
}
