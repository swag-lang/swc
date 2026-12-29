#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Supported: The fields and adaptive frames of interlaced streams, in the formats the progressive decoder reads.
//! Not supported: The formats listed in `h264.swg`.
//! Role: This file owns the in-loop edge filtering of interlaced streams.
//
#global namespace H264
#global internal

using Core, Core.Math

// Section 8.7 for the pictures of an interlaced stream. The edges between two macroblocks of one
// kind go through the filters of progressive frames, on the rows of the field when the
// macroblocks belong to one. Three things differ. Motion counts vertical distances in rows of
// the frame, so half of the usual difference already separates two field blocks. The horizontal
// edges of a field never take the strongest filter. And an edge between a field macroblock and a
// frame macroblock always filters, with neighbors that change along the edge.

// The strengths of a left edge between two kinds of macroblocks, one for each luma row of the
// macroblock it belongs to, with the quantizer of the macroblock on the other side.
private struct MixedEdge
{
    bs: [16] u32
    qp: [16] s32
}

// Filters the whole current picture: a field, or a frame of an interlaced stream.
func deblockInterlacedPicture(dec: *Decoder)
{
    if dec.sps!.bitDepth > 8
    {
        deblockInterlacedSamples!{u16}(dec)
    }
    else
    {
        deblockInterlacedSamples!{u8}(dec)
    }
}

private func deblockInterlacedSamples!{T}(dec: *Decoder)
{
    let width = dec.sps!.mbWidth
    for mbY in dec.current!.mbHeight
    {
        if not dec.isAdaptive
        {
            for mbX in width
            {
                deblockPictureMb!{T}(dec, mbX, mbY)
            }
        }
        else if not (mbY & 1)
        {
            for mbX in width
            {
                deblockPairMb!{T}(dec, mbX, mbY >> 1, 0)
                deblockPairMb!{T}(dec, mbX, mbY >> 1, 1)
            }
        }
    }
}

// Filters one macroblock of a picture whose macroblocks are all of one kind.
private func deblockPictureMb!{T}(dec: *Decoder, mbX, mbY: s32)
{
    let index = cast(u64, mbY) * cast(u64, dec.sps!.mbWidth) + cast(u64, mbX)
    let info  = ref dec.mbInfo[index]
    if info.deblockIdc == 1
    {
        return
    }

    let picture = unwrap dec.current
    let isField = picture.structure != StructureFrame
    selectDeblockPps(dec, info.sliceId)
    if mbX > 0 and filtersAcross(info, ref dec.mbInfo[index - 1])
    {
        filterMbEdge!{T, true}(dec, picture, index - 1, index, mbX, mbY, isField, 4)
    }

    filterInnerEdges!{T, true}(dec, picture, index, mbX, mbY, isField)
    if mbY > 0
    {
        let above = index - cast(u64, dec.sps.mbWidth)
        if filtersAcross(info, ref dec.mbInfo[above])
        {
            filterMbEdge!{T, false}(dec, picture, above, index, mbX, mbY, isField, isField ? 3 : 4)
        }
    }

    filterInnerEdges!{T, false}(dec, picture, index, mbX, mbY, isField)
}

// Filters one macroblock of a pair in an adaptive frame.
private func deblockPairMb!{T}(dec: *Decoder, mbX, pairRow: s32, half: u64)
{
    let width = cast(u64, dec.sps!.mbWidth)
    let first = cast(u64, pairRow) * 2 * width + cast(u64, mbX)
    let index = first + half * width
    let info  = ref dec.mbInfo[index]
    if info.deblockIdc == 1
    {
        return
    }

    let frame   = unwrap dec.current
    let isField = info.isField
    let picture = isField ? unwrap frame.fields[half] : frame
    let mbY     = isField ? pairRow : pairRow * 2 + cast(s32, half)
    selectDeblockPps(dec, info.sliceId)
    if mbX > 0 and filtersAcross(info, ref dec.mbInfo[first - 1])
    {
        if dec.mbInfo[first - 1].isField == isField
        {
            filterMbEdge!{T, true}(dec, picture, index - 1, index, mbX, mbY, isField, 4)
        }
        else
        {
            filterMixedLeft!{T}(dec, picture, first, half, mbX, mbY)
        }
    }

    filterInnerEdges!{T, true}(dec, picture, index, mbX, mbY, isField)

    if not isField and half == 1
    {
        filterMbEdge!{T, false}(dec, frame, first, index, mbX, mbY, false, 4)
    }
    else if pairRow > 0
    {
        let above = first - width * 2
        if filtersAcross(info, ref dec.mbInfo[above])
        {
            let aboveIsField = dec.mbInfo[above].isField
            if aboveIsField and not isField
            {
                filterTopByField!{T}(dec, frame, above, index, mbX, mbY)
            }
            else if isField and not aboveIsField
            {
                // Every other row up from this field lies in the lower macroblock of the pair.
                filterMixedTop!{T}(dec, picture, above + width, index, mbX, mbY)
            }
            else if isField
            {
                filterMbEdge!{T, false}(dec, picture, above + half * width, index, mbX, mbY, true, 3)
            }
            else
            {
                filterMbEdge!{T, false}(dec, picture, above + width, index, mbX, mbY, false, 4)
            }
        }
    }

    filterInnerEdges!{T, false}(dec, picture, index, mbX, mbY, isField)
}

// Reports whether the edge between two decoded macroblocks filters.
#[Swag.Inline]
private func filtersAcross(info, neighbor: *const MbInfo)->bool => info.deblockIdc != 2 or neighbor.sliceId == info.sliceId

// Filters the outer edge between two macroblocks of one kind.
private func filterMbEdge!{T, Vertical: bool}(dec: *Decoder, picture: *Frame, pMb, qMb: u64, mbX, mbY: s32, isField: bool, intraStrength: u32)
{
    var strengths: EdgeStrength
    let pIntra = dec.mbInfo[pMb].filtersAsIntra()
    let qIntra = dec.mbInfo[qMb].filtersAsIntra()
    if pIntra or qIntra
    {
        strengths.bs = [intraStrength, intraStrength, intraStrength, intraStrength]
    }
    else if not interlacedStrengths(dec, pMb * 16 + (Vertical ? 3 : 12), qMb * 16, Vertical ? 4 : 1, isField, ref strengths)
    {
        return
    }

    filterPlaneEdges!{T, Vertical}(dec, picture, ref dec.mbInfo[qMb], ref strengths, mbX, mbY, 0, dec.mbInfo[pMb].qp)
}

// Filters the three inner edges of one direction.
private func filterInnerEdges!{T, Vertical: bool}(dec: *Decoder, picture: *Frame, mbIndex: u64, mbX, mbY: s32, isField: bool)
{
    let info = ref dec.mbInfo[mbIndex]
    if info.uniform
    {
        return
    }

    let step = Vertical ? 1_u64 : 4_u64
    for edge in 1_u64 to 3
    {
        // The halved rows of a 4:2:2 chroma plane keep their edges inside an 8x8 transform.
        if info.transform8x8 and edge & 1 and (Vertical or not dec.sps!.is422())
        {
            continue
        }

        var strengths: EdgeStrength
        if info.filtersAsIntra()
        {
            strengths.bs = [3, 3, 3, 3]
        }
        else
        {
            let first = mbIndex * 16 + edge * step
            if not interlacedStrengths(dec, first - step, first, Vertical ? 4 : 1, isField, ref strengths)
            {
                continue
            }
        }

        filterPlaneEdges!{T, Vertical}(dec, picture, info, ref strengths, mbX, mbY, cast(s32, edge), info.qp)
    }
}

// Computes the strengths of an edge without an intra side between blocks of one kind, section
// 8.7.2.1. Returns whether any segment is filtered.
private func interlacedStrengths(dec: *Decoder, pFirst, qFirst, step: u64, isField: bool, strengths: *EdgeStrength)->bool
{
    let coded    = dec.codedLuma.toSlice()
    let grid0    = dec.motionL0.toSlice()
    let grid1    = dec.motionL1.toSlice()
    var filtered = 0_u32
    for segment in 4_u64
    {
        let pIndex = pFirst + segment * step
        let qIndex = qFirst + segment * step
        var bs     = 2_u32
        if not (coded[pIndex] | coded[qIndex])
        {
            let p       = deblockGridMotion(grid0, grid1, pIndex)
            let q       = deblockGridMotion(grid0, grid1, qIndex)
            let swapped = cast #bit(Simd.S16x8, Simd.permute(cast #bit(Simd.U64x2, q), cast(Simd.U64x2, [1_u64, 0])))
            if isField
            {
                bs = fieldMotionDiffers(p, q) & fieldMotionDiffers(p, swapped)
            }
            else
            {
                bs = deblockMotionDiffers(p, q) & deblockMotionDiffers(p, swapped)
            }
        }

        strengths.bs[segment] = bs
        filtered |= bs
    }

    return filtered != 0
}

// [[deblockMotionDiffers]] for two field blocks, whose vertical vectors may differ by one quarter
// of a sample at most.
#[Swag.Inline]
private func fieldMotionDiffers(p, q: Simd.S16x8)->u32
{
    const Compared = cast(Simd.U16x8, [0xFFFF_u16, 0xFFFF, 0xFF00, 0, 0xFFFF, 0xFFFF, 0xFF00, 0])
    const Slack    = cast(Simd.U16x8, [3_u16, 1, 3, 3, 3, 1, 3, 3])
    let difference = (cast #bit(Simd.U16x8, q) & Compared) - (cast #bit(Simd.U16x8, p) & Compared) + Slack
    let within     = Simd.subSaturating(difference, Slack + Slack) == Simd.splat(0_u16)
    return Simd.allTrue(within) ? 0_u32 : 1_u32
}

// Filters one edge of a macroblock in every plane that has it. `edge` counts luma blocks.
private func filterPlaneEdges!{T, Vertical: bool}(dec: *Decoder, picture: *Frame, info: *const MbInfo, strengths: *const EdgeStrength, mbX, mbY, edge: s32, pQp: u8)
{
    let sps  = unwrap dec.sps
    let qpP  = cast(s32, pQp)
    let left = Vertical ? edge * 4 : 0
    let top  = Vertical ? 0_s32 : edge * 4
    if not (info.transform8x8 and edge & 1)
    {
        let thresholds = intraThreshold(((qpP + cast(s32, info.qp) + 1) >> 1) - deblockQpOffset!{T}(dec), info)
        if thresholds.alpha != 0 and thresholds.beta != 0
        {
            let pix    = picture.planeEdge!{T, Vertical}(0, mbX * 16 + left, mbY * 16 + top, 4, 16)
            let stride = picture.strideLuma
            #static if T == u16
            {
                filterDeepLuma!{Vertical}(pix, stride, strengths, thresholds.indexA, thresholds.alpha, thresholds.beta, picture.bitDepth)
            }
            else if Vertical
            {
                filterLumaVertical(pix, stride, strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
            }
            else
            {
                if strengths.bs[0] < 4
                {
                    filterLumaWeakHorizontal(pix, stride, strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
                }
                else
                {
                    filterLumaStrongHorizontal(pix, stride, strengths, thresholds.indexA, thresholds.alpha, thresholds.beta)
                }
            }
        }
    }

    switch sps.chromaArrayType
    {
    case 0:
        break

    case 3:
        filterChromaEdgeByPlane!{T, Vertical, 3}(dec, picture, info, strengths, mbX * 16 + left, mbY * 16 + top, qpP)

    case 2:
        if not Vertical or not (edge & 1)
        {
            filterChromaEdgeByPlane!{T, Vertical, 2}(dec, picture, info, strengths, mbX * 8 + left / 2, mbY * 16 + top, qpP)
        }

    default:
        if not (edge & 1)
        {
            filterChromaEdgeByPlane!{T, Vertical, 1}(dec, picture, info, strengths, mbX * 8 + left / 2, mbY * 8 + top / 2, qpP)
        }
    }
}

// Returns the strength between two blocks of different kinds.
#[Swag.Inline]
private func mixedStrength(dec: *Decoder, pMb, qMb, pBlock, qBlock: u64, intraStrength: u32)->u32
{
    if dec.mbInfo[pMb].filtersAsIntra() or dec.mbInfo[qMb].filtersAsIntra()
    {
        return intraStrength
    }

    return dec.codedLuma[pMb * 16 + pBlock] | dec.codedLuma[qMb * 16 + qBlock] ? 2_u32 : 1_u32
}

// Filters the left edge of a macroblock beside a pair of the other kind. The rows on both sides
// are the same rows of the frame; only the macroblock they belong to on the left changes.
private func filterMixedLeft!{T}(dec: *Decoder, picture: *Frame, first, half: u64, mbX, mbY: s32)
{
    let sps     = unwrap dec.sps
    let width   = cast(u64, sps.mbWidth)
    let index   = first + half * width
    let info    = ref dec.mbInfo[index]
    let isField = info.isField
    var edge: MixedEdge
    for row in 16_s32
    {
        let place = locatePairRow(not isField, isField ? row * 2 + cast(s32, half) : row + cast(s32, half) * 16, 16)
        let left  = first - 1 + place.half * width
        let line  = cast(u64, row)
        edge.bs[line] = mixedStrength(dec, left, index, cast(u64, place.y >> 2) * 4 + 3, (line >> 2) * 4, 4)
        edge.qp[line] = dec.mbInfo[left].qp
    }

    for plane in sps.chromaArrayType == 0 ? 1_u32 : 3_u32
    {
        let isLumaLike = plane == 0 or sps.is444()
        let rows       = isLumaLike ? 16_s32 : 4 * sps.chromaBlockRows()
        let stride     = picture.planeStride(plane)
        let qpQ        = planeQp!{T}(dec, info.qp, plane)
        // Each line is filtered across, from four samples before the edge.
        let samples    = picture.planeEdge!{T, true}(plane, mbX * (isLumaLike ? 16 : 8), mbY * rows, 4, cast(u64, rows))
        var at = 0_u64
        for row in rows
        {
            // Two chroma rows of a frame macroblock lie beside the two fields, as luma rows do.
            var line = cast(u64, row)
            if rows == 8
            {
                line = isField ? line * 2 : (line & ~1_u64) * 2 + (line & 1)
            }

            let thresholds = intraThreshold(((planeQp!{T}(dec, edge.qp[line], plane) + qpQ + 1) >> 1) - deblockQpOffset!{T}(dec), info)
            if thresholds.alpha != 0 and thresholds.beta != 0
            {
                #static if T == u16
                {
                    filterDeepLine(samples[at until at + 8], isLumaLike, edge.bs[line], thresholds.indexA, thresholds.alpha, thresholds.beta, picture.bitDepth)
                }
                else
                {
                    if isLumaLike
                    {
                        filterLuma(samples[at until], 1, stride, edge.bs[line], thresholds.indexA, thresholds.alpha, thresholds.beta)
                    }
                    else
                    {
                        filterChroma(samples[at + 2 until], 1, stride, edge.bs[line], thresholds.indexA, thresholds.alpha, thresholds.beta)
                    }
                }
            }

            at += stride
        }
    }
}

// Filters the top edge of a frame macroblock under a field pair, each field of the pair with
// every other row of the macroblock.
private func filterTopByField!{T}(dec: *Decoder, frame: *Frame, above, index: u64, mbX, mbY: s32)
{
    for parity in 2_u64
    {
        filterMixedTop!{T}(dec, unwrap frame.fields[parity], above + parity * cast(u64, dec.sps!.mbWidth), index, mbX, mbY >> 1)
    }
}

// Filters a top edge between a field and a frame macroblock, over the rows of a field: `mbY`
// counts macroblocks of that field.
private func filterMixedTop!{T}(dec: *Decoder, field: *Frame, pMb, qMb: u64, mbX, mbY: s32)
{
    var strengths: EdgeStrength
    for column in 4_u64
    {
        strengths.bs[column] = mixedStrength(dec, pMb, qMb, 12 + column, column, 3)
    }

    filterPlaneEdges!{T, false}(dec, field, ref dec.mbInfo[qMb], ref strengths, mbX, mbY, 0, dec.mbInfo[pMb].qp)
}

// Returns the quantizer a plane filters with, luma being plane zero.
#[Swag.Inline]
private func planeQp!{T}(dec: *Decoder, qp: s32, plane: u32)->s32 => plane == 0 ? qp : chromaQpAtLevel!{T}(dec, qp, plane - 1)
