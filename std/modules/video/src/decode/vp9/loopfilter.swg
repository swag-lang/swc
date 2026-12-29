//! Format: VP9 loop filter.
//! Role: Smooths the block and transform edges of a reconstructed frame.
//
#global namespace Vp9
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Math

struct LoopThresholds
{
    inside: s32
    edge:   s32
    high:   s32
    unit:   s32     // One step of an 8-bit sample at the depth of the picture.
}

func loopThresholds(level, sharpness: s32, bitDepth = 8_u32)->LoopThresholds
{
    let reduced = level >> (cast(s32, sharpness > 0) + cast(s32, sharpness > 4))
    let inside  = max(1, sharpness ? min(reduced, 9 - sharpness) : reduced)
    let unit    = 1_s32 << (bitDepth - 8)
    return {inside: inside * unit, edge: (2 * (level + 2) + inside) * unit, high: (level >> 4) * unit, unit: unit}
}

// The filter level of a block by its segment, first reference and whether it codes a nonzero motion.
func blockFilterLevels(filter: *const LoopFilter, segmentation: *const Segmentation)->[8, 4, 2] u8
{
    var result: [8, 4, 2] u8
    let base = cast(s32, filter.level)
    if not base
    {
        return result
    }

    // The level of the frame scales the deltas, even in a segment with a level of its own.
    let scale = 1_s32 << (base >> 5)
    for segment in 8_u32
    {
        let feature = segmentation.features[segment, 1]
        var level   = base
        if segmentation.enabled and feature.enabled
        {
            level = clamp((segmentation.absolute ? 0_s32 : base) + feature.value, 0, 63)
        }

        for reference in 4_u32
        {
            for moving in 2_u32
            {
                var adjusted = level
                if filter.deltaEnabled
                {
                    adjusted += filter.refDeltas[reference] * scale
                    adjusted += reference ? filter.modeDeltas[moving] * scale : 0_s32
                    adjusted = clamp(adjusted, 0, 63)
                }

                result[segment, reference, moving] = cast(u8, adjusted)
            }
        }
    }

    return result
}

// Eight lanes of the sixteen samples across an edge. The edge lies between the entries 7 and 8.
private alias LoopLines = [16] Simd.S16x8

// Filters eight lanes of an edge as wide as the filters it may use. Only `Width` 16 reads more than four
// samples on each side.
//
// Returns how many samples may have changed on each side.
#[Swag.Inline]
private func filterLines!{T, Width: u32}(lines: *LoopLines, limits: *const LoopThresholds)->u32
{
    let p3        = (deref lines)[4]
    let p2        = (deref lines)[5]
    let p1        = (deref lines)[6]
    let p0        = (deref lines)[7]
    let q0        = (deref lines)[8]
    let q1        = (deref lines)[9]
    let q2        = (deref lines)[10]
    let q3        = (deref lines)[11]
    let variation = max(abs(p1 - p0), abs(q1 - q0))
    let steps     = max(max(abs(p3 - p2), abs(p2 - p1)), max(abs(q3 - q2), abs(q2 - q1)))
    let delta     = q0 - p0
    let outer     = p1 - q1
    let active    = (max(variation, steps) <= Simd.splat(cast(s16, limits.inside))) &
                    ((2 * abs(delta) + (abs(outer) >> 1)) <= Simd.splat(cast(s16, limits.edge)))
    if not Simd.anyTrue(active)
    {
        return 0
    }

    let unit = T == u8 ? 1_s32 : limits.unit
    let one  = Simd.splat(cast(s16, unit))
    var flat = Simd.splat(0_u16)
    #static if Width != 4
    {
        flat = active & (max(variation, max(max(abs(p3 - p0), abs(p2 - p0)), max(abs(q3 - q0), abs(q2 - q0)))) <= one)
    }

    var reach = 2_u32
    if Width == 4 or Simd.anyTrue(active & ~flat)
    {
        let high       = variation > Simd.splat(cast(s16, limits.high))
        let signedMin  = Simd.splat(cast(s16, -128 * unit))
        let signedMax  = Simd.splat(cast(s16, 128 * unit - 1))
        let zero       = Simd.splat(0_s16)
        let kept       = Simd.select(high, max(min(outer, signedMax), signedMin), zero)
        let adjustment = max(min(kept + 3 * delta, signedMax), signedMin)
        let right      = min(adjustment + 4, signedMax) >> 3
        let left       = min(adjustment + 3, signedMax) >> 3
        let side       = Simd.select(active & ~high, (right + 1) >> 1, zero)
        (deref lines)[6] = p1 + side
        (deref lines)[7] = p0 + Simd.select(active, left, zero)
        (deref lines)[8] = q0 - Simd.select(active, right, zero)
        (deref lines)[9] = q1 - side
        #static if T == u16
        {
            // Storing bytes saturates them, but words need their own limits.
            let highest = Simd.splat(cast(s16, 256 * unit - 1))
            for index in 6_u32 until 10
            {
                (deref lines)[index] = max(min((deref lines)[index], highest), zero)
            }
        }
    }

    #static if Width != 4
    {
        if not Simd.anyTrue(flat)
        {
            return reach
        }

        var smooth = Simd.splat(0_u16)
        #static if Width == 16
        {
            let outerP = max(max(abs((deref lines)[0] - p0), abs((deref lines)[1] - p0)), max(abs((deref lines)[2] - p0), abs((deref lines)[3] - p0)))
            let outerQ = max(max(abs((deref lines)[12] - q0), abs((deref lines)[13] - q0)), max(abs((deref lines)[14] - q0), abs((deref lines)[15] - q0)))
            smooth = flat & (max(outerP, outerQ) <= one)
        }

        if Width == 8 or Simd.anyTrue(flat & ~smooth)
        {
            let sumP = p3 + p2 + p1 + p0 + 4
            let sumQ = q3 + q2 + q1 + q0 + 4
            (deref lines)[5]  = Simd.select(flat, (sumP + 2 * p3 + p2 + q0) >> 3, p2)
            (deref lines)[6]  = Simd.select(flat, (sumP + p3 + p1 + q0 + q1) >> 3, (deref lines)[6])
            (deref lines)[7]  = Simd.select(flat, (sumP + p0 + q0 + q1 + q2) >> 3, (deref lines)[7])
            (deref lines)[8]  = Simd.select(flat, (sumQ + q0 + p2 + p1 + p0) >> 3, (deref lines)[8])
            (deref lines)[9]  = Simd.select(flat, (sumQ + q3 + q1 + p1 + p0) >> 3, (deref lines)[9])
            (deref lines)[10] = Simd.select(flat, (sumQ + 2 * q3 + q2 + p0) >> 3, q2)
            reach = 3
        }

        #static if Width == 16
        {
            if Simd.anyTrue(smooth)
            {
                // Slide a window of fifteen samples, whose center counts twice, over the original ones.
                let source = [(deref lines)[0], (deref lines)[1], (deref lines)[2], (deref lines)[3], p3, p2, p1, p0,
                              q0, q1, q2, q3, (deref lines)[12], (deref lines)[13], (deref lines)[14], (deref lines)[15]]

                // The sum of sixteen 12-bit samples needs every bit of an unsigned lane.
                var sum = cast #bit(Simd.U16x8, 7 * source[0] + 8)
                for index in 1_u32 until 9
                {
                    sum += cast #bit(Simd.U16x8, source[index])
                }

                for index in 1_u32 until 15
                {
                    (deref lines)[index] = Simd.select(smooth, cast #bit(Simd.S16x8, (sum + cast #bit(Simd.U16x8, source[index])) >> 4), (deref lines)[index])
                    sum += cast #bit(Simd.U16x8, source[min(index + 8, 15_u32)] - source[index > 7 ? index - 7 : 0_u32])
                }

                reach = 7
            }
        }
    }

    return reach
}

// Turns eight rows of eight bytes into their columns, two in each result.
#[Swag.Inline]
private func transposeBytes(rows: *const ([8] Simd.U8x16))->[4] Simd.U8x16
{
    let first    = Simd.interleaveLow((deref rows)[0], (deref rows)[4])
    let second   = Simd.interleaveLow((deref rows)[1], (deref rows)[5])
    let third    = Simd.interleaveLow((deref rows)[2], (deref rows)[6])
    let fourth   = Simd.interleaveLow((deref rows)[3], (deref rows)[7])
    let evenLow  = Simd.interleaveLow(first, third)
    let evenHigh = Simd.interleaveHigh(first, third)
    let oddLow   = Simd.interleaveLow(second, fourth)
    let oddHigh  = Simd.interleaveHigh(second, fourth)
    return [Simd.interleaveLow(evenLow, oddLow), Simd.interleaveHigh(evenLow, oddLow),
            Simd.interleaveLow(evenHigh, oddHigh), Simd.interleaveHigh(evenHigh, oddHigh)]
}

// The rows of a whole plane, which [[filterVertical]] and [[filterHorizontal]] read as they do the area of
// one superblock.
struct PlaneRows!{T}
{
    #[Swag.View]
    values: [..] T
    stride: u64     // In samples.
}

impl PlaneRows
{
    #[Swag.Inline]
    mtd const count()->u64 => .values.count / .stride

    #[Swag.Inline]
    mtd const opIndex(row: u64)->[..] T
        where result from .values
    {
        return .values[row * .stride to]
    }
}

#[Swag.Inline]
private func loadColumns!{T, R}(plane: R, x, y: u64, lines: *LoopLines, first: u32)
{
    // A plane with fewer than eight rows left repeats its last one. Each lane filters its own row.
    let last = plane.count() - 1
    #static if T == u16
    {
        var words: [8] Simd.U16x8
        for index in 8_u32
        {
            words[index] = Slice.loadAt!{Simd.U16x8}(plane[min(y + index, last)], x)
        }

        Simd.transpose8x8(ref words)
        for index in 8_u32
        {
            (deref lines)[first + index] = cast #bit(Simd.S16x8, words[index])
        }

        return
    }

    var rows: [8] Simd.U8x16
    for index in 8_u32
    {
        rows[index] = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(plane[min(y + index, last)], x)))
    }

    let columns = transposeBytes(ref rows)
    for index in 4_u32
    {
        (deref lines)[first + 2 * index]     = cast #bit(Simd.S16x8, Simd.widenLow(columns[index]))
        (deref lines)[first + 2 * index + 1] = cast #bit(Simd.S16x8, Simd.widenHigh(columns[index]))
    }
}

#[Swag.Inline]
private func storeColumns!{T, R}(plane: R, x, y: u64, lines: *const LoopLines, first: u32)
{
    let count = plane.count()
    #static if T == u16
    {
        var words: [8] Simd.U16x8
        for index in 8_u32
        {
            words[index] = cast #bit(Simd.U16x8, (deref lines)[first + index])
        }

        Simd.transpose8x8(ref words)
        for index in 8_u32 where y + index < count
        {
            Slice.storeAt(plane[y + index], x, words[index])
        }

        return
    }

    var columns: [8] Simd.U8x16
    for index in 8_u32
    {
        columns[index] = Simd.packUnsigned((deref lines)[first + index], (deref lines)[first + index])
    }

    let rows = transposeBytes(ref columns)
    for index in 4_u32
    {
        let pair = cast #bit(Simd.U64x2, rows[index])
        for line in 2_u64 where y + 2 * index + line < count
        {
            Slice.storeAt(plane[y + 2 * index + line], x, pair[line])
        }
    }
}

// Filters the eight samples along the vertical edge on the left of the sample `x`, `y` of `plane`, which
// gives the samples of a row by index: a [[PlaneRows]] or the area of a superblock.
func filterVertical!{T, Width: u32, R}(plane: R, x, y: u64, limits: *const LoopThresholds)
{
    var lines: LoopLines
    #static if Width == 16
    {
        loadColumns!{T}(plane, x - 8, y, ref lines, 0)
        loadColumns!{T}(plane, x, y, ref lines, 8)
    }
    else
    {
        loadColumns!{T}(plane, x - 4, y, ref lines, 4)
    }

    let reach = filterLines!{T, Width}(ref lines, limits)
    if Width == 16 and reach == 7
    {
        storeColumns!{T}(plane, x - 8, y, ref lines, 0)
        storeColumns!{T}(plane, x, y, ref lines, 8)
    }
    else if reach
    {
        storeColumns!{T}(plane, x - 4, y, ref lines, 4)
    }
}

// Filters the eight samples along the horizontal edge above the sample `x`, `y` of `plane`.
func filterHorizontal!{T, Width: u32, R}(plane: R, x, y: u64, limits: *const LoopThresholds)
{
    const First = Width == 16 ? 0_u32 : 4_u32
    var lines: LoopLines
    for index in First until 16 - First
    {
        lines[index] = loadEight!{T}(plane[y + index - 8][x until x + 8])
    }

    let reach = filterLines!{T, Width}(ref lines, limits)
    for index in 8 - reach until 8 + reach
    {
        let output = plane[y + index - 8]
        #static if T == u8
        {
            Slice.storeAt(output, x, cast #bit(Simd.U64x2, Simd.packUnsigned(lines[index], lines[index]))[0])
        }
        else
        {
            Slice.storeAt(output, x, cast #bit(Simd.U16x8, lines[index]))
        }
    }
}

// The edges of one row of 8x8 sample blocks inside a superblock, one bit for each block.
struct LoopEdges
{
    sixteen: u8
    eight:   u8
    four:    u8
}

struct LoopRow
{
    vertical:   LoopEdges
    horizontal: LoopEdges
    inner:      u8     // Blocks with an edge through their middle.
    levels:     [8] u8
}

// Collects the edges of luma, or of chroma with the given shifts, in the superblock at a cell.
func collectLoopRows(grid: *const BlockGrid, column, row: u32, chroma: bool, shiftX = 0_u32, shiftY = 0_u32)->[8] LoopRow
{
    let rows    = min(8_u32, grid.rows - row)
    let columns = min(8_u32, grid.columns - column)
    var result: [8] LoopRow
    for unitY in (rows + shiftY) >> shiftY
    {
        let y       = unitY << shiftY
        let line    = ref result[unitY]
        let lastRow = shiftY != 0 and row + y == grid.rows - 1
        for unit in (columns + shiftX) >> shiftX
        {
            let x     = unit << shiftX
            let block = grid.cellAt(column + x, row + y)
            let level = block.filterLevel
            if not level
            {
                continue
            }

            let bit = 1_u8 << unit
            line.levels[unit] = level

            // Skipped inter blocks only have edges around them.
            let whole      = block.skip and block.isInter()
            let left       = not whole or not (x & (BlockColumns[block.size] - 1))
            let top        = not whole or not (y & (BlockRows[block.size] - 1))
            let lastColumn = shiftX != 0 and column + x == grid.columns - 1
            let transform  = chroma ? block.chromaTransform : block.transform
            if transform >= 2
            {
                // An edge at the very end of an odd frame has too few samples for the widest filter.
                let mask = transform == 3 ? 3_u32 : 1_u32
                if left and not (unit & mask)
                {
                    let edges = lastColumn ? ref line.vertical.eight : ref line.vertical.sixteen
                    deref edges |= bit
                }

                if top and not (unitY & mask)
                {
                    let edges = lastRow ? ref line.horizontal.eight : ref line.horizontal.sixteen
                    deref edges |= bit
                }

                continue
            }

            // Edges every 32 samples use the wider filter whatever the transform.
            if left
            {
                let edges = transform or not (unit & 3) ? ref line.vertical.eight : ref line.vertical.four
                deref edges |= bit
            }

            if top
            {
                let edges = transform or not (unitY & 3) ? ref line.horizontal.eight : ref line.horizontal.four
                deref edges |= bit
            }

            if not whole and not transform and not lastColumn
            {
                line.inner |= bit
            }
        }
    }

    return result
}

private func filterLoopRows!{T}(area: Threading.WaveArea!{T}, rows: *const ([8] LoopRow), count: u32, firstColumn, firstRow, lastInner: bool, limits: *const ([64] LoopThresholds))
{
    for index in count
    {
        let row       = ref (deref rows)[index]
        let y         = cast(u64, area.rowsAbove() + index * 8)
        let border    = firstColumn ? 0xFE_u8 : 0xFF_u8
        let edges     = LoopEdges{row.vertical.sixteen & border, row.vertical.eight & border, row.vertical.four & border}
        var remaining = cast(u32, edges.sixteen | edges.eight | edges.four | row.inner)
        while remaining
        {
            let unit      = Swag.trailingZeros(remaining)
            let bit       = 1_u8 << unit
            let x         = cast(u64, area.columnsBefore() + unit * 8)
            let threshold = ref (deref limits)[row.levels[unit]]
            remaining &= remaining - 1
            if edges.sixteen & bit
            {
                filterVertical!{T, 16}(area, x, y, threshold)
            }
            else if edges.eight & bit
            {
                filterVertical!{T, 8}(area, x, y, threshold)
            }
            else if edges.four & bit
            {
                filterVertical!{T, 4}(area, x, y, threshold)
            }

            if row.inner & bit
            {
                filterVertical!{T, 4}(area, x + 4, y, threshold)
            }
        }
    }

    for index in count
    {
        let row       = ref (deref rows)[index]
        let y         = cast(u64, area.rowsAbove() + index * 8)
        let edges     = firstRow and not index ? LoopEdges{} : row.horizontal
        let inner     = index + 1 < count or lastInner ? row.inner : 0_u8
        var remaining = cast(u32, edges.sixteen | edges.eight | edges.four | inner)
        while remaining
        {
            let unit      = Swag.trailingZeros(remaining)
            let bit       = 1_u8 << unit
            let x         = cast(u64, area.columnsBefore() + unit * 8)
            let threshold = ref (deref limits)[row.levels[unit]]
            remaining &= remaining - 1
            if edges.sixteen & bit
            {
                filterHorizontal!{T, 16}(area, x, y, threshold)
            }
            else if edges.eight & bit
            {
                filterHorizontal!{T, 8}(area, x, y, threshold)
            }
            else if edges.four & bit
            {
                filterHorizontal!{T, 4}(area, x, y, threshold)
            }

            if inner & bit
            {
                filterHorizontal!{T, 4}(area, x, y + 4, threshold)
            }
        }
    }
}

// Samples that the filter of an edge changes before it.
private const EdgeReach = 8_u32

private struct LoopFilterWork
{
    #[Swag.View]
    frame:  *const Surface
    #[Swag.View]
    grid:   *const BlockGrid
    limits: [64] LoopThresholds
}

impl LoopFilterWork
{
    // Filters a superblock, which changes samples of the row above, and of the one on its left.
    private mtd const filterSuperblock!{T}(lumaArea, blueArea, redArea: Threading.WaveArea!{T}, cell: *const Threading.WaveCell)
    {
        let frame  = .frame
        let grid   = .grid
        let column = cell.column() * 8
        let row    = cell.row() * 8
        let rows   = min(8_u32, grid.rows - row)
        let luma   = collectLoopRows(grid, column, row, false)
        filterLoopRows!{T}(lumaArea, ref luma, rows, column == 0, row == 0, true, ref .limits)

        // The last row of halved chroma in an odd frame holds four samples, which leaves it no middle edge.
        let shiftX     = frame.format.shiftX
        let shiftY     = frame.format.shiftY
        let chroma     = collectLoopRows(grid, column, row, true, shiftX, shiftY)
        let chromaRows = (rows + shiftY) >> shiftY
        let lastInner  = row + rows < grid.rows or not shiftY or not (rows & 1)
        for area in [blueArea, redArea]
        {
            filterLoopRows!{T}(area, ref chroma, chromaRows, column == 0, row == 0, lastInner, ref .limits)
        }
    }
}

// Filters a complete frame on up to `workers` threads.
func filterFrame(frame: *Surface, grid: *BlockGrid, sharpness: u8, workers: u32)
{
    if frame.format.bitDepth == 8
    {
        filterSamples!{u8}(frame, grid, sharpness, workers)
    }
    else
    {
        filterSamples!{u16}(frame, grid, sharpness, workers)
    }
}

private func filterSamples!{T}(frame: *Surface, grid: *BlockGrid, sharpness: u8, workers: u32)
{
    var work = LoopFilterWork{frame: frame, grid: grid}
    for ref limit, level in work.limits
    {
        deref limit = loopThresholds(cast(s32, level), sharpness, frame.format.bitDepth)
    }

    let shiftX = frame.format.shiftX
    let shiftY = frame.format.shiftY
    var front: Threading.Wavefront
    front.init((grid.columns + 7) / 8, (grid.rows + 7) / 8)
    let luma = front.areasOf(mutableSamplesOf!{T}(frame.luma.toSlice()), frame.strideLuma, 64, 64, EdgeReach, EdgeReach)
    let blue = front.areasOf(mutableSamplesOf!{T}(frame.chromaB.toSlice()), frame.strideChroma, 64 >> shiftX, 64 >> shiftY, EdgeReach, EdgeReach)
    let red  = front.areasOf(mutableSamplesOf!{T}(frame.chromaR.toSlice()), frame.strideChroma, 64 >> shiftX, 64 >> shiftY, EdgeReach, EdgeReach)
    let shared: *const LoopFilterWork = ref work
    front.run(workers, func|shared, const luma, const blue, const red|(cell)
    {
        var lumaArea, blueArea, redArea: Threading.WaveArea!{T}
        #[Swag.Trusted("The lanes run the cells that touch one after the other, so no other cell has these areas meanwhile")]
        {
            lumaArea = luma[cell]
            blueArea = blue[cell]
            redArea  = red[cell]
        }

        shared.filterSuperblock!{T}(lumaArea, blueArea, redArea, cell)
    })
}
