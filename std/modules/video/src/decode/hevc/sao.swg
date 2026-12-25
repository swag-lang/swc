//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns sample adaptive offset parameters and their application.
//
#global namespace Hevc
#global internal

using Core, Core.Math

// Offsets are looked up in a byte table with this bias, which makes every entry positive: the
// largest magnitude the syntax can state is 31 shifted by two at twelve bits. Deeper samples take
// their offsets from the parameters of the block.
private const SaoOffsetBias = 128_u16

// A byte shuffle answers zero for an index whose top bit is set. Setting it in the high byte of
// each lane widens the table entry the low byte selects.
private const SaoIndexBase = 0x8000_u16
private const SaoFlatEdge  = 0x8002_u16

// The deblocked lines kept for each component: two pairs, one for each half of a picture filtered
// in parallel, then the first line of the second half. A pair holds the current line and the one
// above it, each in the slot its parity selects.
private const SaoSavedLines = 5_u64
private const SaoSplitLine  = 4_u64

// Table 8-13: the two neighbours each edge offset class compares a sample against.
const SaoEdgeHPos: [4, 2] s8 = [[-1, 1], [0, 0], [-1, 1], [1, -1]]
const SaoEdgeVPos: [4, 2] s8 = [[0, 0], [-1, 1], [-1, 1], [-1, 1]]

// The sample adaptive offset parameters of one coding tree block, clause 7.3.8.3.
//
// Type zero leaves the block alone, one shifts a band of the sample range, and two shifts samples
// by how they compare with two neighbours along one direction.
struct SaoParameters
{
    typeIdx:      [3] u8
    offsets:      [3, 5] s16     // Index zero is always zero, so an edge class indexes it directly.
    bandPosition: [3] u8
    eoClass:      [3] u8
}

// The values of SaoParameters.typeIdx that carry offsets.
private const SaoBand = 1_u8
private const SaoEdge = 2_u8

// Which samples of a block may not be compared with its neighbours on one side.
struct SaoGuard
{
    column: bool     // The outer column, without the corner.
    row:    bool     // The outer row, without the corner.
    corner: bool
}

// A span of adjacent blocks of one row that share the same offsets.
struct SaoRun
{
    offsets: [32] u8     // Biased offset of each entry, repeated for both halves of a wide shuffle.
    start:   u64         // First sample of the span on each line, and the one after its last.
    end:     u64
    begin:   u64     // Same limits without the samples whose neighbours leave the picture.
    limit:   u64
    h0, h1:  s32     // Horizontal distances of the two neighbours of an edge class.
    kind:    u8      // SaoParameters.typeIdx, never zero.
    band:    u8      // First of the four bands that carry an offset.
    eoClass: u8
    guarded: bool     // `guards` names samples to leave alone; the span is then one block.
    guards:  [2] SaoGuard
}

private impl SaoRun
{
    // Lays the four signed offsets out as the entries of the run's kind. An edge class leaves
    // entry two flat.
    mtd setOffsets(values: [*] const s16)
    {
        Memory.set(ref .offsets, cast(u8, SaoOffsetBias), #sizeof(.offsets))
        for index in 4_u32
        {
            let entry  = .kind == SaoEdge and index > 1 ? index + 1 : index
            let biased = cast(u8, values[index] + cast(s16, SaoOffsetBias))
            .offsets[entry]      = biased
            .offsets[entry + 16] = biased
        }
    }

    // Puts back the samples of one line that `guards` protects.
    mtd const restoreLine(destination: [*] u16, source: [*] const u16, isTop, isBottom: bool)
    {
        for side in 2
        {
            let guard  = ref .guards[side]
            let dx     = SaoEdgeHPos[.eoClass, side]
            let dy     = SaoEdgeVPos[.eoClass, side]
            let corner = dx > 0 ? .end - 1 : .start
            let isRow  = dy < 0 ? isTop : dy > 0 and isBottom
            if isRow and guard.row
            {
                let first = dx < 0 ? .start + 1 : .start
                let end   = dx > 0 ? .end - 1 : .end
                Memory.copy(destination + first, source + first, (end - first) * #sizeof(u16))
            }

            if isRow ? guard.corner : guard.column
            {
                destination[corner] = source[corner]
            }
        }
    }
}

// Reports whether two blocks shift the samples of one component the same way.
private func hasSameOffsets(x, y: *const SaoParameters, component: u32)->bool
{
    if x.typeIdx[component] != y.typeIdx[component] or
       x.bandPosition[component] != y.bandPosition[component] or
       x.eoClass[component] != y.eoClass[component]
    {
        return false
    }

    for entry in 1_u32 until 5
    {
        if x.offsets[component, entry] != y.offsets[component, entry]
        {
            return false
        }
    }

    return true
}

// The geometry and the saved lines of one component.
private struct SaoPlane
{
    samples:   [*] u16     // First sample of the picture, past the padding.
    saved:     [*] u16     // SaoSavedLines deblocked lines, `stride` samples apart.
    stride:    u64
    width:     u32
    height:    u32
    ctbWidth:  u32
    ctbHeight: u32
    bitDepth:  u32
    component: u32
}

private impl SaoPlane
{
    #[Swag.Inline]
    mtd const line(y: u32)->[*] u16 => .samples + cast(u64, y) * .stride

    // Returns the slot that keeps line `y` for one half of the picture.
    #[Swag.Inline]
    mtd const savedLine(half, y: u32)->[*] u16 => .saved + cast(u64, half * 2 + (y & 1)) * .stride

    #[Swag.Inline]
    mtd const splitLine()->[*] u16 => .saved + SaoSplitLine * .stride

    mtd const saveLine(destination: [*] u16, y: u32)
    {
        Memory.copy(destination, .line(y), cast(u64, .width) * #sizeof(u16))
    }
}

// Shifts samples by the table entries their lanes select, clause 8.7.3.2.
#[Swag.Inline]
private func addSaoOffsets(samples, entries: Simd.U16x16, offsets: Simd.U8x32, maxima: Simd.U16x16)->Simd.U16x16
{
    let biased = samples + cast #bit(Simd.U16x16, Simd.shuffle(offsets, cast #bit(Simd.U8x32, entries)))
    return Math.min(Simd.subSaturating(biased, Simd.splatWide(SaoOffsetBias)), maxima)
}

#[Swag.Inline]
private func addSaoOffsets(samples, entries: Simd.U16x8, offsets: Simd.U8x16, maxima: Simd.U16x8)->Simd.U16x8
{
    let biased = samples + cast #bit(Simd.U16x8, Simd.shuffle(offsets, cast #bit(Simd.U8x16, entries)))
    return Math.min(Simd.subSaturating(biased, Simd.splat(SaoOffsetBias)), maxima)
}

#[Swag.Inline]
private func addSaoOffset(sample: u16, entry: u32, offsets: [*] const u8, maximum: u16)->u16
{
    let value = cast(s32, sample) + cast(s32, offsets[entry]) - cast(s32, SaoOffsetBias)
    return cast(u16, Math.clamp(value, 0, cast(s32, maximum)))
}

// Shifts samples by how they compare with two neighbours.
//
// A true comparison is a lane of ones, which is minus one read as a number, so the four
// comparisons add up to entries zero through four. Entry two is flat.
#[Swag.Inline]
private func offsetSaoEdges(destination: [*] u16, centre, first, second: [*] const u16, offsets: Simd.U8x32, maxima: Simd.U16x16)
{
    let samples = cast #bit(Simd.S16x16, Simd.loadWide(centre))
    let one     = cast #bit(Simd.S16x16, Simd.loadWide(first))
    let two     = cast #bit(Simd.S16x16, Simd.loadWide(second))
    let entries = Simd.splatWide(SaoFlatEdge) +
                  cast #bit(Simd.U16x16, (one > samples)) -
                  cast #bit(Simd.U16x16, (samples > one)) +
                  cast #bit(Simd.U16x16, (two > samples)) -
                  cast #bit(Simd.U16x16, (samples > two))
    Simd.store(destination, addSaoOffsets(cast #bit(Simd.U16x16, samples), entries, offsets, maxima))
}

#[Swag.Inline]
private func offsetSaoEdges(destination: [*] u16, centre, first, second: [*] const u16, offsets: Simd.U8x16, maxima: Simd.U16x8)
{
    let samples = cast #bit(Simd.S16x8, Simd.load(centre))
    let one     = cast #bit(Simd.S16x8, Simd.load(first))
    let two     = cast #bit(Simd.S16x8, Simd.load(second))
    let entries = Simd.splat(SaoFlatEdge) +
                  cast #bit(Simd.U16x8, (one > samples)) -
                  cast #bit(Simd.U16x8, (samples > one)) +
                  cast #bit(Simd.U16x8, (two > samples)) -
                  cast #bit(Simd.U16x8, (samples > two))
    Simd.store(destination, addSaoOffsets(cast #bit(Simd.U16x8, samples), entries, offsets, maxima))
}

// Applies an edge offset to the samples of one line whose two neighbours exist.
//
// The sources are saved lines or the line below, never the line written, so the last vector can
// overlap the one before it.
private func filterSaoEdgeLine(destination: [*] u16,
                               centre,
                               first,
                               second: [*] const u16,
                               count: u64,
                               offsets: [*] const u8,
                               maximum: u16)
{
    if count >= 16
    {
        let table  = Simd.loadWide(offsets)
        let maxima = Simd.splatWide(maximum)
        let last   = count - 16
        var column = 0_u64
        while column < last
        {
            offsetSaoEdges(destination + column, centre + column, first + column, second + column, table, maxima)
            column += 16
        }

        offsetSaoEdges(destination + last, centre + last, first + last, second + last, table, maxima)
        return
    }

    if count >= 8
    {
        let table  = Simd.load(offsets)
        let maxima = Simd.splat(maximum)
        let last   = count - 8
        offsetSaoEdges(destination, centre, first, second, table, maxima)
        offsetSaoEdges(destination + last, centre + last, first + last, second + last, table, maxima)
        return
    }

    for column in count
    {
        let sample = centre[column]
        let above  = (sample > first[column] ? 1_u32 : 0) + (sample > second[column] ? 1_u32 : 0)
        let below  = (sample < first[column] ? 1_u32 : 0) + (sample < second[column] ? 1_u32 : 0)
        destination[column] = addSaoOffset(sample, 2 + above - below, offsets, maximum)
    }
}

// Applies a band offset to the samples of one line, from its saved copy.
//
// Only four consecutive bands carry offsets. Every other distance from the first band selects one
// of the zero entries that follow them in the table.
private func filterSaoBandLine(destination: [*] u16,
                               source: [*] const u16,
                               count: u64,
                               offsets: [*] const u8,
                               band: u8,
                               bitDepth: u32)
{
    const LastEntry = 7_u16
    let shift   = bitDepth - 5
    let maximum = cast(u16, ((1_u32 << bitDepth) - 1))
    var column  = 0_u64
    if count >= 8
    {
        let table     = Simd.loadWide(offsets)
        let maxima    = Simd.splatWide(maximum)
        let positions = Simd.splatWide(cast(u16, band))
        while column + 16 <= count
        {
            let samples = Simd.loadWide(source + column)
            let bands   = ((samples >> shift) - positions) & Simd.splatWide(31_u16)
            let entries = Math.min(bands, Simd.splatWide(LastEntry)) | Simd.splatWide(SaoIndexBase)
            Simd.store(destination + column, addSaoOffsets(samples, entries, table, maxima))
            column += 16
        }

        if column + 8 <= count
        {
            let samples = Simd.load(source + column)
            let bands   = ((samples >> shift) - Simd.lowHalf(positions)) & Simd.splat(31_u16)
            let entries = Math.min(bands, Simd.splat(LastEntry)) | Simd.splat(SaoIndexBase)
            Simd.store(destination + column, addSaoOffsets(samples, entries, Simd.lowHalf(table), Simd.lowHalf(maxima)))
            column += 8
        }
    }

    while column < count
    {
        let sample = source[column]
        let bands  = (cast(s32, (sample >> shift)) - cast(s32, band)) & 31
        destination[column] = addSaoOffset(sample, cast(u32, Math.min(bands, cast(s32, LastEntry))), offsets, maximum)
        column += 1
    }
}

impl Decoder
{
    // Reads the sample adaptive offset parameters of one coding tree block, clause 7.3.8.3.
    mtd readSaoParameters(rx, ry: s32) fail
    {
        let sps    = unwrap .activeSps
        let header = ref .header
        let index  = cast(u64, ry) * cast(u64, sps.widthInCtbs) + cast(u64, rx)

        var merged = false
        if rx > 0
        {
            let leftInSlice = .ctbAddrRs > .sliceAddrRs
            let leftInTile  = .tileId[.ctbAddrTs] == .tileId[.ctbRsToTs[.ctbAddrRs - 1]]
            if leftInSlice and leftInTile and .cabac.decision(CtxSaoMergeFlag) != 0
            {
                .sao[index] = .sao[index - 1]
                .saoUsed    = .saoUsed or .sao[index].typeIdx[0] != 0 or .sao[index].typeIdx[1] != 0
                merged      = true
            }
        }

        if not merged and ry > 0
        {
            let upInSlice = .ctbAddrRs >= .sliceAddrRs + sps.widthInCtbs
            let upInTile  = .tileId[.ctbAddrTs] == .tileId[.ctbRsToTs[.ctbAddrRs - sps.widthInCtbs]]
            if upInSlice and upInTile and .cabac.decision(CtxSaoMergeFlag) != 0
            {
                .sao[index] = .sao[index - cast(u64, sps.widthInCtbs)]
                .saoUsed    = .saoUsed or .sao[index].typeIdx[0] != 0 or .sao[index].typeIdx[1] != 0
                merged      = true
            }
        }

        if merged
        {
            return
        }

        var parameters: SaoParameters
        let pps = unwrap .activePps

        for component in 3_u32
        {
            if (component == 0 and not header.saoLuma) or (component > 0 and not header.saoChroma)
            {
                continue
            }

            // The two chroma components share one type and one class, stated with the first.
            var kind = 0_u32
            if component < 2
            {
                if .cabac.decision(CtxSaoTypeIdx) != 0
                {
                    kind = .cabac.bypass() != 0 ? 2_u32 : 1_u32
                }
            }
            else
            {
                kind = cast(u32, parameters.typeIdx[1])
            }

            parameters.typeIdx[component] = cast(u8, kind)
            if not kind
            {
                continue
            }

            let depth         = component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma
            let maximumOffset = (1_u32 << (Math.min(depth, 10_u32) - 5)) - 1
            let scale         = component == 0 ? pps.log2SaoOffsetScaleLuma : pps.log2SaoOffsetScaleChroma
            var magnitude: [4] u32
            for entry in 4_u32
            {
                var value = 0_u32
                while value < maximumOffset and .cabac.bypass() != 0
                {
                    value += 1
                }

                magnitude[entry] = value << scale
            }

            if kind == 1
            {
                for entry in 4_u32
                {
                    var value = cast(s16, magnitude[entry])
                    if magnitude[entry] != 0 and .cabac.bypass() != 0
                    {
                        value = -value
                    }

                    parameters.offsets[component, entry + 1] = value
                }

                parameters.bandPosition[component] = cast(u8, .cabac.bypassBits(5))
            }
            else
            {
                // An edge offset states magnitudes only: the first two raise a sample and the
                // last two lower it, clause 7.4.9.3.
                parameters.offsets[component, 1] = cast(s16, magnitude[0])
                parameters.offsets[component, 2] = cast(s16, magnitude[1])
                parameters.offsets[component, 3] = -cast(s16, magnitude[2])
                parameters.offsets[component, 4] = -cast(s16, magnitude[3])
                if component < 2
                {
                    parameters.eoClass[component] = cast(u8, .cabac.bypassBits(2))
                }
                else
                {
                    parameters.eoClass[2] = parameters.eoClass[1]
                }
            }
        }

        .sao[index] = parameters
        if parameters.typeIdx[0] != 0 or parameters.typeIdx[1] != 0 or parameters.typeIdx[2] != 0
        {
            .saoUsed = true
        }
    }

    // Applies the sample adaptive offset of every coding tree block, clause 8.7.3.
    mtd applySampleAdaptiveOffset()
        where ends .saoLines
        where ends .saoRuns
    {
        let sps = unwrap .activeSps
        if not sps.saoEnabled or not .saoUsed
        {
            return
        }

        .prepareSaoStorage()

        const MinParallelSaoPixels = 1280_u64 * 720
        let rows = sps.heightInCtbs
        if rows > 1 and
           cast(u64, sps.width) * sps.height >= MinParallelSaoPixels and
           Swag.workerCount() > 1
        {
            // Each half overwrites a line the other one compares with, so both lines beside the
            // split are saved before either half starts.
            let middle = rows / 2
            for component in .saoComponentCount()
            {
                let plane = .saoPlane(component)
                let split = middle * plane.ctbHeight
                plane.saveLine(plane.savedLine(1, split - 1), split - 1)
                plane.saveLine(plane.splitLine(), split)
            }

            let decoder = me
            var jobs: Swag.TaskGroup
            jobs.spawn(func|decoder, middle|()
            {
                decoder.applySaoRows(0, middle, 0)
            })
            .applySaoRows(middle, rows, 1)
            return
        }

        .applySaoRows(0, rows, 0)
    }

    // Applies the offsets of one coding tree block row, once the rows around it are deblocked.
    //
    // The rows of a picture come in order: the last deblocked line of each stays among the saved
    // lines for the next one.
    mtd applySaoCtbRow(row: u32)
        where ends .saoLines
        where ends .saoRuns
    {
        if not .activeSps!.saoEnabled
        {
            return
        }

        .prepareSaoStorage()
        for component in .saoComponentCount()
        {
            let plane = .saoPlane(component)
            .offsetRowActive[component] = .applySaoRow(ref plane, row, 0, .offsetRowActive[component], null)
        }
    }

    #[Swag.Inline]
    private mtd const saoComponentCount()->u32 => .current!.chromaWidth ? 3_u32 : 1_u32

    private mtd prepareSaoStorage()
    {
        .saoLines.resize(3 * SaoSavedLines * .current!.strideLuma)
        .saoRuns.resize(2 * cast(u64, .activeSps!.widthInCtbs))
    }

    private mtd saoPlane(component: u32)->SaoPlane
    {
        let sps    = unwrap .activeSps
        let frame  = unwrap .current
        let luma   = component == 0
        let plane  = luma ? ref frame.luma : component == 1 ? ref frame.chromaB : ref frame.chromaR
        let stride = luma ? frame.strideLuma : frame.strideChroma
        let scaleX = luma ? 1_u32 : sps.subWidthC
        let scaleY = luma ? 1_u32 : sps.subHeightC

        with var result: SaoPlane
        {
            .samples   = plane.storage() + cast(u64, FramePadding) * stride + cast(u64, FramePadding)
            .saved     = me.saoLines.storage() + cast(u64, component) * SaoSavedLines * frame.strideLuma
            .stride    = stride
            .width     = sps.width / scaleX
            .height    = sps.height / scaleY
            .ctbWidth  = sps.ctbSize / scaleX
            .ctbHeight = sps.ctbSize / scaleY
            .bitDepth  = luma ? sps.bitDepthLuma : sps.bitDepthChroma
            .component = component
        }

        return result
    }

    // Filters a range of coding tree block rows that `half` has to itself.
    private mtd applySaoRows(firstRow, endRow, half: u32)
    {
        let isSplit = endRow < .activeSps!.heightInCtbs
        for component in .saoComponentCount()
        {
            // The second half finds the line above it already saved.
            let plane = .saoPlane(component)
            var saved = firstRow != 0
            for row in firstRow until endRow
            {
                let below: maybe [*] const u16 = isSplit and row + 1 == endRow ? plane.splitLine() : null
                saved = .applySaoRow(ref plane, row, half, saved, below)
            }
        }
    }

    // Applies the offsets of one coding tree block row in place, and returns whether it had any.
    //
    // The filter compares deblocked samples, so each line is saved before it changes and stays
    // available to the line below it. `aboveSaved` tells whether the row above did that for its
    // last line; it otherwise left that line as deblocking did. `below` replaces the line under
    // the row when another task may already have changed it.
    private mtd applySaoRow(plane: *const SaoPlane, row, half: u32, aboveSaved: bool, below: maybe [*] const u16)->bool
    {
        let runs  = .saoRuns.storage() + cast(u64, half) * cast(u64, .activeSps!.widthInCtbs)
        let count = .gatherSaoRuns(runs, plane, row)
        if not count
        {
            return false
        }

        let top     = row * plane.ctbHeight
        let bottom  = Math.min(top + plane.ctbHeight, plane.height)
        let maximum = cast(u16, ((1_u32 << plane.bitDepth) - 1))
        if top and not aboveSaved
        {
            plane.saveLine(plane.savedLine(half, top - 1), top - 1)
        }

        for y in top until bottom
        {
            let destination = plane.line(y)
            let centre      = plane.savedLine(half, y)
            plane.saveLine(centre, y)

            let above = plane.savedLine(half, y + 1)
            var under: [*] const u16 = destination + plane.stride
            if below and y + 1 == bottom
            {
                under = below
            }

            for index in count
            {
                let run    = runs + index
                let width  = run.limit - run.begin
                let isDeep = plane.bitDepth > 12
                if run.kind == SaoBand and isDeep
                {
                    filterDeepSaoBand(destination + run.begin, centre + run.begin, width, .saoOffsetsOf(plane, row, run), run.band, plane.bitDepth)
                    continue
                }

                if run.kind == SaoBand
                {
                    filterSaoBandLine(destination + run.begin, centre + run.begin, width, ref run.offsets[0], run.band, plane.bitDepth)
                    continue
                }

                var first:  [*] const u16 = centre
                var second: [*] const u16 = centre
                if run.eoClass
                {
                    if y == 0 or y + 1 == plane.height
                    {
                        continue
                    }

                    first  = above
                    second = under
                }

                let one = first + run.begin + run.h0
                let two = second + run.begin + run.h1
                if isDeep
                {
                    filterDeepSaoEdge(destination + run.begin, centre + run.begin, one, two, width, .saoOffsetsOf(plane, row, run), maximum)
                }
                else
                {
                    filterSaoEdgeLine(destination + run.begin, centre + run.begin, one, two, width, ref run.offsets[0], maximum)
                }

                if run.guarded
                {
                    run.restoreLine(destination, centre, y == top, y + 1 == bottom)
                }
            }

            if .hasExactBlocks()
            {
                .restoreExactBlocks(destination, centre, plane, y)
            }
        }

        return true
    }

    // Returns the offsets of a span as its first block states them, the flat entry first.
    private mtd const saoOffsetsOf(plane: *const SaoPlane, row: u32, run: *const SaoRun)->[*] const s16
        => ref .sao[cast(u64, row) * .activeSps!.widthInCtbs + run.start / plane.ctbWidth].offsets[plane.component, 0]

    // Reports whether the picture can hold blocks that no in-loop filter changes.
    private mtd const hasExactBlocks()->bool
    {
        let sps = unwrap .activeSps
        return .activePps!.transquantBypassEnabled or (sps.pcmEnabled and sps.pcmLoopFilterDisabled)
    }

    // Gives the exact blocks of one line the samples they had before the offsets.
    private mtd const restoreExactBlocks(destination: [*] u16, centre: [*] const u16, plane: *const SaoPlane, y: u32)
    {
        let sps        = unwrap .activeSps
        let blockWidth = plane.component ? 4 / sps.subWidthC : 4_u32
        let lumaY      = plane.component ? y * sps.subHeightC : y
        let flags      = .edgeFlags.storage() + cast(u64, lumaY >> MinBlockLog2) * .gridWidth
        for block in cast(u64, .gridWidth) where flags[block] & BlockIsExact
        {
            for column in cast(u64, blockWidth)
            {
                let x = block * blockWidth + column
                destination[x] = centre[x]
            }
        }
    }

    // Describes the blocks of one row that carry offsets, joining neighbours that share them, and
    // returns the number of spans.
    private mtd const gatherSaoRuns(runs: [*] SaoRun, plane: *const SaoPlane, row: u32)->u64
    {
        let columns    = cast(u64, .activeSps!.widthInCtbs)
        let parameters = .sao.storage() + cast(u64, row) * columns
        let component  = plane.component
        let isGuarded  = .sliceParams.count > 1 or not .activePps!.loopFilterAcrossTiles
        var count      = 0_u64
        for rx in columns
        {
            let block = parameters + rx
            let kind  = block.typeIdx[component]
            let start = rx * cast(u64, plane.ctbWidth)
            let end   = Math.min(start + cast(u64, plane.ctbWidth), cast(u64, plane.width))
            if not kind or start >= end
            {
                continue
            }

            let run = runs + count
            if count and not isGuarded
            {
                let previous = run - 1
                if previous.end == start and hasSameOffsets(block, block - 1, component)
                {
                    previous.end = end
                    continue
                }
            }

            run.start   = start
            run.end     = end
            run.kind    = kind
            run.band    = block.bandPosition[component]
            run.eoClass = block.eoClass[component]
            run.guarded = false
            if plane.bitDepth <= 12
            {
                run.setOffsets(ref block.offsets[component, 1])
            }

            if kind == SaoEdge
            {
                run.h0 = SaoEdgeHPos[run.eoClass, 0]
                run.h1 = SaoEdgeHPos[run.eoClass, 1]
                if isGuarded
                {
                    .guardSaoRun(run, cast(s32, rx), cast(s32, row))
                }
            }

            count += 1
        }

        // A sample whose comparison would leave the picture keeps the value deblocking gave it.
        for index in count
        {
            let run      = runs + index
            let hasSides = run.kind == SaoEdge and run.h0
            run.begin = hasSides ? Math.max(run.start, 1) : run.start
            run.limit = hasSides ? Math.min(run.end, cast(u64, plane.width) - 1) : run.end
        }

        return count
    }

    // Finds the samples of one block whose neighbours belong to a slice or tile it may not read.
    //
    // A diagonal corner compares with the diagonal block directly, since the two side neighbours
    // can belong to different slices.
    private mtd const guardSaoRun(run: *SaoRun, rx, ry: s32)
    {
        let sps     = unwrap .activeSps
        let columns = cast(s32, sps.widthInCtbs)
        let rows    = cast(s32, sps.heightInCtbs)
        let address = cast(u64, ry * columns + rx)
        for side in 2
        {
            let nx        = rx + cast(s32, SaoEdgeHPos[run.eoClass, side])
            let ny        = ry + cast(s32, SaoEdgeVPos[run.eoClass, side])
            let hasColumn = nx != rx and nx >= 0 and nx < columns
            let hasRow    = ny != ry and ny >= 0 and ny < rows

            var guard: SaoGuard
            guard.column = hasColumn and not .canFilterAcrossBlocks(address, cast(u64, ry * columns + nx))
            guard.row    = hasRow and not .canFilterAcrossBlocks(address, cast(u64, ny * columns + rx))
            guard.corner = hasColumn and hasRow and not .canFilterAcrossBlocks(address, cast(u64, ny * columns + nx))

            run.guards[side] = guard
            run.guarded      = run.guarded or guard.column or guard.row or guard.corner
        }
    }
}
