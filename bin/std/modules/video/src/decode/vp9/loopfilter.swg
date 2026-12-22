//! Format: 8-bit VP9 loop filter.
//! Role: Smooths the block and transform edges of a reconstructed frame.
//
#global namespace Vp9
#global internal

using Core, Core.Math

struct LoopThresholds
{
    inside: s32
    edge:   s32
    high:   s32
}

func loopThresholds(level, sharpness: s32)->LoopThresholds
{
    let reduced = level >> (cast(s32, sharpness > 0) + cast(s32, sharpness > 4))
    let inside  = max(1, sharpness ? min(reduced, 9 - sharpness) : reduced)
    return {inside: inside, edge: 2 * (level + 2) + inside, high: level >> 4}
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
private func filterLines!{Width: u32}(lines: *LoopLines, limits: *const LoopThresholds)->u32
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

    let one  = Simd.splat(1_s16)
    var flat = Simd.splat(0_u16)
    #static if Width != 4
    {
        flat = active & (max(variation, max(max(abs(p3 - p0), abs(p2 - p0)), max(abs(q3 - q0), abs(q2 - q0)))) <= one)
    }

    var reach = 2_u32
    if Width == 4 or Simd.anyTrue(active & ~flat)
    {
        let high       = variation > Simd.splat(cast(s16, limits.high))
        let signedMin  = Simd.splat(-128_s16)
        let signedMax  = Simd.splat(127_s16)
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
                var sum = 7 * source[0] + 8
                for index in 1_u32 until 9
                {
                    sum += source[index]
                }

                for index in 1_u32 until 15
                {
                    (deref lines)[index] = Simd.select(smooth, (sum + source[index]) >> 4, (deref lines)[index])
                    sum += source[min(index + 8, 15_u32)] - source[index > 7 ? index - 7 : 0_u32]
                }

                reach = 7
            }
        }
    }

    return reach
}

#[Swag.Inline]
private func loadLine(source: [*] const u8)->Simd.S16x8
{
    return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, source)[0]))))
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

#[Swag.Inline]
private func loadColumns(pixel: [*] const u8, stride: u32, lines: [*] Simd.S16x8)
{
    var rows: [8] Simd.U8x16
    for index in 8_u32
    {
        rows[index] = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, pixel + cast(u64, index) * stride)[0]))
    }

    let columns = transposeBytes(ref rows)
    for index in 4_u32
    {
        lines[2 * index]     = cast #bit(Simd.S16x8, Simd.widenLow(columns[index]))
        lines[2 * index + 1] = cast #bit(Simd.S16x8, Simd.widenHigh(columns[index]))
    }
}

#[Swag.Inline]
private func storeColumns(pixel: [*] u8, stride: u32, lines: [*] const Simd.S16x8)
{
    var columns: [8] Simd.U8x16
    for index in 8_u32
    {
        columns[index] = Simd.packUnsigned(lines[index], lines[index])
    }

    let rows = transposeBytes(ref columns)
    for index in 4_u32
    {
        let pair = cast #bit(Simd.U64x2, rows[index])
        cast([*] u64, pixel + cast(u64, 2 * index) * stride)[0]     = pair[0]
        cast([*] u64, pixel + cast(u64, 2 * index + 1) * stride)[0] = pair[1]
    }
}

// Filters the eight samples along the vertical edge on the left of `pixel`.
func filterVertical!{Width: u32}(pixel: [*] u8, stride: u32, limits: *const LoopThresholds)
{
    var lines: LoopLines
    #static if Width == 16
    {
        loadColumns(pixel - 8, stride, ref lines[0])
        loadColumns(pixel, stride, ref lines[8])
    }
    else
    {
        loadColumns(pixel - 4, stride, ref lines[4])
    }

    let reach = filterLines!{Width}(ref lines, limits)
    if Width == 16 and reach == 7
    {
        storeColumns(pixel - 8, stride, ref lines[0])
        storeColumns(pixel, stride, ref lines[8])
    }
    else if reach
    {
        storeColumns(pixel - 4, stride, ref lines[4])
    }
}

// Filters the eight samples along the horizontal edge above `pixel`.
func filterHorizontal!{Width: u32}(pixel: [*] u8, stride: u32, limits: *const LoopThresholds)
{
    const First = Width == 16 ? 0_u32 : 4_u32
    var lines: LoopLines
    let top = pixel - 8 * cast(s64, stride)
    for index in First until 16 - First
    {
        lines[index] = loadLine(top + cast(u64, index) * stride)
    }

    let reach = filterLines!{Width}(ref lines, limits)
    for index in 8 - reach until 8 + reach
    {
        Simd.storeLow8(top + cast(u64, index) * stride, Simd.packUnsigned(lines[index], lines[index]))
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

// Collects the edges of one plane in the superblock at the given cell.
func collectLoopRows(grid: *BlockGrid, column, row: u32, chroma: bool)->[8] LoopRow
{
    let shift   = cast(u32, chroma)
    let rows    = min(8_u32, grid.rows - row)
    let columns = min(8_u32, grid.columns - column)
    var result: [8] LoopRow
    for unitY in (rows + shift) >> shift
    {
        let y       = unitY << shift
        let line    = ref result[unitY]
        let lastRow = chroma and row + y == grid.rows - 1
        for unit in (columns + shift) >> shift
        {
            let x     = unit << shift
            let block = grid.at(column + x, row + y)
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
            let lastColumn = chroma and column + x == grid.columns - 1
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

private func filterLoopRows(samples: [*] u8, stride: u32, rows: *const ([8] LoopRow), count: u32, firstColumn, firstRow, lastInner: bool, limits: *const ([64] LoopThresholds))
{
    for index in count
    {
        let row       = ref (deref rows)[index]
        let start     = samples + cast(u64, index * 8) * stride
        let border    = firstColumn ? 0xFE_u8 : 0xFF_u8
        let edges     = LoopEdges{row.vertical.sixteen & border, row.vertical.eight & border, row.vertical.four & border}
        var remaining = cast(u32, edges.sixteen | edges.eight | edges.four | row.inner)
        while remaining
        {
            let unit      = Swag.trailingZeros(remaining)
            let bit       = 1_u8 << unit
            let pixel     = start + unit * 8
            let threshold = ref (deref limits)[row.levels[unit]]
            remaining &= remaining - 1
            if edges.sixteen & bit
            {
                filterVertical!{16}(pixel, stride, threshold)
            }
            else if edges.eight & bit
            {
                filterVertical!{8}(pixel, stride, threshold)
            }
            else if edges.four & bit
            {
                filterVertical!{4}(pixel, stride, threshold)
            }

            if row.inner & bit
            {
                filterVertical!{4}(pixel + 4, stride, threshold)
            }
        }
    }

    for index in count
    {
        let row       = ref (deref rows)[index]
        let start     = samples + cast(u64, index * 8) * stride
        let edges     = firstRow and not index ? LoopEdges{} : row.horizontal
        let inner     = index + 1 < count or lastInner ? row.inner : 0_u8
        var remaining = cast(u32, edges.sixteen | edges.eight | edges.four | inner)
        while remaining
        {
            let unit      = Swag.trailingZeros(remaining)
            let bit       = 1_u8 << unit
            let pixel     = start + unit * 8
            let threshold = ref (deref limits)[row.levels[unit]]
            remaining &= remaining - 1
            if edges.sixteen & bit
            {
                filterHorizontal!{16}(pixel, stride, threshold)
            }
            else if edges.eight & bit
            {
                filterHorizontal!{8}(pixel, stride, threshold)
            }
            else if edges.four & bit
            {
                filterHorizontal!{4}(pixel, stride, threshold)
            }

            if inner & bit
            {
                filterHorizontal!{4}(pixel + 4 * cast(u64, stride), stride, threshold)
            }
        }
    }
}

private struct LoopFilterWork
{
    frame:       *PlanarFrame
    grid:        *BlockGrid
    limits:      [64] LoopThresholds
    rowProgress: [*] u32     // Superblocks completed in each row.
    nextRow:     u32
}

impl LoopFilterWork
{
    private mtd filterSuperblock(column, row: u32)
    {
        let frame = .frame
        let grid  = .grid
        let rows  = min(8_u32, grid.rows - row)
        let luma  = collectLoopRows(grid, column, row, false)
        filterLoopRows(frame.luma.storage() + cast(u64, row * 8) * frame.strideLuma + column * 8,
                       frame.strideLuma,
                       ref luma,
                       rows,
                       column == 0,
                       row == 0,
                       true,
                       ref .limits)

        // The last chroma row of an odd frame holds four samples, which leaves it no middle edge.
        let chroma    = collectLoopRows(grid, column, row, true)
        let offset    = cast(u64, row * 4) * frame.strideChroma + column * 4
        let lastInner = row + rows < grid.rows or not (rows & 1)
        filterLoopRows(frame.chromaB.storage() + offset, frame.strideChroma, ref chroma, (rows + 1) / 2, column == 0, row == 0, lastInner, ref .limits)
        filterLoopRows(frame.chromaR.storage() + offset, frame.strideChroma, ref chroma, (rows + 1) / 2, column == 0, row == 0, lastInner, ref .limits)
    }

    // Filters whole superblock rows until none is left.
    //
    // A superblock changes samples of the row above, so it follows the right neighbor of the one above
    // it. Rows start in order: a lane only ever waits for a row another running lane has claimed.
    mtd run()
    {
        let rows    = (.grid.rows + 7) / 8
        let columns = (.grid.columns + 7) / 8
        while true
        {
            let row = Atomic.add(ref .nextRow, 1)
            if row >= rows
            {
                return
            }

            for column in columns
            {
                var spins = 0_u32
                while row and Atomic.get(.rowProgress + row - 1) < min(column + 2, columns)
                {
                    spins += 1
                    if spins == 4096
                    {
                        Threading.Thread.yield()
                        spins = 0
                    }
                }

                .filterSuperblock(column * 8, row * 8)
                Atomic.exchange(.rowProgress + row, column + 1)
            }
        }
    }
}

// Filters a complete frame on up to `workers` threads.
func filterFrame(frame: *PlanarFrame, grid: *BlockGrid, sharpness: u8, workers: u32)
{
    var progress: Array!{u32}
    progress.resize((grid.rows + 7) / 8)
    var work = LoopFilterWork{frame: frame, grid: grid, rowProgress: progress.storage()}
    for ref limit, level in work.limits
    {
        deref limit = loopThresholds(cast(s32, level), sharpness)
    }

    let shared = ref work
    var jobs: Swag.TaskGroup
    defer jobs.wait()
    for 1_u32 until min(workers, cast(u32, progress.count))
    {
        jobs.spawn(func|shared|()
        {
            shared.run()
        })
    }

    work.run()
}
