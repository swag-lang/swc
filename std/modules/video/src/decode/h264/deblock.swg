#global namespace H264
#global internal

//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns normative in-loop edge filtering.
//

using Core, Core.Math

// The deblocking filter, section 8.7, for progressive frames: every macroblock filters its
// vertical edges left to right, then its horizontal edges top to bottom, in place, in raster
// macroblock order.

private const DeblockLanes = 8_u32

private struct DeblockContext
{
    decoder:     *Decoder
    rowProgress: [*] u32
    nextRow:     u32     // The first row no lane has claimed yet.
}

// Filters the whole decoded picture.
func deblockPicture(dec: *Decoder)
{
    let sps       = unwrap dec.sps
    let laneCount = Math.min(Swag.workerCount(), DeblockLanes, cast(u32, sps.mbHeight))
    if laneCount <= 1
    {
        for mbY in sps.mbHeight
        {
            for mbX in sps.mbWidth
            {
                deblockMb(dec, mbX, mbY)
            }
        }

        return
    }

    // A macroblock touches samples owned by its left and top neighbors. Rows therefore form a
    // wavefront: row Y may filter X once row Y-1 has completed X+1. The extra macroblock of
    // lead matters because the previous row's next vertical boundary overlaps the horizontal
    // edge being filtered here.
    //
    // Lanes claim rows in order rather than owning a fixed share of them. A lane then only ever
    // waits on a row some running lane has already claimed, so the picture completes whether
    // the lanes run together or one after another. `parallel for` promises neither: a cold loop
    // runs one lane alone on the caller before starting the others, so a lane that owned every
    // eighth row waited forever on a row belonging to a lane that had not started.
    var rowProgress: Array!{u32}
    rowProgress.resize(cast(u64, sps.mbHeight))
    var context = DeblockContext{dec, rowProgress.storage(), 0}
    parallel for |ref context| _ in cast(u64, laneCount)
    {
        let state  = ref context
        let width  = state.decoder.sps!.mbWidth
        let height = cast(u32, state.decoder.sps.mbHeight)
        for
        {
            let row = Atomic.add(ref state.nextRow, 1)
            if row >= height
            {
                break
            }

            let mbY = cast(s32, row)
            for mbX in width
            {
                if mbY > 0
                {
                    // The row above is normally one macroblock ahead, so this waits a few
                    // hundred cycles and the spin is what it should be. A wait far longer than
                    // that means the lane holding the answer has no core of its own, and
                    // spinning is what keeps it from getting one, so hand this one over.
                    let required = cast(u32, Math.min(mbX + 2, width))
                    var spins    = 0_u32
                    while Atomic.get(state.rowProgress + cast(u64, mbY) - 1) < required
                    {
                        spins += 1
                        if spins == 4096
                        {
                            Threading.Thread.yield()
                            spins = 0
                        }
                    }
                }

                deblockMb(state.decoder, mbX, mbY)
                Atomic.exchange(state.rowProgress + cast(u64, mbY), cast(u32, mbX) + 1)
            }
        }
    }
}

// Boundary strengths of one macroblock edge, one per 4-sample segment.
struct EdgeStrength
{
    bs: [4] u32
}

// The motion of one 4x4 block on both lists as the eight 16-bit lanes the strength test
// compares: list 0's vector, its reference record, and a spare lane, then the same for list 1.
// A grid block is exactly two `BlockMotion` records, whose third lane carries the reference
// index in its low byte and the reference identity in its high one.
//
// A P-skip never published its 4x4 grid, so its lanes come from the compact macroblock job.
// `mbIndex` addresses the macroblock the block belongs to: every caller walks a macroblock and
// its left or top neighbor, so it knows that address without dividing the block index back.
#[Swag.Inline]
private func deblockMotion(dec: *Decoder, mbIndex, blockIndex: u64)->Simd.S16x8
{
    if deblockMotionFromJob(dec, mbIndex)
    {
        return deblockJobMotion(dec, mbIndex)
    }

    return deblockGridMotion(cast([*] const u64, dec.motionL0.storage()), cast([*] const u64, dec.motionL1.storage()), blockIndex & dec.motionContextMask)
}

// Reports whether a macroblock's motion lives in its compact job rather than in the grid.
#[Swag.Inline]
private func deblockMotionFromJob(dec: *Decoder, mbIndex: u64)->bool
{
    let info = ref dec.mbInfo[mbIndex]
    return info.skipped and not info.direct
}

// The lanes every block of a P-skip carries, as its bookkeeping published them.
#[Swag.Inline]
private func deblockJobMotion(dec: *Decoder, mbIndex: u64)->Simd.S16x8 => dec.skipMotion[mbIndex]

// The lanes of one block published in the grid, whose two lists `grid0` and `grid1` hold one
// `BlockMotion` record per block.
#[Swag.Inline]
func deblockGridMotion(grid0, grid1: [*] const u64, blockIndex: u64)->Simd.S16x8
{
    return cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.splat(grid0[blockIndex]), Simd.splat(grid1[blockIndex])))
}

// Reports whether two blocks reference the same picture on each list and every vector pair
// differs by less than one full sample, section 8.7.2.1.
//
// Only the identity byte of each reference record takes part, and a difference `d` is within
// three exactly when `d + 3`, read unsigned, is at most six: one saturating subtraction leaves
// zero in every lane that passes.
#[Swag.Inline]
private func deblockMotionMatches(p, q: Simd.S16x8)->bool
{
    const Compared = cast(Simd.U16x8, [0xFFFF_u16, 0xFFFF, 0xFF00, 0, 0xFFFF, 0xFFFF, 0xFF00, 0])
    let difference = (cast #bit(Simd.U16x8, q) & Compared) - (cast #bit(Simd.U16x8, p) & Compared) + 3
    return Simd.allTrue(Simd.subSaturating(difference, Simd.splat(6_u16)) == Simd.splat(0_u16))
}

// Computes the strength of one 4x4 block edge between blocks `p` and `q`, section 8.7.2.1.
private func edgeStrength(dec: *Decoder, pMbIndex, pIndex, qMbIndex, qIndex: u64, mbEdge, pIntra, qIntra, pCoded, qCoded: bool)->u32
{
    if pIntra or qIntra
    {
        return mbEdge ? 4_u32 : 3_u32
    }

    if pCoded or qCoded
    {
        return 2
    }

    // The same references with close vectors on each list, or each list's reference found on
    // the other list with close vectors, which in lanes is `q` with its two halves swapped.
    let p = deblockMotion(dec, pMbIndex, pIndex)
    let q = deblockMotion(dec, qMbIndex, qIndex)
    if deblockMotionMatches(p, q)
    {
        return 0
    }

    let swapped = cast #bit(Simd.S16x8, Simd.permute(cast #bit(Simd.U64x2, q), cast(Simd.U64x2, [1_u64, 0])))
    return deblockMotionMatches(p, swapped) ? 0_u32 : 1_u32
}

// Computes the four segment strengths of one edge, section 8.7.2.1: `pFirst` and `qFirst` are
// the blocks of the first segment on each side and `step` walks to the next segment. Returns
// whether any segment is filtered.
//
// The macroblock-level answers - an intra side, where the motion of each side is read - are
// taken once for the edge rather than once per segment. Each segment then decides without a
// branch, as FFmpeg's strength loop does: both motion comparisons run whether or not a coded
// flag makes them moot, and the flags pick between the answers, because which segments carry
// coefficients follows the picture and no predictor learns it.
private func edgeStrengths(dec: *Decoder, pMbIndex, qMbIndex, pFirst, qFirst, step: u64, mbEdge, pIntra, qIntra: bool, strengths: *EdgeStrength)->bool
{
    if pIntra or qIntra
    {
        let bs = mbEdge ? 4_u32 : 3_u32
        strengths.bs = [bs, bs, bs, bs]
        return true
    }

    let coded    = dec.codedLuma.storage()
    let grid0    = cast([*] const u64, dec.motionL0.storage())
    let grid1    = cast([*] const u64, dec.motionL1.storage())
    let pFromJob = deblockMotionFromJob(dec, pMbIndex)
    let qFromJob = deblockMotionFromJob(dec, qMbIndex)
    let pJob     = pFromJob ? deblockJobMotion(dec, pMbIndex) : Simd.splat(0_s16)
    let qJob     = qFromJob ? deblockJobMotion(dec, qMbIndex) : Simd.splat(0_s16)
    var filtered = 0_u32
    for segment in 4_u64
    {
        let pIndex  = (pFirst + segment * step) & dec.motionContextMask
        let qIndex  = (qFirst + segment * step) & dec.motionContextMask
        let p       = pFromJob ? pJob : deblockGridMotion(grid0, grid1, pIndex)
        let q       = qFromJob ? qJob : deblockGridMotion(grid0, grid1, qIndex)
        let swapped = cast #bit(Simd.S16x8, Simd.permute(cast #bit(Simd.U64x2, q), cast(Simd.U64x2, [1_u64, 0])))
        let moved   = deblockMotionDiffers(p, q) & deblockMotionDiffers(p, swapped)
        let bs      = (coded[pIndex] | coded[qIndex]) != 0 ? 2_u32 : moved
        strengths.bs[segment] = bs
        filtered |= bs
    }

    return filtered != 0
}

// Computes the four segment strengths of an inner edge whose two sides share one motion
// region: a segment is filtered only where one of its two blocks carries coefficients. Returns
// whether any segment is filtered.
#[Swag.Inline]
private func codedEdgeStrengths(dec: *Decoder, pFirst, qFirst, step: u64, strengths: *EdgeStrength)->bool
{
    let coded    = dec.codedLuma.storage()
    var filtered = 0_u32
    for segment in 4_u64
    {
        let pIndex = (pFirst + segment * step) & dec.motionContextMask
        let qIndex = (qFirst + segment * step) & dec.motionContextMask
        let bs     = (coded[pIndex] | coded[qIndex]) != 0 ? 2_u32 : 0_u32
        strengths.bs[segment] = bs
        filtered |= bs
    }

    return filtered != 0
}

// One when the motion of two blocks does not match as [[deblockMotionMatches]] reads it, zero
// when it does, as a value rather than a branch.
#[Swag.Inline]
func deblockMotionDiffers(p, q: Simd.S16x8)->u32
{
    const Compared = cast(Simd.U16x8, [0xFFFF_u16, 0xFFFF, 0xFF00, 0, 0xFFFF, 0xFFFF, 0xFF00, 0])
    let difference = (cast #bit(Simd.U16x8, q) & Compared) - (cast #bit(Simd.U16x8, p) & Compared) + 3
    let within     = Simd.subSaturating(difference, Simd.splat(6_u16)) == Simd.splat(0_u16)
    return Simd.allTrue(within) ? 0_u32 : 1_u32
}

// All ones for the strengths the normal filter applies, 1 to 3, as the bytes a strength indexes.
const WeakStrengths = cast(Simd.U8x16, [0_u8, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

// The four strengths of an edge as byte shuffle indices, each repeated over the `repeat`
// lanes its segment covers: a strength is at most four, so it indexes the first five bytes of
// a table row and one shuffle turns the row into per-lane values.
#[Swag.Inline]
private func weakStrengthLanes(strengths: *const EdgeStrength, repeat: u64)->Simd.U8x16
{
    const ByFour = cast(Simd.U8x16, [0_u8, 0, 0, 0, 4, 4, 4, 4, 8, 8, 8, 8, 12, 12, 12, 12])
    const ByTwo  = cast(Simd.U8x16, [0_u8, 0, 4, 4, 8, 8, 12, 12, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    return Simd.shuffle(Simd.load(cast([*] const u8, strengths)), repeat == 4 ? ByFour : ByTwo)
}

// Filters one complete macroblock row, in the raster order the specification defines.
func deblockRow(dec: *Decoder, mbY: s32)
{
    for mbX in dec.sps!.mbWidth
    {
        deblockMb(dec, mbX, mbY)
    }
}

// Filters every edge of one macroblock.
func deblockMb(dec: *Decoder, mbX, mbY: s32)
{
    if dec.sps!.bitDepth > 8
    {
        deblockSamplesMb!{u16}(dec, mbX, mbY)
    }
    else
    {
        deblockSamplesMb!{u8}(dec, mbX, mbY)
    }
}

// Quantizers of deeper samples start below zero and are kept above it with this offset, which the
// tables of the filter do not count.
#[Swag.Inline]
func deblockQpOffset!{T}(dec: *Decoder)->s32 => T == u8 ? 0_s32 : dec.sps!.qpOffset()

private func deblockSamplesMb!{T}(dec: *Decoder, mbX, mbY: s32)
{
    let sps     = unwrap dec.sps
    let frame   = unwrap dec.current
    let mbIndex = cast(u64, (mbY * sps.mbWidth + mbX))
    let info    = ref dec.mbInfo[mbIndex]
    if info.deblockIdc == 1
    {
        return
    }

    // Below index 16 either threshold is zero and no edge is filtered. When the quantizers of
    // this macroblock and of the neighbours its outer edges average with keep every edge of both
    // planes there, the strengths are not worth deriving, which is FFmpeg's `qp_thresh` test.
    // The chroma quantizer only grows with the luma one, so the largest luma one bounds both.
    var maxQp = cast(s32, info.qp)
    if mbX > 0
    {
        maxQp = Math.max(maxQp, cast(s32, dec.mbInfo[mbIndex - 1].qp))
    }

    if mbY > 0
    {
        maxQp = Math.max(maxQp, cast(s32, dec.mbInfo[mbIndex - cast(u64, sps.mbWidth)].qp))
    }

    let is422            = sps.is422()
    let bitDepth         = sps.bitDepth
    let alphaOffset      = cast(s32, info.alphaOffset) - deblockQpOffset!{T}(dec)
    let betaOffset       = cast(s32, info.betaOffset) - deblockQpOffset!{T}(dec)
    let distinctChromaQp = dec.pps!.chromaQpOffset[0] != dec.pps.chromaQpOffset[1]
    let thresholdOffset  = Math.min(alphaOffset, betaOffset)
    if maxQp + thresholdOffset < 16 and
       chromaQpAtLevel!{T}(dec, maxQp) + thresholdOffset < 16 and
       (not distinctChromaQp or chromaQpAtLevel!{T}(dec, maxQp, plane: 1) + thresholdOffset < 16)
    {
        return
    }

    let qIntra = info.filtersAsIntra()
    if qIntra and sps.chromaArrayType == 1 and not distinctChromaQp
    {
        deblockIntra420!{T}(dec, frame, info, mbIndex, mbX, mbY)
        return
    }

    let gw = sps.mbWidth * 4

    // Vertical edges: luma columns 0, 4, 8, 12.
    for edge in 4_s32
    {
        var leftUniform = false
        if edge == 0
        {
            if mbX == 0
            {
                continue
            }

            let leftInfo = ref dec.mbInfo[cast(u64, (mbY * sps.mbWidth + mbX - 1))]
            if info.deblockIdc == 2 and leftInfo.sliceId != info.sliceId
            {
                continue
            }

            leftUniform = leftInfo.uniform
        }
        else if info.transform8x8 and (edge & 1) != 0
        {
            continue
        }
        else if info.uniform
        {
            // Every inner edge of a uniform macroblock has strength zero.
            continue
        }

        var strengths: EdgeStrength
        var hasAny = false
        if edge == 0 and info.uniform and leftUniform
        {
            // One motion on each side: the whole edge carries one strength.
            let qIndex = cast(u64, (mbY * 4 * gw + mbX * 4))
            let bs     = edgeStrength(dec, mbIndex - 1, qIndex - 1, mbIndex, qIndex, true, false, false, false, false)
            if bs == 0
            {
                continue
            }

            strengths.bs = [bs, bs, bs, bs]
            hasAny       = true
        }
        else
        {
            let qFirst   = cast(u64, (mbY * 4 * gw + mbX * 4 + edge))
            let pMbIndex = edge == 0 ? mbIndex - 1 : mbIndex
            let pIntra   = edge == 0 ? dec.mbInfo[pMbIndex].filtersAsIntra() : qIntra
            if edge != 0 and info.innerMotion <= (edge & 1)
            {
                hasAny = codedEdgeStrengths(dec, qFirst - 1, qFirst, cast(u64, gw), ref strengths)
            }
            else
            {
                hasAny = edgeStrengths(dec, pMbIndex, mbIndex, qFirst - 1, qFirst, cast(u64, gw), edge == 0, pIntra, qIntra, ref strengths)
            }
        }

        if not hasAny
        {
            continue
        }

        // Average QP of the two sides.
        var qpP = cast(s32, info.qp)
        if edge == 0
        {
            qpP = cast(s32, dec.mbInfo[cast(u64, (mbY * sps.mbWidth + mbX - 1))].qp)
        }

        let qpAvg  = (qpP + cast(s32, info.qp) + 1) >> 1
        let indexA = Math.clamp(qpAvg + alphaOffset, 0, 51)
        let indexB = Math.clamp(qpAvg + betaOffset, 0, 51)
        let alpha  = cast(s32, DeblockAlpha[cast(u64, indexA)])
        let beta   = cast(s32, DeblockBeta[cast(u64, indexB)])

        // Each plane opens on its own thresholds. The chroma quantizer offsets can put the
        // colour planes above the level where the filter starts while luma is still below it,
        // so luma declining an edge does not answer for them.
        if alpha != 0 and beta != 0
        {
            let pix = frame.lumaAt!{T}(mbX * 16 + edge * 4, mbY * 16)
            filterLumaEdge!{T, true}(pix, frame.strideLuma, ref strengths, indexA, alpha, beta, bitDepth)
        }

        // A 4:4:4 colour plane carries the same edges as luma and is filtered as luma is, with
        // the strengths of the luma edge and the quantizer of the plane.
        if sps.chromaArrayType == 0
        {
            continue
        }

        if sps.is444()
        {
            if distinctChromaQp
            {
                filterChromaEdgeByPlane!{T, true, 3}(dec, frame, info, ref strengths, mbX * 16 + edge * 4, mbY * 16, qpP)
                continue
            }

            let qpcQ    = chromaQpAt!{T}(dec, mbX, mbY)
            let qpcP    = edge == 0 ? chromaQpAt!{T}(dec, mbX - 1, mbY) : qpcQ
            let qpcAvg  = (qpcP + qpcQ + 1) >> 1
            let cIndexA = Math.clamp(qpcAvg + alphaOffset, 0, 51)
            let cIndexB = Math.clamp(qpcAvg + betaOffset, 0, 51)
            let cAlpha  = cast(s32, DeblockAlpha[cast(u64, cIndexA)])
            let cBeta   = cast(s32, DeblockBeta[cast(u64, cIndexB)])
            if cAlpha != 0 and cBeta != 0
            {
                for plane in 2_u32
                {
                    filterLumaEdge!{T, true}(frame.chromaAt!{T}(plane, mbX * 16 + edge * 4, mbY * 16), frame.strideChroma, ref strengths, cIndexA, cAlpha, cBeta, bitDepth)
                }
            }

            continue
        }

        // The matching chroma edges sit at chroma columns 0 and 4.
        if edge == 0 or edge == 2
        {
            if is422
            {
                filterChromaEdgeByPlane!{T, true, 2}(dec, frame, info, ref strengths, mbX * 8 + edge * 2, mbY * 16, qpP)
                continue
            }

            if distinctChromaQp
            {
                filterChromaEdgeByPlane!{T, true, 1}(dec, frame, info, ref strengths, mbX * 8 + edge * 2, mbY * 8, qpP)
                continue
            }

            let qpcQ    = chromaQpAt!{T}(dec, mbX, mbY)
            let qpcP    = edge == 0 ? chromaQpAt!{T}(dec, mbX - 1, mbY) : qpcQ
            let qpcAvg  = (qpcP + qpcQ + 1) >> 1
            let cIndexA = Math.clamp(qpcAvg + alphaOffset, 0, 51)
            let cIndexB = Math.clamp(qpcAvg + betaOffset, 0, 51)
            let cAlpha  = cast(s32, DeblockAlpha[cast(u64, cIndexA)])
            let cBeta   = cast(s32, DeblockBeta[cast(u64, cIndexB)])
            if cAlpha != 0 and cBeta != 0
            {
                for plane in 2_u32
                {
                    let pix = frame.chromaAt!{T}(plane, mbX * 8 + edge * 2, mbY * 8)
                    filterChromaEdge!{T, true}(pix, frame.strideChroma, ref strengths, cIndexA, cAlpha, cBeta, bitDepth)
                }
            }
        }
    }

    // Horizontal edges: luma rows 0, 4, 8, 12.
    for edge in 4_s32
    {
        var topUniform = false
        if edge == 0
        {
            if mbY == 0
            {
                continue
            }

            let topInfo = ref dec.mbInfo[cast(u64, ((mbY - 1) * sps.mbWidth + mbX))]
            if info.deblockIdc == 2 and topInfo.sliceId != info.sliceId
            {
                continue
            }

            topUniform = topInfo.uniform
        }
        else if info.uniform
        {
            continue
        }

        let filterLuma = not info.transform8x8 or (edge & 1) == 0
        if not filterLuma and not is422
        {
            continue
        }

        var strengths: EdgeStrength
        var hasAny = false
        if edge == 0 and info.uniform and topUniform
        {
            let qIndex = cast(u64, (mbY * 4 * gw + mbX * 4))
            let bs     = edgeStrength(dec, mbIndex - cast(u64, sps.mbWidth), qIndex - cast(u64, gw), mbIndex, qIndex, true, false, false, false, false)
            if bs == 0
            {
                continue
            }

            strengths.bs = [bs, bs, bs, bs]
            hasAny       = true
        }
        else
        {
            let qFirst   = cast(u64, ((mbY * 4 + edge) * gw + mbX * 4))
            let pMbIndex = edge == 0 ? mbIndex - cast(u64, sps.mbWidth) : mbIndex
            let pIntra   = edge == 0 ? dec.mbInfo[pMbIndex].filtersAsIntra() : qIntra
            if edge != 0 and info.innerMotion <= (edge & 1)
            {
                hasAny = codedEdgeStrengths(dec, qFirst - cast(u64, gw), qFirst, 1, ref strengths)
            }
            else
            {
                hasAny = edgeStrengths(dec, pMbIndex, mbIndex, qFirst - cast(u64, gw), qFirst, 1, edge == 0, pIntra, qIntra, ref strengths)
            }
        }

        if not hasAny
        {
            continue
        }

        var qpP = cast(s32, info.qp)
        if edge == 0
        {
            qpP = cast(s32, dec.mbInfo[cast(u64, ((mbY - 1) * sps.mbWidth + mbX))].qp)
        }

        let qpAvg  = (qpP + cast(s32, info.qp) + 1) >> 1
        let indexA = Math.clamp(qpAvg + alphaOffset, 0, 51)
        let indexB = Math.clamp(qpAvg + betaOffset, 0, 51)
        let alpha  = cast(s32, DeblockAlpha[cast(u64, indexA)])
        let beta   = cast(s32, DeblockBeta[cast(u64, indexB)])

        // Each plane opens on its own thresholds. The chroma quantizer offsets can put the
        // colour planes above the level where the filter starts while luma is still below it,
        // so luma declining an edge does not answer for them.
        if filterLuma and alpha != 0 and beta != 0
        {
            let pix = frame.lumaAt!{T}(mbX * 16, mbY * 16 + edge * 4)
            filterLumaEdge!{T, false}(pix, frame.strideLuma, ref strengths, indexA, alpha, beta, bitDepth)
        }

        if sps.chromaArrayType == 0
        {
            continue
        }

        if sps.is444()
        {
            if distinctChromaQp
            {
                filterChromaEdgeByPlane!{T, false, 3}(dec, frame, info, ref strengths, mbX * 16, mbY * 16 + edge * 4, qpP)
                continue
            }

            let qpcQ    = chromaQpAt!{T}(dec, mbX, mbY)
            let qpcP    = edge == 0 ? chromaQpAt!{T}(dec, mbX, mbY - 1) : qpcQ
            let qpcAvg  = (qpcP + qpcQ + 1) >> 1
            let cIndexA = Math.clamp(qpcAvg + alphaOffset, 0, 51)
            let cIndexB = Math.clamp(qpcAvg + betaOffset, 0, 51)
            let cAlpha  = cast(s32, DeblockAlpha[cast(u64, cIndexA)])
            let cBeta   = cast(s32, DeblockBeta[cast(u64, cIndexB)])
            if cAlpha != 0 and cBeta != 0
            {
                for plane in 2_u32
                {
                    let planePix = frame.chromaAt!{T}(plane, mbX * 16, mbY * 16 + edge * 4)
                    filterLumaEdge!{T, false}(planePix, frame.strideChroma, ref strengths, cIndexA, cAlpha, cBeta, bitDepth)
                }
            }

            continue
        }

        if is422
        {
            filterChromaEdgeByPlane!{T, false, 2}(dec, frame, info, ref strengths, mbX * 8, mbY * 16 + edge * 4, qpP)
            continue
        }

        if edge == 0 or edge == 2
        {
            if distinctChromaQp
            {
                filterChromaEdgeByPlane!{T, false, 1}(dec, frame, info, ref strengths, mbX * 8, mbY * 8 + edge * 2, qpP)
                continue
            }

            let qpcQ    = chromaQpAt!{T}(dec, mbX, mbY)
            let qpcP    = edge == 0 ? chromaQpAt!{T}(dec, mbX, mbY - 1) : qpcQ
            let qpcAvg  = (qpcP + qpcQ + 1) >> 1
            let cIndexA = Math.clamp(qpcAvg + alphaOffset, 0, 51)
            let cIndexB = Math.clamp(qpcAvg + betaOffset, 0, 51)
            let cAlpha  = cast(s32, DeblockAlpha[cast(u64, cIndexA)])
            let cBeta   = cast(s32, DeblockBeta[cast(u64, cIndexB)])
            if cAlpha != 0 and cBeta != 0
            {
                for plane in 2_u32
                {
                    let pix = frame.chromaAt!{T}(plane, mbX * 8, mbY * 8 + edge * 2)
                    filterChromaEdge!{T, false}(pix, frame.strideChroma, ref strengths, cIndexA, cAlpha, cBeta, bitDepth)
                }
            }
        }
    }
}

// Filters the sixteen lines of an edge of a full-size plane.
#[Swag.Inline]
func filterLumaEdge!{T, Vertical: bool}(pix: [*] T, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32, bitDepth: u32)
{
    #static if T == u16
    {
        filterDeepLuma!{Vertical}(deepLumaEdge!{Vertical}(pix, stride), stride, strengths, indexA, alpha, beta, bitDepth)
    }
    else if Vertical
    {
        filterLumaVertical(pix, stride, strengths, indexA, alpha, beta)
    }
    else
    {
        if strengths.bs[0] < 4 and
           strengths.bs[1] < 4 and
           strengths.bs[2] < 4 and
           strengths.bs[3] < 4
        {
            filterLumaWeakHorizontal(pix, stride, strengths, indexA, alpha, beta)
        }
        else
        {
            filterLumaStrongHorizontal(pix, stride, strengths, indexA, alpha, beta)
        }
    }
}

// Filters the eight lines of an edge of a subsampled colour plane.
#[Swag.Inline]
func filterChromaEdge!{T, Vertical: bool}(pix: [*] T, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32, bitDepth: u32)
{
    #static if T == u16
    {
        filterDeepChroma!{Vertical, 8}(deepChromaEdge!{Vertical, 8}(pix, stride), stride, strengths, indexA, alpha, beta, bitDepth)
    }
    else
    {
        let weak = strengths.bs[0] < 4 and
                   strengths.bs[1] < 4 and
                   strengths.bs[2] < 4 and
                   strengths.bs[3] < 4
        #static if Vertical
        {
            if weak
            {
                filterChromaWeakVertical(pix, stride, strengths, indexA, alpha, beta)
            }
            else
            {
                filterChromaStrongVertical(pix, stride, strengths, indexA, alpha, beta)
            }
        }
        else
        {
            if weak
            {
                filterChromaWeakHorizontal(pix, stride, strengths, indexA, alpha, beta)
            }
            else
            {
                filterChromaStrongHorizontal(pix, stride, strengths, indexA, alpha, beta)
            }
        }
    }
}

struct IntraThreshold
{
    indexA: s32
    alpha:  s32
    beta:   s32
}

// Reads the thresholds of an edge from its average quantizer, without the offset of deeper samples.
#[Swag.Inline]
func intraThreshold(qp: s32, info: *const MbInfo)->IntraThreshold
{
    let indexA = Math.clamp(qp + cast(s32, info.alphaOffset), 0, 51)
    let indexB = Math.clamp(qp + cast(s32, info.betaOffset), 0, 51)
    return {indexA, DeblockAlpha[cast(u64, indexA)], DeblockBeta[cast(u64, indexB)]}
}

// In an intra macroblock the outer edge carries four and each inner edge carries three
// on every segment. Both directions also share the same inner thresholds.
#[Swag.NoInline]
private func deblockIntra420!{T}(dec: *Decoder, frame: *Frame, info: *const MbInfo, mbIndex: u64, mbX, mbY: s32)
{
    let qp     = cast(s32, info.qp)
    let offset = deblockQpOffset!{T}(dec)
    let chroma = chromaQpAtLevel!{T}(dec, qp)
    let innerY = intraThreshold(qp - offset, info)
    let innerC = intraThreshold(chroma - offset, info)
    var left, top: maybe *const MbInfo
    if mbX > 0
    {
        left = ref dec.mbInfo[mbIndex - 1]
    }

    if mbY > 0
    {
        top = ref dec.mbInfo[mbIndex - cast(u64, dec.sps!.mbWidth)]
    }

    filterIntra420Direction!{T, true}(dec, frame, info, left, mbX, mbY, chroma, innerY, innerC)
    filterIntra420Direction!{T, false}(dec, frame, info, top, mbX, mbY, chroma, innerY, innerC)
}

#[Swag.NoInline]
private func filterIntra420Direction!{T, Vertical: bool}(dec: *Decoder, frame: *Frame, info: *const MbInfo, neighbor: maybe *const MbInfo, mbX, mbY, chroma: s32, innerY, innerC: IntraThreshold)
{
    let luma = frame.lumaAt!{T}(mbX * 16, mbY * 16)
    let step = Vertical ? 1_u64 : frame.strideLuma
    if neighbor and (info.deblockIdc != 2 or neighbor.sliceId == info.sliceId)
    {
        let pQp    = cast(s32, neighbor.qp)
        let offset = deblockQpOffset!{T}(dec)
        let outerY = intraThreshold(((pQp + cast(s32, info.qp) + 1) >> 1) - offset, info)
        let outerC = intraThreshold(((chromaQpAtLevel!{T}(dec, pQp) + chroma + 1) >> 1) - offset, info)
        if outerY.alpha != 0 and outerY.beta != 0
        {
            filterIntra420Luma!{T, Vertical, true}(luma, frame.strideLuma, outerY, frame.bitDepth)
        }

        if outerC.alpha != 0 and outerC.beta != 0
        {
            filterIntra420Chroma!{T, Vertical, true}(frame, mbX * 8, mbY * 8, outerC)
        }
    }

    if innerY.alpha != 0 and innerY.beta != 0
    {
        if not info.transform8x8
        {
            filterIntra420Luma!{T, Vertical, false}(luma + 4 * step, frame.strideLuma, innerY, frame.bitDepth)
        }

        filterIntra420Luma!{T, Vertical, false}(luma + 8 * step, frame.strideLuma, innerY, frame.bitDepth)
        if not info.transform8x8
        {
            filterIntra420Luma!{T, Vertical, false}(luma + 12 * step, frame.strideLuma, innerY, frame.bitDepth)
        }
    }

    if innerC.alpha != 0 and innerC.beta != 0
    {
        filterIntra420Chroma!{T, Vertical, false}(frame, mbX * 8 + (Vertical ? 4 : 0), mbY * 8 + (Vertical ? 0 : 4), innerC)
    }
}

#[Swag.Inline]
private func filterIntra420Luma!{T, Vertical: bool, Outer: bool}(pix: [*] T, stride: u64, thresholds: IntraThreshold, bitDepth: u32)
{
    const Strength = Outer ? 4_u32 : 3_u32
    let strengths = EdgeStrength{[Strength, Strength, Strength, Strength]}
    #static if T == u16
    {
        filterDeepLuma!{Vertical}(deepLumaEdge!{Vertical}(pix, stride), stride, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta, bitDepth)
    }
    else if Vertical
    {
        filterLumaVertical(pix, stride, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
    }
    else if Outer
    {
        filterLumaStrongHorizontal(pix, stride, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
    }
    else
    {
        filterLumaWeakHorizontal(pix, stride, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
    }
}

#[Swag.Inline]
private func filterIntra420Chroma!{T, Vertical: bool, Outer: bool}(frame: *Frame, x, y: s32, thresholds: IntraThreshold)
{
    const Strength = Outer ? 4_u32 : 3_u32
    let strengths = EdgeStrength{[Strength, Strength, Strength, Strength]}
    for plane in 2_u32
    {
        let pix = frame.chromaAt!{T}(plane, x, y)
        #static if T == u16
        {
            filterDeepChroma!{Vertical, 8}(deepChromaEdge!{Vertical, 8}(pix, frame.strideChroma), frame.strideChroma, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta, frame.bitDepth)
        }
        else if Vertical and Outer
        {
            filterChromaStrongVertical(pix, frame.strideChroma, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
        }
        else if Vertical
        {
            filterChromaWeakVertical(pix, frame.strideChroma, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
        }
        else if Outer
        {
            filterChromaStrongHorizontal(pix, frame.strideChroma, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
        }
        else
        {
            filterChromaWeakHorizontal(pix, frame.strideChroma, ref strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
        }
    }
}

// Handle distinct Cb and Cr quantizers, including the sixteen-row vertical edge in 4:2:2.
// The full-size chroma planes of a joint 4:4:4 picture use luma's filter kernels.
#[Swag.NoInline]
func filterChromaEdgeByPlane!{T, Vertical: bool, Format: u32}(dec: *Decoder, frame: *Frame, info: *const MbInfo, strengths: *const EdgeStrength, x, y, qpP: s32)
{
    for plane in 2_u32
    {
        let qpChromaP = chromaQpAtLevel!{T}(dec, qpP, plane)
        let qpChromaQ = chromaQpAtLevel!{T}(dec, cast(s32, info.qp), plane)
        let qp        = ((qpChromaP + qpChromaQ + 1) >> 1) - deblockQpOffset!{T}(dec)
        let indexA    = Math.clamp(qp + cast(s32, info.alphaOffset), 0, 51)
        let indexB    = Math.clamp(qp + cast(s32, info.betaOffset), 0, 51)
        let alpha     = cast(s32, DeblockAlpha[cast(u64, indexA)])
        let beta      = cast(s32, DeblockBeta[cast(u64, indexB)])
        if not alpha or not beta
        {
            continue
        }

        let pix    = frame.chromaAt!{T}(plane, x, y)
        let stride = frame.strideChroma
        #static if Format == 3
        {
            filterLumaEdge!{T, Vertical}(pix, stride, strengths, indexA, alpha, beta, frame.bitDepth)
        }
        else if Format == 1 or not Vertical
        {
            filterChromaEdge!{T, Vertical}(pix, stride, strengths, indexA, alpha, beta, frame.bitDepth)
        }
        else if T == u16
        {
            filterDeepChroma!{true, 16}(deepChromaEdge!{true, 16}(pix, stride), stride, strengths, indexA, alpha, beta, frame.bitDepth)
        }
        else
        {
            for segment in 4_u64
            {
                let bs = strengths.bs[segment]
                if bs == 0
                {
                    continue
                }

                for row in 4_u64
                {
                    filterChroma(pix + (segment * 4 + row) * stride, 1, stride, bs, indexA, alpha, beta)
                }
            }
        }
    }
}

// The saturating byte arithmetic this filter is written in.
//
// Every quantity it compares or clips is a distance between two samples, which is a byte, and the
// machine carries the whole vocabulary for bytes: a difference that stops at zero, an average that
// rounds up, and a byte minimum and maximum. Widening to 16-bit lanes to obtain signed arithmetic
// halves the samples a register holds and pays an unpack and a pack around every one of them.

#[Swag.Inline]
private func deblockDistance(a, b: Simd.U8x16)->Simd.U8x16
    => Simd.subSaturating(a, b) | Simd.subSaturating(b, a)

// All ones in each byte whose two samples lie within `limit` of each other.
//
// One of the two saturating differences is zero and the other is the distance between the
// samples, and a third takes the limit off it, leaving zero exactly where the test passes.
#[Swag.Inline]
private func within(a, b, limit: Simd.U8x16)->Simd.U8x16
    => Simd.subSaturating(deblockDistance(a, b), limit) == Simd.splat(0_u8)

// The exact half-sum of two bytes: the rounding average less the bit it rounded away.
#[Swag.Inline]
private func halfSum(a, b: Simd.U8x16)->Simd.U8x16 => Simd.subSaturating(Simd.average(a, b), (a ^ b) & Simd.splat(1_u8))

// The correction one edge applies to its two nearest samples, section 8.7.2.3, carried around a
// bias of 161.
//
// `(((q0 - p0) << 2) + (p1 - q1) + 4) >> 3` is a signed quantity and a byte is not, so the whole
// of it is computed above a bias that keeps it inside one: each rounding average performs one of
// the divisions, each exclusive-or restores the bit an average rounded away, and the caller splits
// the result against the bias into the amount to take off and the amount to put back.
#[Swag.Inline]
private func biasedEdge(p1, p0, q0, q1: Simd.U8x16)->Simd.U8x16
{
    let ones    = Simd.splat(1_u8)
    let allOnes = Simd.splat(0xFF_u8)
    var edge    = Simd.average(q1 ^ allOnes, p1)
    edge = Simd.average(edge, Simd.splat(3_u8))
    edge = Simd.average(edge, (p0 ^ q0) & ones)
    return Simd.addSaturating(edge, Simd.average(p0 ^ allOnes, q0))
}

// One side's outer sample, section 8.7.2.3: the inner samples pull it, and it moves by at most
// the clip the caller passes, which is zero where this side is not to move at all.
#[Swag.Inline]
private func pullOuter(outer, beyond, middle, clip: Simd.U8x16)->Simd.U8x16
{
    let target = halfSum(beyond, middle)
    return Math.min(Math.max(target, Simd.subSaturating(outer, clip)), Simd.addSaturating(outer, clip))
}

// Filters one complete horizontal weak luma edge. The four strengths apply to four lanes
// each; zero-strength lanes remain unchanged, while strong edges keep the scalar path.
func filterLumaWeakHorizontal(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    let p2 = Simd.load(pix - 3 * stride)
    let p1 = Simd.load(pix - 2 * stride)
    let p0 = Simd.load(pix - stride)
    let q0 = Simd.load(pix)
    let q1 = Simd.load(pix + stride)
    let q2 = Simd.load(pix + 2 * stride)

    // Four samples carry one strength, and a strength of zero or four is not this filter's.
    let lanes     = weakStrengthLanes(strengths, 4)
    let limits    = Simd.shuffle(cast #bit(Simd.U8x16, Simd.splat(DeblockTcRows[cast(u64, indexA)])), lanes)
    let strengthy = Simd.shuffle(WeakStrengths, lanes)

    // The standard states its two thresholds as strict bounds and a byte comparison is inclusive,
    // so both drop by one.
    let ones      = Simd.splat(1_u8)
    let alphaEdge = Simd.splat(cast(u8, (alpha - 1)))
    let betaEdge  = Simd.splat(cast(u8, (beta - 1)))
    let filtering = strengthy & within(p0, q0, alphaEdge) & within(p1, p0, betaEdge) & within(q1, q0, betaEdge)

    // A clip of zero is what leaves a lane alone, so the conditions are folded into the clips
    // rather than selected over at the end.
    let clip     = limits & filtering
    let pullsP   = within(p2, p0, betaEdge) & filtering
    let pullsQ   = within(q2, q0, betaEdge) & filtering
    let clipP1   = clip & pullsP
    let clipQ1   = clip & pullsQ
    let clipEdge = clip + (pullsP & ones) + (pullsQ & ones)

    let edge  = biasedEdge(p1, p0, q0, q1)
    let bias  = Simd.splat(0xA1_u8)
    let below = Math.min(Simd.subSaturating(bias, edge), clipEdge)
    let above = Math.min(Simd.subSaturating(edge, bias), clipEdge)

    let middle = Simd.average(p0, q0)
    Simd.store(pix - 2 * stride, pullOuter(p1, p2, middle, clipP1))
    Simd.store(pix + stride, pullOuter(q1, q2, middle, clipQ1))
    Simd.store(pix - stride, Simd.addSaturating(Simd.subSaturating(p0, below), above))
    Simd.store(pix, Simd.addSaturating(Simd.subSaturating(q0, above), below))
}

// Filters the eight samples of one horizontal weak chroma edge. Each luma strength maps
// to two chroma lanes; strong edges retain their separate scalar formula.
func filterChromaWeakHorizontal(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    let p0    = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix - stride)))
    let q0    = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix)))
    let p1    = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix - 2 * stride)))
    let q1    = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix + stride)))
    let delta = chromaWeakDelta(p1, p0, q0, q1, strengths, indexA, alpha, beta)
    let zeros = Simd.splat(0_s16)
    Simd.storeLow8(pix - stride, Simd.packUnsigned(p0 + delta, zeros))
    Simd.storeLow8(pix, Simd.packUnsigned(q0 - delta, zeros))
}

// The amount the weak chroma filter adds to p0 and takes from q0 on eight lines of an edge,
// zero on the lines it leaves alone, section 8.7.2.3.
#[Swag.Inline]
private func chromaWeakDelta(p1, p0, q0, q1: Simd.S16x8, strengths: *const EdgeStrength, indexA, alpha, beta: s32)->Simd.S16x8
{
    // Two samples carry one strength. A lane the strength leaves unfiltered is masked off
    // below, so its clip may be anything; a filtered one clips at tC0 + 1.
    let lanes     = weakStrengthLanes(strengths, 2)
    let limits    = cast #bit(Simd.S16x8, Simd.widenLow(Simd.shuffle(cast #bit(Simd.U8x16, Simd.splat(DeblockTcRows[cast(u64, indexA)])), lanes))) + 1
    let strengthy = cast #bit(Simd.U16x8, Simd.widenLow(cast #bit(Simd.S8x16, Simd.shuffle(WeakStrengths, lanes))))
    let active    = strengthy &
                    (Math.abs(p0 - q0) < Simd.splat(cast(s16, alpha))) &
                    (Math.abs(p1 - p0) < Simd.splat(cast(s16, beta))) &
                    (Math.abs(q1 - q0) < Simd.splat(cast(s16, beta)))
    var delta = (((q0 - p0) << 2) + (p1 - q1) + 4) >> 3
    delta = Math.clamp(delta, -limits, limits)
    return Simd.select(active, delta, Simd.splat(0_s16))
}

// A tree of rounded averages is either exact or one above the weighted result.
// A byte sum preserves the low bits needed to distinguish the two answers.
#[Swag.Inline]
private func correctDeblockAverage!{Shift: u32}(approximate, biasedSum: Simd.U8x16)->Simd.U8x16
{
    // Only the low bit of each byte is read, so a word shift cannot mix its result with a neighbour.
    let parity = cast #bit(Simd.U8x16, cast #bit(Simd.U16x8, biasedSum) >> Shift)
    return approximate - ((approximate ^ parity) & Simd.splat(1_u8))
}

// Filters every strong luma lane of one horizontal edge. Weak lanes are applied first when
// present; the strong mask then leaves them untouched while sharing the same packed rows.
func filterLumaStrongHorizontal(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    let lanes = weakStrengthLanes(strengths, 4)
    if Simd.anyTrue(Simd.shuffle(WeakStrengths, lanes))
    {
        filterLumaWeakHorizontal(pix, stride, strengths, indexA, alpha, beta)
    }

    let p0     = Simd.load(pix - stride)
    let q0     = Simd.load(pix)
    let p1     = Simd.load(pix - 2 * stride)
    let q1     = Simd.load(pix + stride)
    let p2     = Simd.load(pix - 3 * stride)
    let q2     = Simd.load(pix + 2 * stride)
    let p3     = Simd.load(pix - 4 * stride)
    let q3     = Simd.load(pix + 3 * stride)
    let alphas = Simd.splat(cast(u8, alpha))
    let betas  = Simd.splat(cast(u8, beta))
    let shorts = Simd.splat(cast(u8, (alpha >> 2) + 2))
    let zero   = Simd.splat(0_u8)
    let d0     = deblockDistance(p0, q0)
    let strong = (lanes == Simd.splat(4_u8)) & (Simd.subSaturating(alphas, d0) != zero) &
                 (Simd.subSaturating(betas, deblockDistance(p1, p0)) != zero) &
                 (Simd.subSaturating(betas, deblockDistance(q1, q0)) != zero)
    let wide  = strong & (Simd.subSaturating(shorts, d0) != zero)
    let wideP = wide & (Simd.subSaturating(betas, deblockDistance(p2, p0)) != zero)
    let wideQ = wide & (Simd.subSaturating(betas, deblockDistance(q2, q0)) != zero)

    let middle     = Simd.average(p0, q0)
    let middleSum  = p0 + q0
    let innerPSum  = p2 + p1 + middleSum
    let innerQSum  = q2 + q1 + middleSum
    let filteredP1 = correctDeblockAverage!{2}(Simd.average(Simd.average(p2, p1), middle), innerPSum + 2_u8)
    let filteredQ1 = correctDeblockAverage!{2}(Simd.average(Simd.average(q2, q1), middle), innerQSum + 2_u8)

    // The outer pair can be halved first. Its parity cannot change the final division by eight.
    let outerP0  = halfSum(p2, q1)
    let outerQ0  = halfSum(q2, p1)
    let wideP0   = correctDeblockAverage!{2}(Simd.average(Simd.average(outerP0, p1), middle), outerP0 + p1 + middleSum + 2_u8)
    let wideQ0   = correctDeblockAverage!{2}(Simd.average(Simd.average(outerQ0, q1), middle), outerQ0 + q1 + middleSum + 2_u8)
    let narrowP0 = Simd.average(p1, halfSum(p0, q1))
    let narrowQ0 = Simd.average(q1, halfSum(q0, p1))

    let outerPSum  = p3 + p2
    let outerQSum  = q3 + q2
    let filteredP2 = correctDeblockAverage!{3}(Simd.average(Simd.average(p3, p2), filteredP1), outerPSum + outerPSum + innerPSum + 4_u8)
    let filteredQ2 = correctDeblockAverage!{3}(Simd.average(Simd.average(q3, q2), filteredQ1), outerQSum + outerQSum + innerQSum + 4_u8)

    Simd.store(pix - 3 * stride, Simd.select(wideP, filteredP2, p2))
    Simd.store(pix - 2 * stride, Simd.select(wideP, filteredP1, p1))
    Simd.store(pix - stride, Simd.select(strong, Simd.select(wideP, wideP0, narrowP0), p0))
    Simd.store(pix, Simd.select(strong, Simd.select(wideQ, wideQ0, narrowQ0), q0))
    Simd.store(pix + stride, Simd.select(wideQ, filteredQ1, q1))
    Simd.store(pix + 2 * stride, Simd.select(wideQ, filteredQ2, q2))
}

// Filters every strong chroma lane of one horizontal edge, preserving zero and weak lanes.
func filterChromaStrongHorizontal(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    let bs0 = cast(s16, strengths.bs[0])
    let bs1 = cast(s16, strengths.bs[1])
    let bs2 = cast(s16, strengths.bs[2])
    let bs3 = cast(s16, strengths.bs[3])
    if (0 < bs0 and bs0 < 4) or (0 < bs1 and bs1 < 4) or (0 < bs2 and bs2 < 4) or (0 < bs3 and bs3 < 4)
    {
        filterChromaWeakHorizontal(pix, stride, strengths, indexA, alpha, beta)
    }

    let p0         = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix - stride)))
    let q0         = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix)))
    let p1         = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix - 2 * stride)))
    let q1         = cast #bit(Simd.S16x8, Simd.widenLow(Simd.load(pix + stride)))
    let strengths8 = cast(Simd.S16x8, [bs0, bs0, bs1, bs1, bs2, bs2, bs3, bs3])
    let active     = (strengths8 == Simd.splat(4_s16)) &
                     (Math.abs(p0 - q0) < Simd.splat(cast(s16, alpha))) &
                     (Math.abs(p1 - p0) < Simd.splat(cast(s16, beta))) &
                     (Math.abs(q1 - q0) < Simd.splat(cast(s16, beta)))
    let newP0 = Simd.select(active, (2 * p1 + p0 + q1 + 2) >> 2, p0)
    let newQ0 = Simd.select(active, (2 * q1 + q0 + p1 + 2) >> 2, q0)
    let zeros = Simd.splat(0_s16)
    Simd.storeLow8(pix - stride, Simd.packUnsigned(newP0, zeros))
    Simd.storeLow8(pix, Simd.packUnsigned(newQ0, zeros))
}

// Stores the four 32-bit lanes of `columns` to four consecutive lines: lane `i` lands at
// `dst + i * stride`. This is the write-back of a transposed edge, four lines per vector.
#[Swag.Inline]
private func storeLines4(dst: [*] u8, stride: u64, columns: Simd.U32x4)
{
    storeRows4(columns, dst[0 until 3 * stride + 4], 0, stride, 2 * stride, 3 * stride)
}

// Filters one complete vertical luma edge: the sixteen lines crossing the edge are
// transposed through a tile so that every sample position p3..q3 becomes one sixteen-lane
// row, the horizontal kernel filters that tile in place, and its changed rows are transposed
// back into the lines. `pix` sits on the first q sample of the first line.
func filterLumaVertical(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    const TileStride = 16_u64
    var tile: [8 * TileStride] u8

    // Line k holds p3 p2 p1 p0 q0 q1 q2 q3 in its low eight bytes; the loads read eight more
    // bytes of the same line, which the padding of every plane keeps inside the row.
    let r0  = Simd.load(pix - 4)
    let r1  = Simd.load(pix - 4 + stride)
    let r2  = Simd.load(pix - 4 + 2 * stride)
    let r3  = Simd.load(pix - 4 + 3 * stride)
    let r4  = Simd.load(pix - 4 + 4 * stride)
    let r5  = Simd.load(pix - 4 + 5 * stride)
    let r6  = Simd.load(pix - 4 + 6 * stride)
    let r7  = Simd.load(pix - 4 + 7 * stride)
    let r8  = Simd.load(pix - 4 + 8 * stride)
    let r9  = Simd.load(pix - 4 + 9 * stride)
    let r10 = Simd.load(pix - 4 + 10 * stride)
    let r11 = Simd.load(pix - 4 + 11 * stride)
    let r12 = Simd.load(pix - 4 + 12 * stride)
    let r13 = Simd.load(pix - 4 + 13 * stride)
    let r14 = Simd.load(pix - 4 + 14 * stride)
    let r15 = Simd.load(pix - 4 + 15 * stride)

    // Bytes pair the lines, words group four, dwords eight, qwords all sixteen; each level
    // keeps p3..p0 in the low half of the interleave and q0..q3 in the high half.
    let a0 = cast #bit(Simd.U16x8, Simd.interleaveLow(r0, r1))
    let a1 = cast #bit(Simd.U16x8, Simd.interleaveLow(r2, r3))
    let a2 = cast #bit(Simd.U16x8, Simd.interleaveLow(r4, r5))
    let a3 = cast #bit(Simd.U16x8, Simd.interleaveLow(r6, r7))
    let a4 = cast #bit(Simd.U16x8, Simd.interleaveLow(r8, r9))
    let a5 = cast #bit(Simd.U16x8, Simd.interleaveLow(r10, r11))
    let a6 = cast #bit(Simd.U16x8, Simd.interleaveLow(r12, r13))
    let a7 = cast #bit(Simd.U16x8, Simd.interleaveLow(r14, r15))

    let b0 = cast #bit(Simd.U32x4, Simd.interleaveLow(a0, a1))
    let b1 = cast #bit(Simd.U32x4, Simd.interleaveHigh(a0, a1))
    let b2 = cast #bit(Simd.U32x4, Simd.interleaveLow(a2, a3))
    let b3 = cast #bit(Simd.U32x4, Simd.interleaveHigh(a2, a3))
    let b4 = cast #bit(Simd.U32x4, Simd.interleaveLow(a4, a5))
    let b5 = cast #bit(Simd.U32x4, Simd.interleaveHigh(a4, a5))
    let b6 = cast #bit(Simd.U32x4, Simd.interleaveLow(a6, a7))
    let b7 = cast #bit(Simd.U32x4, Simd.interleaveHigh(a6, a7))

    let c0 = cast #bit(Simd.U64x2, Simd.interleaveLow(b0, b2))
    let c1 = cast #bit(Simd.U64x2, Simd.interleaveHigh(b0, b2))
    let c2 = cast #bit(Simd.U64x2, Simd.interleaveLow(b4, b6))
    let c3 = cast #bit(Simd.U64x2, Simd.interleaveHigh(b4, b6))
    let c4 = cast #bit(Simd.U64x2, Simd.interleaveLow(b1, b3))
    let c5 = cast #bit(Simd.U64x2, Simd.interleaveHigh(b1, b3))
    let c6 = cast #bit(Simd.U64x2, Simd.interleaveLow(b5, b7))
    let c7 = cast #bit(Simd.U64x2, Simd.interleaveHigh(b5, b7))

    let rows = tile.buffer
    Simd.store(rows, cast #bit(Simd.U8x16, Simd.interleaveLow(c0, c2)))
    Simd.store(rows + TileStride, cast #bit(Simd.U8x16, Simd.interleaveHigh(c0, c2)))
    Simd.store(rows + 2 * TileStride, cast #bit(Simd.U8x16, Simd.interleaveLow(c1, c3)))
    Simd.store(rows + 3 * TileStride, cast #bit(Simd.U8x16, Simd.interleaveHigh(c1, c3)))
    Simd.store(rows + 4 * TileStride, cast #bit(Simd.U8x16, Simd.interleaveLow(c4, c6)))
    Simd.store(rows + 5 * TileStride, cast #bit(Simd.U8x16, Simd.interleaveHigh(c4, c6)))
    Simd.store(rows + 6 * TileStride, cast #bit(Simd.U8x16, Simd.interleaveLow(c5, c7)))
    Simd.store(rows + 7 * TileStride, cast #bit(Simd.U8x16, Simd.interleaveHigh(c5, c7)))

    let hasStrong = strengths.bs[0] == 4 or strengths.bs[1] == 4 or strengths.bs[2] == 4 or strengths.bs[3] == 4
    if not hasStrong
    {
        filterLumaWeakHorizontal(rows + 4 * TileStride, TileStride, strengths, indexA, alpha, beta)

        // Weak filtering changes p1 p0 q0 q1, which fit one dword per line.
        let p1 = Simd.load(rows + 2 * TileStride)
        let p0 = Simd.load(rows + 3 * TileStride)
        let q0 = Simd.load(rows + 4 * TileStride)
        let q1 = Simd.load(rows + 5 * TileStride)
        let x0 = cast #bit(Simd.U16x8, Simd.interleaveLow(p1, p0))
        let x1 = cast #bit(Simd.U16x8, Simd.interleaveHigh(p1, p0))
        let y0 = cast #bit(Simd.U16x8, Simd.interleaveLow(q0, q1))
        let y1 = cast #bit(Simd.U16x8, Simd.interleaveHigh(q0, q1))
        storeLines4(pix - 2, stride, cast #bit(Simd.U32x4, Simd.interleaveLow(x0, y0)))
        storeLines4(pix - 2 + 4 * stride, stride, cast #bit(Simd.U32x4, Simd.interleaveHigh(x0, y0)))
        storeLines4(pix - 2 + 8 * stride, stride, cast #bit(Simd.U32x4, Simd.interleaveLow(x1, y1)))
        storeLines4(pix - 2 + 12 * stride, stride, cast #bit(Simd.U32x4, Simd.interleaveHigh(x1, y1)))
        return
    }

    filterLumaStrongHorizontal(rows + 4 * TileStride, TileStride, strengths, indexA, alpha, beta)

    // Strong filtering can change p2..q2. The first four samples form one dword per line;
    // the remaining q1/q2 pair is extracted through a compact temporary row.
    let p2 = Simd.load(rows + TileStride)
    let p1 = Simd.load(rows + 2 * TileStride)
    let p0 = Simd.load(rows + 3 * TileStride)
    let q0 = Simd.load(rows + 4 * TileStride)
    let q1 = Simd.load(rows + 5 * TileStride)
    let q2 = Simd.load(rows + 6 * TileStride)
    let x0 = cast #bit(Simd.U16x8, Simd.interleaveLow(p2, p1))
    let x1 = cast #bit(Simd.U16x8, Simd.interleaveHigh(p2, p1))
    let y0 = cast #bit(Simd.U16x8, Simd.interleaveLow(p0, q0))
    let y1 = cast #bit(Simd.U16x8, Simd.interleaveHigh(p0, q0))
    storeLines4(pix - 3, stride, cast #bit(Simd.U32x4, Simd.interleaveLow(x0, y0)))
    storeLines4(pix - 3 + 4 * stride, stride, cast #bit(Simd.U32x4, Simd.interleaveHigh(x0, y0)))
    storeLines4(pix - 3 + 8 * stride, stride, cast #bit(Simd.U32x4, Simd.interleaveLow(x1, y1)))
    storeLines4(pix - 3 + 12 * stride, stride, cast #bit(Simd.U32x4, Simd.interleaveHigh(x1, y1)))

    var pairs: [16] u16
    Simd.store(cast([*] u8, pairs.buffer), Simd.interleaveLow(q1, q2))
    Simd.store(cast([*] u8, pairs.buffer) + 16, Simd.interleaveHigh(q1, q2))
    for line in 16_u64
    {
        cast([*] u16, (pix + 1 + line * stride))[0] = pairs[line]
    }
}

// The four sample positions around one vertical chroma edge, over eight lines.
private struct ChromaColumns
{
    p1, p0, q0, q1: Simd.S16x8
}

// Reads eight lines of p1 p0 q0 q1 and transposes them into four registers, one per sample
// position, as FFmpeg's TRANSPOSE_8x4B does. Nothing goes through memory on the way.
#[Swag.Inline]
private func loadChromaColumns(pix: [*] const u8, stride: u64)->ChromaColumns
{
    let r0 = Simd.load(pix - 2)
    let r1 = Simd.load(pix - 2 + stride)
    let r2 = Simd.load(pix - 2 + 2 * stride)
    let r3 = Simd.load(pix - 2 + 3 * stride)
    let r4 = Simd.load(pix - 2 + 4 * stride)
    let r5 = Simd.load(pix - 2 + 5 * stride)
    let r6 = Simd.load(pix - 2 + 6 * stride)
    let r7 = Simd.load(pix - 2 + 7 * stride)

    let a0 = cast #bit(Simd.U16x8, Simd.interleaveLow(r0, r1))
    let a1 = cast #bit(Simd.U16x8, Simd.interleaveLow(r2, r3))
    let a2 = cast #bit(Simd.U16x8, Simd.interleaveLow(r4, r5))
    let a3 = cast #bit(Simd.U16x8, Simd.interleaveLow(r6, r7))
    let b0 = cast #bit(Simd.U32x4, Simd.interleaveLow(a0, a1))
    let b1 = cast #bit(Simd.U32x4, Simd.interleaveLow(a2, a3))

    // c0 carries p1 then p0 in its two halves, c1 carries q0 then q1; the kernels read eight
    // lanes from the low half of each tile row, so each half lands in a row of its own.
    let c0 = cast #bit(Simd.U64x2, Simd.interleaveLow(b0, b1))
    let c1 = cast #bit(Simd.U64x2, Simd.interleaveHigh(b0, b1))
    return {cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, c0))),
            cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.interleaveHigh(c0, c0)))),
            cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, c1))),
            cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.interleaveHigh(c1, c1))))}
}

// Writes back p0 and q0, the only positions a chroma filter changes, as one word per line.
#[Swag.Inline]
private func storeChromaColumns(pix: [*] u8, stride: u64, p0, q0: Simd.S16x8)
{
    let packed = cast #bit(Simd.U64x2, Simd.packUnsigned(p0, q0))
    let words  = cast #bit(Simd.U64x2, Simd.interleaveLow(cast #bit(Simd.U8x16, packed), cast #bit(Simd.U8x16, Simd.interleaveHigh(packed, packed))))
    let low    = words[0]
    let high   = words[1]
    cast([*] u16, (pix - 1))[0] = cast #wrap(u16, low)
    cast([*] u16, (pix - 1 + stride))[0]     = cast #wrap(u16, (low >> 16))
    cast([*] u16, (pix - 1 + 2 * stride))[0] = cast #wrap(u16, (low >> 32))
    cast([*] u16, (pix - 1 + 3 * stride))[0] = cast #wrap(u16, (low >> 48))
    cast([*] u16, (pix - 1 + 4 * stride))[0] = cast #wrap(u16, high)
    cast([*] u16, (pix - 1 + 5 * stride))[0] = cast #wrap(u16, (high >> 16))
    cast([*] u16, (pix - 1 + 6 * stride))[0] = cast #wrap(u16, (high >> 32))
    cast([*] u16, (pix - 1 + 7 * stride))[0] = cast #wrap(u16, (high >> 48))
}

// Filters one complete vertical weak chroma edge.
func filterChromaWeakVertical(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    let edge  = loadChromaColumns(pix, stride)
    let delta = chromaWeakDelta(edge.p1, edge.p0, edge.q0, edge.q1, strengths, indexA, alpha, beta)
    storeChromaColumns(pix, stride, edge.p0 + delta, edge.q0 - delta)
}

// Filters one vertical chroma edge that carries an intra strength. It stays a call, as its
// horizontal twin is, so the edge loop of [[deblockMb]] does not carry the inlined line filter
// and the values it keeps live.
#[Swag.NoInline]
func filterChromaStrongVertical(pix: [*] u8, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32)
{
    // The class of a macroblock decides for its whole edge, so every segment is strong unless
    // several macroblocks share it.
    if strengths.bs[0] == 4 and
       strengths.bs[1] == 4 and
       strengths.bs[2] == 4 and
       strengths.bs[3] == 4
    {
        let edge   = loadChromaColumns(pix, stride)
        let active = (Math.abs(edge.p0 - edge.q0) < Simd.splat(cast(s16, alpha))) &
                     (Math.abs(edge.p1 - edge.p0) < Simd.splat(cast(s16, beta))) &
                     (Math.abs(edge.q1 - edge.q0) < Simd.splat(cast(s16, beta)))
        let newP0 = Simd.select(active, (2 * edge.p1 + edge.p0 + edge.q1 + 2) >> 2, edge.p0)
        let newQ0 = Simd.select(active, (2 * edge.q1 + edge.q0 + edge.p1 + 2) >> 2, edge.q0)
        storeChromaColumns(pix, stride, newP0, newQ0)
        return
    }

    var line = pix
    for segment in 4_u64
    {
        let bs = strengths.bs[segment]
        if bs == 0
        {
            line += 2 * stride
            continue
        }

        for _ in 2
        {
            filterChroma(line, 1, stride, bs, indexA, alpha, beta)
            line += stride
        }
    }
}

// Returns the chroma QP for a macroblock when both planes use the same offset.
private func chromaQpAt!{T}(dec: *Decoder, mbX, mbY: s32)->s32
{
    return chromaQpAtLevel!{T}(dec, cast(s32, dec.mbInfo[cast(u64, (mbY * dec.sps!.mbWidth + mbX))].qp))
}

// Maps a luma QP through the selected chroma plane's PPS offset.
#[Swag.Inline]
func chromaQpAtLevel!{T}(dec: *Decoder, qp: s32, plane = 0_u32)->s32
{
    #static if T == u8
    {
        return cast(s32, ChromaQp[cast(u64, Math.clamp(qp + dec.pps!.chromaQpOffset[plane], 0, 51))])
    }
    else
    {
        return chromaQpFor(qp + dec.pps!.chromaQpOffset[plane], dec.sps!.qpOffset())
    }
}

// Maps the quantizer of luma, moved by the offset of a chroma plane, to the one of that plane,
// section 8.5.8. `qpOffset` is what both are above their nominal values.
#[Swag.Inline]
func chromaQpFor(qp, qpOffset: s32)->s32
{
    let index = Math.clamp(qp, 0, 51 + qpOffset)
    if qpOffset != 0 and index < qpOffset
    {
        return index
    }

    return cast(s32, ChromaQp[cast(u64, index - qpOffset)]) + qpOffset
}

// Filters one luma line across an edge; `pix` sits on the first q sample, `step` walks
// across the edge and `lineStride` along it.
#[Swag.Inline]
func filterLuma(pix: [*] u8, step, lineStride: u64, bs: u32, indexA, alpha, beta: s32)
{
    discard lineStride
    let p0 = cast(s32, (pix - step)[0])
    let q0 = cast(s32, pix[0])
    let p1 = cast(s32, (pix - 2 * step)[0])
    let q1 = cast(s32, (pix + step)[0])

    // The three sample conditions of 8.7.2.2 fold into one sign test.
    if ((alpha - 1 - Math.abs(p0 - q0)) | (beta - 1 - Math.abs(p1 - p0)) | (beta - 1 - Math.abs(q1 - q0))) < 0
    {
        return
    }

    // `-1` when the side condition holds, `0` otherwise, so the count rides on a subtraction.
    let p2     = cast(s32, (pix - 3 * step)[0])
    let q2     = cast(s32, (pix + 2 * step)[0])
    let apMask = (Math.abs(p2 - p0) - beta) >> 31
    let aqMask = (Math.abs(q2 - q0) - beta) >> 31

    if bs < 4
    {
        let tc0 = cast(s32, DeblockTc0[cast(u64, indexA) * 3 + cast(u64, (bs - 1))])
        let tc  = tc0 - apMask - aqMask

        let delta = Math.clamp((((q0 - p0) << 2) + (p1 - q1) + 4) >> 3, -tc, tc)
        (pix - step)[0] = clampPixel(p0 + delta)
        pix[0] = clampPixel(q0 - delta)

        if apMask != 0
        {
            let adjust = Math.clamp((p2 + ((p0 + q0 + 1) >> 1) - 2 * p1) >> 1, -tc0, tc0)
            (pix - 2 * step)[0] = cast(u8, (p1 + adjust))
        }

        if aqMask != 0
        {
            let adjust = Math.clamp((q2 + ((p0 + q0 + 1) >> 1) - 2 * q1) >> 1, -tc0, tc0)
            (pix + step)[0] = cast(u8, (q1 + adjust))
        }

        return
    }

    // Strong filtering.
    let shortGap = Math.abs(p0 - q0) < (alpha >> 2) + 2
    if shortGap and apMask != 0
    {
        let p3 = cast(s32, (pix - 4 * step)[0])
        (pix - step)[0]     = cast(u8, ((p2 + 2 * p1 + 2 * p0 + 2 * q0 + q1 + 4) >> 3))
        (pix - 2 * step)[0] = cast(u8, ((p2 + p1 + p0 + q0 + 2) >> 2))
        (pix - 3 * step)[0] = cast(u8, ((2 * p3 + 3 * p2 + p1 + p0 + q0 + 4) >> 3))
    }
    else
    {
        (pix - step)[0] = cast(u8, ((2 * p1 + p0 + q1 + 2) >> 2))
    }

    if shortGap and aqMask != 0
    {
        let q3 = cast(s32, (pix + 3 * step)[0])
        pix[0] = cast(u8, ((q2 + 2 * q1 + 2 * q0 + 2 * p0 + p1 + 4) >> 3))
        (pix + step)[0]     = cast(u8, ((q2 + q1 + q0 + p0 + 2) >> 2))
        (pix + 2 * step)[0] = cast(u8, ((2 * q3 + 3 * q2 + q1 + q0 + p0 + 4) >> 3))
    }
    else
    {
        pix[0] = cast(u8, ((2 * q1 + q0 + p1 + 2) >> 2))
    }
}

// Filters one chroma line across an edge.
#[Swag.Inline]
func filterChroma(pix: [*] u8, step, _: u64, bs: u32, indexA, alpha, beta: s32)
{
    let p0 = cast(s32, (pix - step)[0])
    let q0 = cast(s32, pix[0])
    let p1 = cast(s32, (pix - 2 * step)[0])
    let q1 = cast(s32, (pix + step)[0])
    if ((alpha - 1 - Math.abs(p0 - q0)) | (beta - 1 - Math.abs(p1 - p0)) | (beta - 1 - Math.abs(q1 - q0))) < 0
    {
        return
    }

    if bs < 4
    {
        let tc    = cast(s32, DeblockTc0[cast(u64, indexA) * 3 + cast(u64, (bs - 1))]) + 1
        let delta = Math.clamp((((q0 - p0) << 2) + (p1 - q1) + 4) >> 3, -tc, tc)
        (pix - step)[0] = clampPixel(p0 + delta)
        pix[0] = clampPixel(q0 - delta)
        return
    }

    (pix - step)[0] = cast(u8, ((2 * p1 + p0 + q1 + 2) >> 2))
    pix[0] = cast(u8, ((2 * q1 + q0 + p1 + 2) >> 2))
}
