//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns normative in-loop edge filtering.
//
#global namespace Hevc
#global internal

using Core, Core.Math

// Reads the four lines of a horizontal edge at one position across it.
//
// Crossing a horizontal edge moves by a row, so the four lines of a segment are four
// consecutive samples of the same row: one load holds all four, and the whole segment filters
// in lanes. The load reads eight, which the padding of every plane keeps inside the row.
#[Swag.Inline]
private func lineQuad(line: [*] const u16, offset: s64)->Simd.S16x8 => cast #bit(Simd.S16x8, Simd.load(ref line[offset]))

// Writes back the four lines the quad above holds.
#[Swag.Inline]
private func storeQuad(line: [*] u16, offset: s64, value: Simd.S16x8) { cast([*] u64, ref line[offset])[0] = cast #bit(Simd.U64x2, value)[0] }

// The normative chroma delta is common to both edge orientations.
#[Swag.Inline]
private func chromaDeblockDelta(p1, p0, q0, q1: Simd.S16x8, bound: Simd.S16x8)->Simd.S16x8
{
    let zero = Simd.splat(0_s16)
    return Math.clamp((((q0 - p0) << 2) + p1 - q1 + Simd.splat(4_s16)) >> 3, zero - bound, bound)
}

// Filters the two adjacent chroma samples of a horizontal edge. Each read
// and write covers exactly two u16 samples, including at the picture boundary.
#[Swag.Inline]
func filterChromaPair(line: [*] u16, stride: s64, tc, maximum: s32)
{
    let p0    = cast #bit(Simd.S16x8, Simd.splat(cast([*] const u32, ref line[-stride])[0]))
    let p1    = cast #bit(Simd.S16x8, Simd.splat(cast([*] const u32, ref line[-2 * stride])[0]))
    let q0    = cast #bit(Simd.S16x8, Simd.splat(cast([*] const u32, ref line[0])[0]))
    let q1    = cast #bit(Simd.S16x8, Simd.splat(cast([*] const u32, ref line[stride])[0]))
    let zero  = Simd.splat(0_s16)
    let bound = Simd.splat(cast(s16, tc))
    let max   = Simd.splat(cast(s16, maximum))
    let delta = chromaDeblockDelta(p1, p0, q0, q1, bound)
    let p     = Math.clamp(p0 + delta, zero, max)
    let q     = Math.clamp(q0 - delta, zero, max)
    cast([*] u32, ref line[-stride])[0] = cast #bit(Simd.U32x4, p)[0]
    cast([*] u32, ref line[0])[0]       = cast #bit(Simd.U32x4, q)[0]
}

// Filters the two rows of a vertical chroma edge. Each row supplies p1, p0,
// q0 and q1 in one eight-byte load; only p0 and q0 are written back.
// At twelve bits the unrounded chroma delta is within [-20475, 20479].
#[Swag.Inline]
func filterChromaVerticalPair(line: [*] u16, stride: s64, tc, maximum: s32)
{
    let row0   = cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, line - 2)[0]))
    let row1   = cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, line + stride - 2)[0]))
    let pairs  = Simd.interleaveLow(row0, row1)
    let p1     = cast #bit(Simd.S16x8, pairs)
    let p0     = cast #bit(Simd.S16x8, Simd.align(pairs, pairs, 4))
    let q0     = cast #bit(Simd.S16x8, Simd.align(pairs, pairs, 8))
    let q1     = cast #bit(Simd.S16x8, Simd.align(pairs, pairs, 12))
    let zero   = Simd.splat(0_s16)
    let bound  = Simd.splat(cast(s16, tc))
    let max    = Simd.splat(cast(s16, maximum))
    let delta  = chromaDeblockDelta(p1, p0, q0, q1, bound)
    let p      = Math.clamp(p0 + delta, zero, max)
    let q      = Math.clamp(q0 - delta, zero, max)
    let output = cast #bit(Simd.U32x4, Simd.interleaveLow(cast #bit(Simd.U16x8, p), cast #bit(Simd.U16x8, q)))
    cast([*] u32, line - 1)[0] = output[0]
    cast([*] u32, line + stride - 1)[0] = output[1]
}

// Holds `value` within `limit` of what the sample was, which is what the strong filter is
// allowed to move it by, clause 8.7.2.5.7.
#[Swag.Inline]
private func holdNear(original, value, limit: Simd.S16x8)->Simd.S16x8 => Math.clamp(value, original - limit, original + limit)

// What the loop filters and later pictures need of one slice, long after the slice that carried it was parsed.
struct SliceDeblock
{
    disabled:               bool
    loopFilterAcrossSlices: bool
    betaOffsetDiv2:         s8
    tcOffsetDiv2:           s8

    // The slices of a picture can use different picture parameter sets.
    chromaQpOffset: [2] s32

    // Order count of each reference. The same index can name another picture in the next slice.
    refPoc:      [ListCount, MaxRefPics] s32
    refLongTerm: [ListCount, MaxRefPics] bool     // Which of them were long-term pictures.
}

// The bits of the per-block edge grid: which of a block's two leading edges start a transform or
// a prediction block, which is what decides whether the loop filter looks at them at all.
const EdgeTransformLeft  = 1_u8
const EdgeTransformTop   = 2_u8
const EdgePredictionLeft = 4_u8
const EdgePredictionTop  = 8_u8

// Marks the blocks both in-loop filters leave as decoded: lossless ones, and raw ones when the
// sequence asks for it.
const BlockIsExact = 16_u8

// The samples of an exact block, held while the edge it shares with another block is filtered.
private struct ExactBlock
{
    planes: [3, 4, 4] u16
}

impl ExactBlock
{
    // Copies a block of four luma samples a side, and its chroma, from the frame or back to it.
    mtd transfer!{Restore: bool}(frame: *Frame, sps: *const Sps, x, y: s32)
    {
        for component in frame.chromaWidth ? 3_u32 : 1_u32
        {
            let scaleX  = component ? cast(s32, sps.subWidthC) : 1_s32
            let scaleY  = component ? cast(s32, sps.subHeightC) : 1_s32
            let samples = component ? frame.chromaAtMutable(component - 1, x / scaleX, y / scaleY) : frame.lumaAtMutable(x, y)
            let stride  = component ? frame.strideChroma : frame.strideLuma
            for row in cast(u64, 4 / scaleY)
            {
                for column in cast(u64, 4 / scaleX)
                {
                    #static if Restore
                    {
                        samples[row * stride + column] = .planes[component, row, column]
                    }
                    else
                    {
                        .planes[component, row, column] = samples[row * stride + column]
                    }
                }
            }
        }
    }
}

// The chroma threshold is shared by both edge directions.
#[Swag.Inline]
private func chromaDeblockTc(sps: *const Sps, slice: *const SliceDeblock, averageQp: s32, component, bitDepth: u32)->s32
{
    let average = averageQp + slice.chromaQpOffset[component - 1]

    var chromaQp = average
    if sps.chromaArrayType == 1
    {
        if average >= 30 and average <= 43
        {
            chromaQp = cast(s32, ChromaQpMapping[average - 30])
        }
        else if average > 43
        {
            chromaQp = average - 6
        }
    }
    else
    {
        chromaQp = Math.min(average, 51)
    }

    let tcQ = Math.clamp(chromaQp + 2 + (cast(s32, slice.tcOffsetDiv2) << 1), 0, 53)
    let tc  = cast(s32, DeblockTc[tcQ]) * (1 << (bitDepth - 8))
    return tc
}

private const DeblockLanes = 8_u32

private struct DeblockContext
{
    decoder:   *Decoder
    vertical:  bool
    stepY:     u32
    bandCount: u32
    laneCount: u32
}

impl Decoder
{
    // Marks the leading edges of one block in the edge grid.
    mtd markEdges(x0, y0, width, height: s32, leftMask, topMask: u8)
    {
        let blocksX = cast(u32, width) >> MinBlockLog2
        let blocksY = cast(u32, height) >> MinBlockLog2
        let origin  = .blockIndex(x0, y0)

        for row in blocksY
        {
            .edgeFlags[origin + cast(u64, row) * cast(u64, .gridWidth)] |= leftMask
        }

        for column in blocksX
        {
            .edgeFlags[origin + cast(u64, column)] |= topMask
        }
    }

    // Filters the block edges of the whole picture, clause 8.7.2.
    //
    // Every vertical edge is filtered before any horizontal one, because the horizontal pass reads
    // what the vertical pass produced.
    mtd deblockPicture()
    {
        .filterEdges(vertical: true)
        .filterEdges(vertical: false)
    }

    // Filters the edges of one coding tree block row, the vertical ones first.
    //
    // The horizontal edge at the top of the row also changes the last lines of the row above,
    // whose vertical edges were filtered with that row.
    mtd deblockCtbRow(row: u32)
    {
        let sps   = unwrap .activeSps
        let first = row << sps.ctbLog2Size
        let end   = Math.min(first + sps.ctbSize, sps.height)
        for vertical in [true, false]
        {
            var y = first
            while y < end
            {
                .filterBlockRow(y, vertical)
                y += vertical ? 4 : 8
            }
        }
    }

    // Filters every edge of one direction, clause 8.7.2.3.
    private mtd filterEdges(vertical: bool)
    {
        let sps       = unwrap .activeSps
        let stepY     = vertical ? 4_u32 : 8_u32
        let bandCount = (sps.height + stepY - 1) / stepY
        let laneCount = Math.min(Swag.workerCount(), DeblockLanes, bandCount)

        if laneCount > 1
        {
            var context = DeblockContext{me, vertical, stepY, bandCount, laneCount}
            parallel for |ref context| parIndex in cast(u64, laneCount)
            {
                var band = cast(u32, parIndex)
                while band < context.bandCount
                {
                    context.decoder.filterBlockRow(band * context.stepY, context.vertical)
                    band += context.laneCount
                }
            }

            return
        }

        for band in bandCount
        {
            .filterBlockRow(band * stepY, vertical)
        }
    }

    // Filters the leading edges of one row of four-sample blocks.
    //
    // Most blocks carry none, so eight flags are tested at once. Vertical edges only filter on the
    // eight-sample grid, which is every other block.
    private mtd filterBlockRow(y: u32, vertical: bool)
    {
        if not vertical and not y
        {
            return
        }

        const LeftEdges = 0x0005_0005_0005_0005_u64
        const TopEdges  = 0x0A0A_0A0A_0A0A_0A0A_u64
        #assert(LeftEdges & 0xFF == EdgeTransformLeft | EdgePredictionLeft)
        #assert(TopEdges & 0xFF == EdgeTransformTop | EdgePredictionTop)

        let origin = .blockIndex(0, cast(s32, y))
        let flags  = .edgeFlags.storage() + origin
        let mask   = vertical ? LeftEdges : TopEdges
        let width  = cast(u64, .gridWidth)
        var column = 0_u64
        while column < width
        {
            var edges = 0_u64
            if column + 8 <= width
            {
                edges = cast([*] const u64, flags + column)[0]
            }
            else
            {
                Memory.copy(ref edges, flags + column, width - column)
            }

            edges &= mask
            if vertical and not column
            {
                edges &= ~0xFF_u64
            }

            while edges
            {
                let offset = Swag.trailingZeros(edges) / 8
                let block  = column + offset
                edges &= ~(0xFF_u64 << (offset * 8))
                .filterFlaggedEdge(cast(s32, block << MinBlockLog2), cast(s32, y), vertical, origin + block, flags[block])
            }

            column += 8
        }
    }

    // Filters an edge the block flags carry, when the filter may cross it and has a strength.
    private mtd filterFlaggedEdge(x, y: s32, vertical: bool, index: u64, flags: u8)
    {
        let sps = unwrap .activeSps
        let xP  = vertical ? x - 1 : x
        let yP  = vertical ? y : y - 1

        // An edge inside a coding tree block separates samples of one slice and one tile.
        let isOuter = (cast(u32, (vertical ? x : y)) & (sps.ctbSize - 1)) == 0
        if isOuter and not .filterAcrossAllowed(x, y, xP, yP)
        {
            return
        }

        // The edge scans visit aligned four-sample blocks and skip the outer border.
        let indexP   = index - (vertical ? 1_u64 : cast(u64, .gridWidth))
        let strength = .boundaryStrength(index, indexP, vertical, flags)
        if not strength
        {
            return
        }

        if (flags | .edgeFlags[indexP]) & BlockIsExact
        {
            if flags & .edgeFlags[indexP] & BlockIsExact
            {
                return
            }

            let isLeading = (flags & BlockIsExact) == 0
            let blockX    = isLeading and vertical ? x - 4 : x
            let blockY    = isLeading and not vertical ? y - 4 : y
            var block: ExactBlock
            block.transfer!{false}(unwrap .current, sps, blockX, blockY)
            .filterEdgeSamples(x, y, vertical, strength, index, indexP)
            block.transfer!{true}(.current, sps, blockX, blockY)
            return
        }

        .filterEdgeSamples(x, y, vertical, strength, index, indexP)
    }

    // Filters the samples of every component on both sides of an edge.
    #[Swag.Inline]
    private mtd filterEdgeSamples(x, y: s32, vertical: bool, strength: u32, index, indexP: u64)
    {
        let sps       = unwrap .activeSps
        let qpP       = cast(s32, .qpY[indexP])
        let qpQ       = cast(s32, .qpY[index])
        let averageQp = (qpP + qpQ + 1) >> 1
        let slice     = ref .sliceParams[cast(u64, .ctbSliceIndex[.ctbAddressRs(x, y)])]
        .filterLumaEdge(x, y, vertical, strength, averageQp, slice)

        // Chroma edges are eight samples apart in the chroma grid and require an
        // intra block on one side.
        if strength == 2 and .current!.chromaWidth
        {
            if vertical
            {
                if (cast(u32, x) & (8 * sps.subWidthC - 1)) == 0
                {
                    .filterChromaEdgeVertical(x, y, averageQp, 1, slice)
                    .filterChromaEdgeVertical(x, y, averageQp, 2, slice)
                }
            }
            else
            {
                if (cast(u32, y) & (8 * sps.subHeightC - 1)) == 0
                {
                    .filterChromaEdgeHorizontal(x, y, averageQp, 1, slice)
                    .filterChromaEdgeHorizontal(x, y, averageQp, 2, slice)
                }
            }
        }
    }

    // Reports whether the loop filter may cross this edge, clause 8.7.2.
    private mtd const filterAcrossAllowed(x, y, xP, yP: s32)->bool
        => .canFilterAcrossBlocks(.ctbAddressRs(x, y), .ctbAddressRs(xP, yP))

    // Both in-loop filters use the boundaries of the current CTB, with addresses in raster order.
    mtd const canFilterAcrossBlocks(current, neighbour: u64)->bool
    {
        if current == neighbour
        {
            return true
        }

        let pps = unwrap .activePps
        if not pps.loopFilterAcrossTiles and .tileId[.ctbRsToTs[current]] != .tileId[.ctbRsToTs[neighbour]]
        {
            return false
        }

        // The later of the two slices decides for the boundary they share, clause 8.7.3.2.
        let slice = ref .sliceParams[Math.max(.ctbSliceIndex[current], .ctbSliceIndex[neighbour])]
        return slice.loopFilterAcrossSlices or .ctbSliceAddr[current] == .ctbSliceAddr[neighbour]
    }

    // Derives the boundary strength of one edge, clause 8.7.2.4.
    private mtd const boundaryStrength(indexQ, indexP: u64, vertical: bool, flags: u8)->u32
    {
        if .predMode[indexQ] == ModeIntra or .predMode[indexP] == ModeIntra
        {
            return 2
        }

        let transformEdge = (flags & (vertical ? EdgeTransformLeft : EdgeTransformTop)) != 0
        if transformEdge and (.cbfLuma[indexQ] != 0 or .cbfLuma[indexP] != 0)
        {
            return 1
        }

        let motionQ = ref .motion[indexQ]
        let motionP = ref .motion[indexP]
        let sliceQ  = .sliceOfBlock(indexQ)
        let sliceP  = .sliceOfBlock(indexP)

        // Blocks of one prediction unit share its whole record, which settles most of the others.
        if sliceQ == sliceP and motionQ.isSame(motionP)
        {
            return 0
        }

        return motionDiffers(motionQ, motionP, ref .sliceParams[sliceQ], ref .sliceParams[sliceP]) ? 1_u32 : 0_u32
    }

    // Returns which entry of `sliceParams` covers a four-sample block.
    mtd const sliceOfBlock(index: u64)->u64
    {
        if .sliceParams.count == 1
        {
            return 0
        }

        let width = cast(u64, .gridWidth)
        let x     = cast(s32, (index % width) << MinBlockLog2)
        let y     = cast(s32, (index / width) << MinBlockLog2)
        return .ctbSliceIndex[.ctbAddressRs(x, y)]
    }

    // Reports whether two prediction blocks differ enough for the edge between them to be
    // filtered, clause 8.7.2.4. Each side names its references through its own slice.
    private func motionDiffers(left, right: *const PuMotion, leftSlice, rightSlice: *const SliceDeblock)->bool
    {
        var leftPoc, rightPoc: [2] s32
        var leftCount, rightCount = 0_u32
        for list in ListCount
        {
            if (cast(u32, left.predFlags) & (1_u32 << list)) != 0
            {
                leftPoc[leftCount] = leftSlice.refPoc[list, cast(u32, left.refIdx[list])]
                leftCount += 1
            }

            if (cast(u32, right.predFlags) & (1_u32 << list)) != 0
            {
                rightPoc[rightCount] = rightSlice.refPoc[list, cast(u32, right.refIdx[list])]
                rightCount += 1
            }
        }

        if leftCount != rightCount
        {
            return true
        }

        // The two sides have to name the same pictures, whichever list each used.
        if leftCount == 1
        {
            if leftPoc[0] != rightPoc[0]
            {
                return true
            }

            let leftList  = (left.predFlags & 1) != 0 ? 0_u32 : 1_u32
            let rightList = (right.predFlags & 1) != 0 ? 0_u32 : 1_u32
            return motionFar(left, leftList, right, rightList)
        }

        if not leftCount
        {
            return false
        }

        let sameOrder    = leftPoc[0] == rightPoc[0] and leftPoc[1] == rightPoc[1]
        let crossedOrder = leftPoc[0] == rightPoc[1] and leftPoc[1] == rightPoc[0]
        if not sameOrder and not crossedOrder
        {
            return true
        }

        if leftPoc[0] == leftPoc[1]
        {
            // Both vectors point at the same picture, so both pairings have to be close.
            let straight = motionFar(left, 0, right, 0) or motionFar(left, 1, right, 1)
            let crossed  = motionFar(left, 0, right, 1) or motionFar(left, 1, right, 0)
            return straight and crossed
        }

        if sameOrder
        {
            return motionFar(left, 0, right, 0) or motionFar(left, 1, right, 1)
        }

        return motionFar(left, 0, right, 1) or motionFar(left, 1, right, 0)
    }

    // Reports whether two motion vectors differ by a whole sample or more.
    private func motionFar(left: *const PuMotion, leftList: u32, right: *const PuMotion, rightList: u32)->bool
    {
        let dx = Math.abs(cast(s32, left.mv[leftList, 0]) - cast(s32, right.mv[rightList, 0]))
        let dy = Math.abs(cast(s32, left.mv[leftList, 1]) - cast(s32, right.mv[rightList, 1]))
        return dx >= 4 or dy >= 4
    }

    // Filters one four-line luma edge, clauses 8.7.2.5.3 and 8.7.2.5.7.
    //
    // The segment is addressed by two steps rather than by a coordinate pair: one that walks the
    // four lines of the edge and one that crosses it. Both directions then read and write through
    // the same offsets, and the whole filter costs no address arithmetic beyond an index.
    private mtd filterLumaEdge(x, y: s32, vertical: bool, strength: u32, averageQp: s32, slice: *const SliceDeblock)
    {
        if slice.disabled
        {
            return
        }

        let sps      = unwrap .activeSps
        let frame    = unwrap .current
        let bitDepth = sps.bitDepthLuma
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))

        let betaQ = Math.clamp(averageQp + (cast(s32, slice.betaOffsetDiv2) << 1), 0, 51)
        let beta  = cast(s32, DeblockBeta[betaQ]) * (1 << (bitDepth - 8))
        let tcQ   = Math.clamp(averageQp + 2 * (cast(s32, strength) - 1) + (cast(s32, slice.tcOffsetDiv2) << 1), 0, 53)
        let tc    = cast(s32, DeblockTc[tcQ]) * (1 << (bitDepth - 8))
        if not beta
        {
            return
        }

        let stride    = cast(s64, frame.strideLuma)
        let origin    = frame.luma.storage() + cast(u64, (y + cast(s32, FramePadding))) * frame.strideLuma + cast(u64, (x + cast(s32, FramePadding)))
        let lineStep  = vertical ? stride : 1_s64
        let crossStep = vertical ? 1_s64 : stride

        // The two outer lines of the segment decide for all four, clause 8.7.2.5.3.
        let a = origin
        let d = origin + 3 * lineStep

        let p0a = cast(s32, a[-crossStep])
        let p1a = cast(s32, a[-2 * crossStep])
        let p2a = cast(s32, a[-3 * crossStep])
        let q0a = cast(s32, a[0])
        let q1a = cast(s32, a[crossStep])
        let q2a = cast(s32, a[2 * crossStep])

        let p0d = cast(s32, d[-crossStep])
        let p1d = cast(s32, d[-2 * crossStep])
        let p2d = cast(s32, d[-3 * crossStep])
        let q0d = cast(s32, d[0])
        let q1d = cast(s32, d[crossStep])
        let q2d = cast(s32, d[2 * crossStep])

        let dp0  = Math.abs(p2a - 2 * p1a + p0a)
        let dp3  = Math.abs(p2d - 2 * p1d + p0d)
        let dq0  = Math.abs(q2a - 2 * q1a + q0a)
        let dq3  = Math.abs(q2d - 2 * q1d + q0d)
        let dpq0 = dp0 + dq0
        let dpq3 = dp3 + dq3
        let dp   = dp0 + dp3
        let dq   = dq0 + dq3
        let d0   = dpq0 + dpq3
        if d0 >= beta
        {
            return
        }

        let strong = .strongFilterDecision(a, crossStep, 2 * dpq0, beta, tc, p0a, q0a) and
                     .strongFilterDecision(d, crossStep, 2 * dpq3, beta, tc, p0d, q0d)
        let filterP = dp < ((beta + (beta >> 1)) >> 3)
        let filterQ = dq < ((beta + (beta >> 1)) >> 3)

        if bitDepth > 12
        {
            filterDeepLumaEdge(origin, lineStep, crossStep, strong, filterP, filterQ, tc, maximum)
            return
        }

        if not vertical
        {
            .filterLumaQuad(origin, crossStep, strong, filterP, filterQ, tc, maximum)
            return
        }

        .filterLumaVerticalQuad(origin, stride, strong, filterP, filterQ, tc, maximum)
    }

    // Vertical edges are eight samples apart and bands are four rows high, so each
    // transposed segment owns its full eight-sample rows even when bands run in parallel.
    // The last four scratch samples also keep the filter's wide loads in bounds.
    #[Swag.NoInline]
    mtd filterLumaVerticalQuad(line: [*] u16, stride: s64, strong, filterP, filterQ: bool, tc, maximum: s32)
    {
        let start = line - 4
        let r0    = Simd.load(start)
        let r1    = Simd.load(start + stride)
        let r2    = Simd.load(start + 2 * stride)
        let r3    = Simd.load(start + 3 * stride)
        let a0    = Simd.interleaveLow(r0, r1)
        let a1    = Simd.interleaveLow(r2, r3)
        let a2    = Simd.interleaveHigh(r0, r1)
        let a3    = Simd.interleaveHigh(r2, r3)
        var columns: [40] u16
        Simd.store(ref columns[0], cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U32x4, a0), cast #bit(Simd.U32x4, a1))))
        Simd.store(ref columns[8], cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U32x4, a0), cast #bit(Simd.U32x4, a1))))
        Simd.store(ref columns[16], cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U32x4, a2), cast #bit(Simd.U32x4, a3))))
        Simd.store(ref columns[24], cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U32x4, a2), cast #bit(Simd.U32x4, a3))))
        .filterLumaQuad(ref columns[16], 4, strong, filterP, filterQ, tc, maximum)

        let b0 = Simd.load(ref columns[0])
        let b1 = Simd.load(ref columns[8])
        let b2 = Simd.load(ref columns[16])
        let b3 = Simd.load(ref columns[24])
        let c0 = cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, b0), cast #bit(Simd.U64x2, b1)))
        let c1 = cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, b0), cast #bit(Simd.U64x2, b1)))
        let c2 = cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, b2), cast #bit(Simd.U64x2, b3)))
        let c3 = cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, b2), cast #bit(Simd.U64x2, b3)))
        let d0 = Simd.interleaveLow(c0, c1)
        let d1 = Simd.interleaveHigh(c0, c1)
        let d2 = Simd.interleaveLow(c2, c3)
        let d3 = Simd.interleaveHigh(c2, c3)
        let e0 = Simd.interleaveLow(cast #bit(Simd.U32x4, d0), cast #bit(Simd.U32x4, d1))
        let e1 = Simd.interleaveHigh(cast #bit(Simd.U32x4, d0), cast #bit(Simd.U32x4, d1))
        let e2 = Simd.interleaveLow(cast #bit(Simd.U32x4, d2), cast #bit(Simd.U32x4, d3))
        let e3 = Simd.interleaveHigh(cast #bit(Simd.U32x4, d2), cast #bit(Simd.U32x4, d3))
        Simd.store(start, cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, e0), cast #bit(Simd.U64x2, e2))))
        Simd.store(start + stride, cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, e0), cast #bit(Simd.U64x2, e2))))
        Simd.store(start + 2 * stride, cast #bit(Simd.U16x8, Simd.interleaveLow(cast #bit(Simd.U64x2, e1), cast #bit(Simd.U64x2, e3))))
        Simd.store(start + 3 * stride, cast #bit(Simd.U16x8, Simd.interleaveHigh(cast #bit(Simd.U64x2, e1), cast #bit(Simd.U64x2, e3))))
    }

    // Filters the four lines of one horizontal luma edge segment at once, clause 8.7.2.5.7.
    //
    // Every decision the clause makes is made for the segment, not for the line: which filter
    // to use, whether each side may move, and by how much. Only the weak filter's own bound
    // varies per line, and a comparison answers that for four lines as readily as for one.
    private mtd filterLumaQuad(line: [*] u16, crossStep: s64, strong, filterP, filterQ: bool, tc, maximum: s32)
    {
        let p0 = lineQuad(line, -crossStep)
        let p1 = lineQuad(line, -2 * crossStep)
        let p2 = lineQuad(line, -3 * crossStep)
        let q0 = lineQuad(line, 0)
        let q1 = lineQuad(line, crossStep)
        let q2 = lineQuad(line, 2 * crossStep)

        if strong
        {
            let p3    = lineQuad(line, -4 * crossStep)
            let q3    = lineQuad(line, 3 * crossStep)
            let limit = Simd.splat(cast(s16, (2 * tc)))
            let fours = Simd.splat(4_s16)
            let twos  = Simd.splat(2_s16)

            storeQuad(line, -crossStep, holdNear(p0, (p2 + twos * p1 + twos * p0 + twos * q0 + q1 + fours) >> 3, limit))
            storeQuad(line, -2 * crossStep, holdNear(p1, (p2 + p1 + p0 + q0 + twos) >> 2, limit))
            storeQuad(line, -3 * crossStep, holdNear(p2, (twos * p3 + Simd.splat(3_s16) * p2 + p1 + p0 + q0 + fours) >> 3, limit))
            storeQuad(line, 0, holdNear(q0, (p1 + twos * p0 + twos * q0 + twos * q1 + q2 + fours) >> 3, limit))
            storeQuad(line, crossStep, holdNear(q1, (p0 + q0 + q1 + q2 + twos) >> 2, limit))
            storeQuad(line, 2 * crossStep, holdNear(q2, (p0 + q0 + q1 + Simd.splat(3_s16) * q2 + twos * q3 + fours) >> 3, limit))
            return
        }

        let zeros  = Simd.splat(0_s16)
        let maxima = Simd.splat(cast(s16, maximum))
        let bound  = Simd.splat(cast(s16, tc))
        var delta: Simd.S16x8
        if maximum > 1023
        {
            // The unrounded twelve-bit luma delta can exceed sixteen signed bits.
            const Weights = cast(Simd.S16x8, [9_s16, -3, 9, -3, 9, -3, 9, -3])
            let edge  = cast #bit(Simd.U16x8, (q0 - p0))
            let near  = cast #bit(Simd.U16x8, (q1 - p1))
            let pairs = cast #bit(Simd.S16x8, Simd.interleaveLow(edge, near))
            let wide  = (Simd.mulAddPairs(pairs, Weights) + Simd.splat(8_s32)) >> 4
            delta = Simd.packSigned(wide, wide)
        }
        else
        {
            delta = (Simd.splat(9_s16) * (q0 - p0) - Simd.splat(3_s16) * (q1 - p1) + Simd.splat(8_s16)) >> 4
        }

        // A line the filter would move too far is left alone, and that is the one decision the
        // clause makes per line rather than per segment.
        let active = Math.abs(delta) < Simd.splat(cast(s16, (tc * 10)))
        delta = Math.clamp(delta, zeros - bound, bound)

        storeQuad(line, -crossStep, Simd.select(active, Math.clamp(p0 + delta, zeros, maxima), p0))
        storeQuad(line, 0, Simd.select(active, Math.clamp(q0 - delta, zeros, maxima), q0))

        let half = Simd.splat(cast(s16, (tc >> 1)))
        if filterP
        {
            let move = Math.clamp((((p2 + p0 + Simd.splat(1_s16)) >> 1) - p1 + delta) >> 1, zeros - half, half)
            storeQuad(line, -2 * crossStep, Simd.select(active, Math.clamp(p1 + move, zeros, maxima), p1))
        }

        if filterQ
        {
            let move = Math.clamp((((q2 + q0 + Simd.splat(1_s16)) >> 1) - q1 - delta) >> 1, zeros - half, half)
            storeQuad(line, crossStep, Simd.select(active, Math.clamp(q1 + move, zeros, maxima), q1))
        }
    }

    // Decides whether one line of an edge takes the wide filter, clause 8.7.2.5.6.
    #[Swag.Inline]
    private mtd const strongFilterDecision(line: [*] const u16, crossStep: s64, dpq, beta, tc, p0, q0: s32)->bool
    {
        if dpq >= (beta >> 2)
        {
            return false
        }

        let p3 = cast(s32, line[-4 * crossStep])
        let q3 = cast(s32, line[3 * crossStep])
        if Math.abs(p3 - p0) + Math.abs(q0 - q3) >= (beta >> 3)
        {
            return false
        }

        return Math.abs(p0 - q0) < ((5 * tc + 1) >> 1)
    }

    // Filters the rows of one vertical chroma edge, clause 8.7.2.5.5.
    private mtd filterChromaEdgeVertical(x, y, averageQp: s32, component: u32, slice: *const SliceDeblock)
    {
        if slice.disabled
        {
            return
        }

        let sps      = unwrap .activeSps
        let frame    = unwrap .current
        let bitDepth = sps.bitDepthChroma
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))

        let tc = chromaDeblockTc(sps, slice, averageQp, component, bitDepth)
        if not tc
        {
            return
        }

        let plane  = component == 1 ? frame.chromaB.storage() : frame.chromaR.storage()
        let stride = cast(s64, frame.strideChroma)
        let cx     = x / cast(s32, sps.subWidthC)
        let cy     = y / cast(s32, sps.subHeightC)

        let origin = plane + cast(u64, (cy + cast(s32, FramePadding))) * frame.strideChroma + cast(u64, (cx + cast(s32, FramePadding)))
        if bitDepth > 12
        {
            filterDeepChromaEdge(origin, stride, 1, 4 / sps.subHeightC, tc, maximum)
            return
        }

        filterChromaVerticalPair(origin, stride, tc, maximum)
        if sps.subHeightC == 1
        {
            filterChromaVerticalPair(origin + 2 * frame.strideChroma, stride, tc, maximum)
        }
    }

    // Filters the columns of one horizontal chroma edge.
    private mtd filterChromaEdgeHorizontal(x, y, averageQp: s32, component: u32, slice: *const SliceDeblock)
    {
        if slice.disabled
        {
            return
        }

        let sps      = unwrap .activeSps
        let frame    = unwrap .current
        let bitDepth = sps.bitDepthChroma
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))

        let tc = chromaDeblockTc(sps, slice, averageQp, component, bitDepth)
        if not tc
        {
            return
        }

        let plane  = component == 1 ? frame.chromaB.storage() : frame.chromaR.storage()
        let stride = cast(s64, frame.strideChroma)
        let cx     = x / cast(s32, sps.subWidthC)
        let cy     = y / cast(s32, sps.subHeightC)

        let origin = plane + cast(u64, (cy + cast(s32, FramePadding))) * frame.strideChroma + cast(u64, (cx + cast(s32, FramePadding)))
        if bitDepth > 12
        {
            filterDeepChromaEdge(origin, 1, stride, 4 / sps.subWidthC, tc, maximum)
            return
        }

        filterChromaPair(origin, stride, tc, maximum)
        if sps.subWidthC == 1
        {
            filterChromaPair(origin + 2, stride, tc, maximum)
        }
    }
}
