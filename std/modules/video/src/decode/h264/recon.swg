//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns prediction/residual combination and macroblock reconstruction.
//
#global namespace H264
#global internal

using Core, Core.Errors

const ReconstructionBands = 32_u32

// Which samples around a macroblock intra prediction can read. The left edge is stated for the
// upper and the lower half, which an adaptive frame can take from two macroblocks.
struct IntraEdges
{
    left:     [2] bool
    top:      bool
    topLeft:  bool
    topRight: bool
}

// The same edges as the bits of `Mb.intraEdges`.
const IntraEdgeLeftUpper = 1_u8
const IntraEdgeLeftLower = 2_u8
const IntraEdgeTop       = 4_u8
const IntraEdgeTopLeft   = 8_u8
const IntraEdgeTopRight  = 16_u8

impl Decoder
{
    // Advances the loop filter and the published row progress after one macroblock row of the
    // current picture has been reconstructed.
    //
    // Intra prediction reads unfiltered neighbors, so the filter has to stay one row behind
    // reconstruction. Filtering row `R` is the last pass that touches row `R - 1`, which is
    // therefore final and can be padded and published as soon as row `R` is filtered.
    mtd completeReconstructedRow(reconstructedRow: s32)
    {
        if reconstructedRow >= 1
        {
            .filterRow(reconstructedRow - 1)
        }
    }

    // Filters one macroblock row and publishes the row above it as final.
    private mtd filterRow(mbRow: s32)
    {
        deblockRow(me, mbRow)
        if mbRow == 0
        {
            return
        }

        let frame = unwrap .current
        frame.extendRowEdges(mbRow - 1)
        frame.publishProgress(mbRow)
    }

    // Filters and publishes what the row-by-row pipeline still owes once the last macroblock
    // row of the picture has been reconstructed.
    mtd completeInlinePicture()
    {
        let last  = cast(s32, .sps!.mbHeight) - 1
        let frame = unwrap .current
        .filterRow(last)
        frame.extendRowEdges(last)
        frame.extendBottomEdge()
        frame.publishProgress(frame.progressComplete())
    }

    // Starts every fully parsed row band without making the entropy thread wait for it.
    mtd scheduleParsedRows(parsedRows: u32)
    {
        while .pipelineScheduled < .pipelineBandCount
        {
            let band   = .pipelineScheduled
            let endRow = cast(u32, .sps!.mbHeight) * (band + 1) / .pipelineBandCount
            if parsedRows < endRow
            {
                break
            }

            let firstRow = cast(u32, .sps.mbHeight) * band / .pipelineBandCount
            let decoder  = me
            let first    = firstRow * cast(u32, .sps.mbWidth)
            let last     = endRow * cast(u32, .sps.mbWidth)
            .pipelineGroup.spawn(func|decoder, first, last|() fail { try reconstructBand(decoder, first, last) })
            .pipelineScheduled += 1
        }
    }

    // The parser can fail after earlier bands have already started. Always join the bands before
    // decodeAccessUnit unwinds and its decoder storage can be reused or released. The picture is
    // abandoned on this path, so a band's own error no longer matters.
    mtd waitReconstructionJobs()
    {
        catch .pipelineGroup.join()
    }

    // Returns the slice state that reconstructs a macroblock: its references, weights and target.
    // The field macroblocks of an adaptive frame have one of their own for each parity.
    #[Swag.Inline]
    mtd reconContext(mb: *Mb)->*Slice
    {
        if .isAdaptive and mb.structure != StructureFrame
        {
            return ref .fieldContexts[cast(u64, mb.sliceIndex) * 2 + cast(u64, mb.structure) - 1]
        }

        return ref .pictureSlices[mb.sliceIndex]
    }

    // Reconstructs inter macroblocks in parallel. Entropy parsing has already
    // published every motion and residual context, and inter prediction reads reference
    // pictures only, so partitions write disjoint parts of the current picture. Intra blocks stay
    // in raster order because their prediction reads neighboring samples of this picture.
    mtd reconstructPicture() fail
    {
        let sps     = unwrap .sps
        let mbCount = cast(u32, (sps.mbWidth * .current!.mbHeight))

        if .pipelineBandCount > 0
        {
            try .pipelineGroup.join()
        }
        else
        {
            let decoder = me
            try parallel for |decoder| index in mbCount
            {
                let mb = ref decoder.parsedMbs[index]
                if mb.class == MbClassInter
                {
                    try decoder.reconContext(mb).reconstructMb(mb)
                }
            }
        }

        for index in mbCount
        {
            let mb = ref .parsedMbs[index]
            if mb.class != MbClassInter
            {
                try .reconContext(mb).reconstructMb(mb)
            }
        }
    }
}

impl Slice
{
    // Reconstructs one parsed macroblock into the current picture.
    mtd reconstructMb(mb: *Mb) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        if mb.class == MbClassIPcm
        {
            return
        }

        if .dec!.sps!.bitDepth > 8
        {
            if .usesTransformBypass(mb)
            {
                try .reconstructResidual!{true, u16, s32}(mb)
            }
            else
            {
                try .reconstructResidual!{false, u16, s32}(mb)
            }
        }
        else if .usesTransformBypass(mb)
        {
            try .reconstructResidual!{true, u8, s16}(mb)
        }
        else
        {
            try .reconstructResidual!{false, u8, s16}(mb)
        }
    }

    // `T` is the type of the samples and `C` that of the coefficients.
    private mtd reconstructResidual!{Bypass: bool, T, C}(mb: *Mb) fail
    {
        let dec     = unwrap .dec
        let pps     = unwrap .pps
        let frame   = unwrap .target
        let isIntra = mb.class != MbClassInter
        let is444   = dec.sps!.is444()

        let qpOffset = T == u8 ? 0_s32 : dec.sps.qpOffset()
        let qpCb     = chromaQpFor(mb.qp + pps.chromaQpOffset[0], qpOffset)
        let qpCr     = chromaQpFor(mb.qp + pps.chromaQpOffset[1], qpOffset)

        // A 4:4:4 colour plane is predicted, transformed and reconstructed exactly as luma is,
        // with the same modes and the same motion; only its quantizer differs.
        let planes = dec.sps!.separateColourPlanes ? 1_u32 : is444 ? 3_u32 : 1_u32

        var edges: IntraEdges
        if mb.class == MbClassIntra16x16 or mb.class == MbClassIntra4x4 or mb.class == MbClassIntra8x8
        {
            edges = .intraEdges(mb)
            for plane in planes
            {
                .predictIntraPlane!{Bypass, T, C}(mb, frame, plane, edges)
            }
        }
        else
        {
            try .compensate!{T}(mb, frame)
            #static if T == u8
            {
                if .header.switching.isUsed
                {
                    .requantizeSwitchingMb(mb, frame)
                    return
                }
            }

            if mb.skipped
            {
                return
            }
        }

        // Without a coded luma block there is no residual to add, except the DC levels an intra
        // 16x16 macroblock always carries; the chroma planes have their own pattern.
        if (mb.class == MbClassInter and mb.cbpLuma != 0) or mb.class == MbClassIntra16x16
        {
            #static if Bypass
            {
                for plane in planes
                {
                    .addBypassPlaneResidual!{T, C}(mb, frame, plane)
                }
            }
            else
            {
                for plane in planes
                {
                    var planeQp = qpCr
                    if plane == 0
                    {
                        planeQp = mb.qp
                    }
                    else if plane == 1
                    {
                        planeQp = qpCb
                    }

                    .addPlaneResidual!{T, C}(mb, frame, plane, planeQp)
                }
            }
        }

        if not dec.sps.hasSubsampledChroma()
        {
            return
        }

        // Chroma prediction and residual of a subsampled picture, which has a syntax of its own.
        let is422 = dec.sps.is422()
        if isIntra
        {
            for plane in 2_u32
            {
                if edges.left[0] != edges.left[1]
                {
                    intraPredictChromaSplit!{T}(mb.chromaMode, frame, plane, mb.mbX * 8, mb.mbY * (is422 ? 16 : 8), edges)
                }
                else if is422
                {
                    predictChroma!{T, 16}(mb.chromaMode, intraArea(frame.chromaAt!{T}(plane, mb.mbX * 8, mb.mbY * 16), frame.strideChroma, 8, 16), frame.strideChroma, edges.left[0], edges.top, frame.bitDepth)
                }
                else
                {
                    predictChroma!{T, 8}(mb.chromaMode, intraArea(frame.chromaAt!{T}(plane, mb.mbX * 8, mb.mbY * 8), frame.strideChroma, 8, 8), frame.strideChroma, edges.left[0], edges.top, frame.bitDepth)
                }
            }
        }

        if mb.cbpChroma != 0
        {
            for plane in 2_u32
            {
                #static if Bypass
                {
                    .addBypassChromaResidual!{T, C}(mb, frame, plane)
                }
                else
                {
                    let qp = plane == 0 ? qpCb : qpCr
                    if is422
                    {
                        .addChromaResidual422!{T, C}(mb, frame, plane, qp)
                    }
                    else
                    {
                        .addChromaResidual!{T, C}(mb, frame, plane, qp)
                    }
                }
            }
        }
    }

    // Reports whether a macroblock's samples can serve intra prediction.
    mtd const intraMbAvailable(mbX, mbY: s32)->bool
    {
        if not .mbAvailable(mbX, mbY)
        {
            return false
        }

        if not .pps!.constrainedIntra
        {
            return true
        }

        return .mbInfoAt(mbX, mbY).class != MbClassInter
    }

    // Resolves which samples around a macroblock its intra prediction can read. The parser did it
    // for the macroblocks of an adaptive frame, whose neighbors depend on what they code.
    mtd const intraEdges(mb: *Mb)->IntraEdges
    {
        if .dec!.isAdaptive
        {
            let edges = mb.intraEdges
            return {
                left: [(edges & IntraEdgeLeftUpper) != 0, (edges & IntraEdgeLeftLower) != 0],
                top: (edges & IntraEdgeTop) != 0,
                topLeft: (edges & IntraEdgeTopLeft) != 0,
                topRight: (edges & IntraEdgeTopRight) != 0}
        }

        let hasLeft = .intraMbAvailable(mb.mbX - 1, mb.mbY)
        return {
            left: [hasLeft, hasLeft],
            top: .intraMbAvailable(mb.mbX, mb.mbY - 1),
            topLeft: .intraMbAvailable(mb.mbX - 1, mb.mbY - 1),
            topRight: .intraMbAvailable(mb.mbX + 1, mb.mbY - 1)}
    }

    // Runs the intra prediction of one colour plane, interleaved with the residual for the
    // 4x4 and 8x8 classes whose later blocks predict from earlier reconstructed ones.
    mtd predictIntraPlane!{Bypass: bool, T, C}(mb: *Mb, frame: *Frame, plane: u32, edges: IntraEdges)
    {
        let stride = frame.planeStride(plane)

        if mb.class == MbClassIntra16x16
        {
            predict16x16!{T}(mb.i16Mode, intraArea(frame.planeAt!{T}(plane, mb.mbX * 16, mb.mbY * 16), stride, 16, 16), stride, edges.left[0] and edges.left[1], edges.top, frame.bitDepth)
            return
        }

        let storage = .planeResidual!{C}(mb, plane)
        if mb.class == MbClassIntra8x8
        {
            for quad in 4_s32
            {
                let qx         = quad & 1
                let qy         = quad >> 1
                let dst        = frame.planeAt!{T}(plane, mb.mbX * 16 + qx * 8, mb.mbY * 16 + qy * 8)
                let hasLeft    = qx > 0 ? true : edges.left[qy]
                let hasTop     = qy > 0 ? true : edges.top
                var hasTopLeft = true
                if qx == 0 and qy == 0
                {
                    hasTopLeft = edges.topLeft
                }
                else if qx == 0
                {
                    hasTopLeft = edges.left[0]
                }
                else if qy == 0
                {
                    hasTopLeft = edges.top
                }

                var hasTopRight = false
                if qy == 0
                {
                    hasTopRight = qx == 0 ? edges.top : edges.topRight
                }
                else if qx == 0
                {
                    hasTopRight = true
                }

                let anchor = cast(u64, (qy * 2 * 4 + qx * 2))
                let mode   = cast(u32, mb.intraModes[anchor])
                #static if not Bypass
                {
                    if .isCabac
                    {
                        let block = storage.t8 + cast(u64, quad) * 64
                        reconstructIntra8x8!{T, C}(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, storage.nz[anchor], block[0 until 64], frame.bitDepth)
                        continue
                    }
                }

                #static if Bypass
                {
                    if .dec!.legacy444 and ((mode == IntraVertical and hasTop) or (mode == IntraHorizontal and hasLeft))
                    {
                        copyNeighbors8x8!{T}(mode, dst, stride)
                    }
                    else
                    {
                        predict8x8!{T}(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, frame.bitDepth)
                    }
                }
                else
                {
                    predict8x8!{T}(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, frame.bitDepth)
                }

                // CAVLC codes an 8x8 block as four interleaved 4x4 ones, so the quadrant
                // holds coefficients when any of its four cells counted one.
                if (storage.nz[anchor] |
                    storage.nz[anchor + 1] |
                    storage.nz[anchor + 4] |
                    storage.nz[anchor + 5]) != 0
                {
                    let block = storage.t8 + cast(u64, quad) * 64
                    #static if Bypass
                    {
                        addBypassResidual!{8, 8, 8, false, T, C}(dst, stride, block, mode, null, frame.bitDepth)
                    }
                    else
                    {
                        addBlock8x8!{T, C}(planeBlock(dst, stride, 8, 8), stride, block[0 until 64], frame.bitDepth)
                    }
                }
            }

            return
        }

        // Intra 4x4, in coded block order. Every plane walks that order for itself, so the
        // record of what is already reconstructed restarts with it.
        mb.decodedMask = 0
        for coded in 16_s32
        {
            let raster     = cast(s32, CodedToRaster4[coded])
            let bx         = raster & 3
            let by         = raster >> 2
            let dst        = frame.planeAt!{T}(plane, mb.mbX * 16 + bx * 4, mb.mbY * 16 + by * 4)
            let hasLeft    = bx > 0 ? true : edges.left[by >> 1]
            let hasTop     = by > 0 ? true : edges.top
            var hasTopLeft = true
            if bx == 0 and by == 0
            {
                hasTopLeft = edges.topLeft
            }
            else if bx == 0
            {
                hasTopLeft = edges.left[(by - 1) >> 1]
            }
            else if by == 0
            {
                hasTopLeft = edges.top
            }

            var hasTopRight = false
            if by == 0
            {
                hasTopRight = bx < 3 ? edges.top : edges.topRight
            }
            else if bx < 3
            {
                hasTopRight = ((mb.decodedMask >> cast(u32, ((by - 1) * 4 + bx + 1))) & 1) != 0
            }

            let mode = cast(u32, mb.intraModes[cast(u64, raster)])
            predict4x4!{T}(mode, intraArea(dst, stride, 4, 4), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, frame.bitDepth)

            if storage.nz[cast(u64, raster)] != 0
            {
                #static if Bypass
                {
                    addBypassResidual!{4, 4, 4, false, T, C}(dst, stride, storage.ac + cast(u64, raster) * 16, mode, null, frame.bitDepth)
                }
                else
                {
                    addPlane4x4Residual!{T, C}(storage, raster, dst, stride, frame.bitDepth)
                }
            }

            mb.decodedMask |= 1_u32 << cast(u32, raster)
        }
    }

    private mtd addBypassPlaneResidual!{T, C}(mb: *Mb, frame: *Frame, plane: u32)
    {
        let destination = frame.planeAt!{T}(plane, mb.mbX * 16, mb.mbY * 16)
        let stride      = frame.planeStride(plane)
        let storage     = .planeResidual!{C}(mb, plane)
        if mb.class == MbClassIntra16x16
        {
            let order = .fieldScan ? FieldScan4.buffer : Zigzag4.buffer
            var dc: [16] C
            for scan in 16_u64
            {
                dc[cast(u64, order[scan])] = storage.dc[scan]
            }

            addBypassResidual!{16, 16, 4, true, T, C}(destination, stride, storage.ac, mb.i16Mode, dc.buffer, frame.bitDepth)
            return
        }

        if mb.transform8x8
        {
            for quad in 4_u64 where mb.cbpLuma & (1_u32 << cast(u32, quad))
            {
                let offset = (quad >> 1) * 8 * stride + (quad & 1) * 8
                addBypassResidual!{8, 8, 8, false, T, C}(destination + offset, stride, storage.t8 + quad * 64, IntraDc, null, frame.bitDepth)
            }

            return
        }

        for block in 16_u64 where storage.nz[block]
        {
            let offset = (block >> 2) * 4 * stride + (block & 3) * 4
            addBypassResidual!{4, 4, 4, false, T, C}(destination + offset, stride, storage.ac + block * 16, IntraDc, null, frame.bitDepth)
        }
    }

    private mtd addBypassChromaResidual!{T, C}(mb: *Mb, frame: *Frame, plane: u32)
    {
        var mode = IntraDc
        if mb.class != MbClassInter
        {
            if mb.chromaMode == IntraChromaVertical
            {
                mode = IntraVertical
            }
            else if mb.chromaMode == IntraChromaHorizontal
            {
                mode = IntraHorizontal
            }
        }

        let index = cast(u64, plane)
        if .dec!.sps!.is422()
        {
            let residual = cast(*MbResidual422!{C}, unwrap mb.extraResidual)
            let levels   = residual.dc.buffer + index * 8
            var dc: [8] C
            for scan in 8_u64
            {
                dc[Chroma422DcScan[scan]] = levels[scan]
            }

            addBypassResidual!{8, 16, 4, true, T, C}(frame.chromaAt!{T}(plane, mb.mbX * 8, mb.mbY * 16), frame.strideChroma,
                                                     residual.ac.buffer + index * 128, mode, dc.buffer, frame.bitDepth)
            return
        }

        let residual = mb.coefficients!{C}()
        addBypassResidual!{8, 8, 4, true, T, C}(frame.chromaAt!{T}(plane, mb.mbX * 8, mb.mbY * 8), frame.strideChroma,
                                                residual.chromaAc.buffer + index * 64, mode, residual.chromaDc.buffer + index * 4, frame.bitDepth)
    }

    // Adds the residual of one colour plane of a macroblock whose prediction is already in place.
    mtd addPlaneResidual!{T, C}(mb: *Mb, frame: *Frame, plane: u32, qp: s32)
    {
        let pps     = unwrap .pps
        let stride  = frame.planeStride(plane)
        let storage = .planeResidual!{C}(mb, plane)

        if mb.class == MbClassIntra16x16
        {
            // The DC coefficients travel through their own transform before joining each
            // block's AC residual.
            let order = .fieldScan ? FieldScan4.buffer : Zigzag4.buffer
            var dcBlock: [16] C
            for scan in 16_u64
            {
                dcBlock[cast(u64, order[scan])] = storage.dc[scan]
            }

            transformDc4x4!{C}(dcBlock)

            // The AC levels are already in place, so the DC completes each block. A block with
            // no AC level is flat: its transform is the rounded DC on every sample, and a zero
            // DC leaves the prediction as it is, as FFmpeg's intra 16x16 residual loop skips.
            // An 8x8 quarter whose four blocks are all flat takes one pass.
            let matrix  = cast(u64, plane + cast(u32, .header.colourPlaneId))
            let dcScale = cast(s32, pps.dequant4[matrix, cast(u64, qp), 0])
            for quarter in 4_s32
            {
                let first = (quarter >> 1) * 8 + (quarter & 1) * 2
                if storage.nz[cast(u64, first)] == 0 and
                   storage.nz[cast(u64, first) + 1] == 0 and
                   storage.nz[cast(u64, first) + 4] == 0 and
                   storage.nz[cast(u64, first) + 5] == 0
                {
                    let dc0 = intra16Dc!{C}(dcBlock.buffer, first, dcScale)
                    let dc1 = intra16Dc!{C}(dcBlock.buffer, first + 1, dcScale)
                    let dc2 = intra16Dc!{C}(dcBlock.buffer, first + 4, dcScale)
                    let dc3 = intra16Dc!{C}(dcBlock.buffer, first + 5, dcScale)
                    if dc0 != 0 or dc1 != 0 or dc2 != 0 or dc3 != 0
                    {
                        addFlatQuad!{T}(planeBlock(frame.planeAt!{T}(plane, mb.mbX * 16 + (first & 3) * 4, mb.mbY * 16 + (first >> 2) * 4), stride, 8, 8), stride, dc0, dc1, dc2, dc3, frame.bitDepth)
                    }

                    continue
                }

                for sub in 4_s32
                {
                    let raster      = first + (sub >> 1) * 4 + (sub & 1)
                    let clamped     = intra16Dc!{C}(dcBlock.buffer, raster, dcScale)
                    let destination = frame.planeAt!{T}(plane, mb.mbX * 16 + (raster & 3) * 4, mb.mbY * 16 + (raster >> 2) * 4)
                    if storage.nz[cast(u64, raster)] == 0
                    {
                        if clamped != 0
                        {
                            addFlat4x4!{T}(planeBlock(destination, stride, 4, 4), stride, clamped, frame.bitDepth)
                        }

                        continue
                    }

                    let block = storage.ac + cast(u64, raster) * 16
                    block[0] = cast(C, clamped)
                    addBlock4x4!{T, C}(planeBlock(destination, stride, 4, 4), stride, block[0 until 16], frame.bitDepth)
                }
            }

            return
        }

        if mb.transform8x8
        {
            for quad in 4_s32
            {
                if (mb.cbpLuma & (1_u32 << cast(u32, quad))) == 0
                {
                    continue
                }

                let dst   = frame.planeAt!{T}(plane, mb.mbX * 16 + (quad & 1) * 8, mb.mbY * 16 + (quad >> 1) * 8)
                let block = storage.t8 + cast(u64, quad) * 64
                if .isCabac
                {
                    let anchor = cast(u64, ((quad >> 1) * 8 + (quad & 1) * 2))
                    addCountedBlock8x8!{T, C}(planeBlock(dst, stride, 8, 8), stride, storage.nz[anchor], block[0 until 64], frame.bitDepth)
                }
                else
                {
                    addBlock8x8!{T, C}(planeBlock(dst, stride, 8, 8), stride, block[0 until 64], frame.bitDepth)
                }
            }

            return
        }

        for raster in 16_s32
        {
            if storage.nz[cast(u64, raster)] == 0
            {
                continue
            }

            let bx = raster & 3
            let by = raster >> 2
            addPlane4x4Residual!{T, C}(storage, raster, frame.planeAt!{T}(plane, mb.mbX * 16 + bx * 4, mb.mbY * 16 + by * 4), stride, frame.bitDepth)
        }
    }

    // Adds one chroma plane's residual: transformed DC plus per-block AC.
    mtd addChromaResidual!{T, C}(mb: *Mb, frame: *Frame, plane: u32, qpc: s32)
    {
        let pps    = unwrap .pps
        let stride = frame.strideChroma
        if mb.cbpChroma == 0
        {
            return
        }

        let isIntra = mb.class != MbClassInter
        var listDc  = isIntra ? 1_u64 : 4_u64
        if plane == 1
        {
            listDc += 1
        }

        var dc: [4] C
        for index in 4_u64
        {
            dc[index] = mb.coefficients!{C}().chromaDc[cast(u64, plane) * 4 + index]
        }

        hadamard2x2!{C}(dc)

        // One row of the scaling table serves every block of this plane.
        let table = cast([*] u32, ref pps.dequant4[listDc, cast(u64, qpc), 0])

        // The AC levels are already dequantized in place, so the DC completes each block.
        let counts = plane == 0 ? (mb.nzCb).buffer : (mb.nzCr).buffer

        // Four flat blocks, the common case, take one pass over the 8x8 block.
        if counts[0] == 0 and counts[1] == 0 and counts[2] == 0 and counts[3] == 0
        {
            let dc0 = chromaDc!{C}(dc[0], table[0])
            let dc1 = chromaDc!{C}(dc[1], table[0])
            let dc2 = chromaDc!{C}(dc[2], table[0])
            let dc3 = chromaDc!{C}(dc[3], table[0])
            if dc0 != 0 or dc1 != 0 or dc2 != 0 or dc3 != 0
            {
                addFlatQuad!{T}(planeBlock(frame.chromaAt!{T}(plane, mb.mbX * 8, mb.mbY * 8), stride, 8, 8), stride, dc0, dc1, dc2, dc3, frame.bitDepth)
            }

            return
        }

        for block in 4_s32
        {
            let bx      = block & 1
            let by      = block >> 1
            let dcValue = chromaDc!{C}(dc[cast(u64, (by * 2 + bx))], table[0])
            if dcValue == 0 and counts[cast(u64, block)] == 0
            {
                continue
            }

            // A block with no AC level is flat, the rounded DC on every sample.
            let destination = frame.chromaAt!{T}(plane, mb.mbX * 8 + bx * 4, mb.mbY * 8 + by * 4)
            if counts[cast(u64, block)] == 0
            {
                addFlat4x4!{T}(planeBlock(destination, stride, 4, 4), stride, dcValue, frame.bitDepth)
                continue
            }

            let coeffs = mb.coefficients!{C}().chromaAc.buffer + cast(u64, plane) * 64 + cast(u64, block) * 16
            coeffs[0] = cast(C, dcValue)
            addBlock4x4!{T, C}(planeBlock(destination, stride, 4, 4), stride, coeffs[0 until 16], frame.bitDepth)
        }
    }

    // Adds one 4:2:2 colour plane's DC and AC residuals, section 8.5.10.
    mtd addChromaResidual422!{T, C}(mb: *Mb, frame: *Frame, plane: u32, qpc: s32)
    {
        let residual = cast(*MbResidual422!{C}, unwrap mb.extraResidual)
        let dcLevels = residual.dc.buffer + cast(u64, plane) * 8
        let acLevels = residual.ac.buffer + cast(u64, plane) * 128
        let counts   = plane == 0 ? mb.nzCb.buffer : mb.nzCr.buffer
        var dc: [8] s32
        for index in 8_u64
        {
            dc[Chroma422DcScan[index]] = cast(s32, dcLevels[index])
        }

        // Two-point horizontal and four-point vertical inverse Hadamard in raster order.
        for row in 4_u64
        {
            let a = dc[row * 2]
            let b = dc[row * 2 + 1]
            dc[row * 2]     = a + b
            dc[row * 2 + 1] = a - b
        }

        for column in 2_u64
        {
            let a = dc[column] + dc[column + 4]
            let b = dc[column] - dc[column + 4]
            let c = dc[column + 2] - dc[column + 6]
            let d = dc[column + 2] + dc[column + 6]
            dc[column]     = a + d
            dc[column + 2] = b + c
            dc[column + 4] = b - c
            dc[column + 6] = a - d
        }

        let list  = (mb.class == MbClassInter ? 4_u64 : 1_u64) + cast(u64, plane)
        let scale = cast(s64, .pps!.dequant4[list, cast(u64, qpc + 3), 0])
        for block in 8_s32
        {
            let index = cast(u64, block)
            let value = cast(s32, clampCoefficient!{C}((cast(s64, dc[index]) * scale + 32) >> 6))
            if value == 0 and counts[index] == 0
            {
                continue
            }

            let destination = frame.chromaAt!{T}(plane, mb.mbX * 8 + (block & 1) * 4, mb.mbY * 16 + (block >> 1) * 4)
            if counts[index] == 0
            {
                addFlat4x4!{T}(planeBlock(destination, frame.strideChroma, 4, 4), frame.strideChroma, value, frame.bitDepth)
            }
            else
            {
                let coeffs = acLevels + index * 16
                coeffs[0] = cast(C, value)
                addBlock4x4!{T, C}(planeBlock(destination, frame.strideChroma, 4, 4), frame.strideChroma, coeffs[0 until 16], frame.bitDepth)
            }
        }
    }

    // Runs every motion-compensation job of an inter macroblock.
    mtd compensate!{T}(mb: *Mb, frame: *Frame) fail
        where mb.extraJobs keeps me
    {
        let dec = unwrap .dec
        .prefetchMotion!{T}(mb, 0)

        // Skip and direct derivations partition uniformly: when every job carries the same
        // references and motion, one 16x16 job compensates the whole macroblock. The jobs of
        // a macroblock always tile it, so the merged job covers exactly the same samples.
        if mb.jobCount > 1
        {
            let first   = ref mb.firstJob
            var uniform = true
            for jobIndex in 1_u32 until mb.jobCount
            {
                let job = .jobAt(mb, jobIndex)
                if job.refIdx[0] != first.refIdx[0] or
                   job.refIdx[1] != first.refIdx[1] or
                   job.mv[0, 0] != first.mv[0, 0] or
                   job.mv[0, 1] != first.mv[0, 1] or
                   job.mv[1, 0] != first.mv[1, 0] or
                   job.mv[1, 1] != first.mv[1, 1]
                {
                    uniform = false
                    break
                }
            }

            if uniform
            {
                first.x      = 0
                first.y      = 0
                first.width  = 16
                first.height = 16
                mb.jobCount  = 1
            }
        }

        for jobIndex in mb.jobCount
        {
            let job  = .jobAt(mb, jobIndex)
            let ref0 = job.refIdx[0] >= 0 ? .refs[0, cast(u64, job.refIdx[0])].frame : null
            let ref1 = job.refIdx[1] >= 0 ? .refs[1, cast(u64, job.refIdx[1])].frame : null
            if (not ref0 and (not ref1 or job.refIdx[0] >= 0)) or (not ref1 and job.refIdx[1] >= 0)
            {
                fail InvalidFormatError{"H.264 inter block has no reference picture"}
            }

            if ref0
            {
                try .awaitJobReference(mb, job, 0, ref0)
            }

            if ref1
            {
                try .awaitJobReference(mb, job, 1, ref1)
            }

            // Luma, and in 4:4:4 the two colour planes with it: a colour plane there is
            // predicted with the same motion and the same interpolation as luma, over a block
            // of the same size, and differs only in the weights it may be scaled by.
            let planeCount = dec.sps!.separateColourPlanes ? 1_u32 : dec.sps.is444() ? 3_u32 : 1_u32
            for plane in planeCount
            {
                let x         = mb.mbX * 16 + job.x
                let y         = mb.mbY * 16 + job.y
                let dst       = frame.planeAt!{T}(plane, x, y)
                let dstStride = frame.planeStride(plane)

                // The two predictions of a pair, and a weighted one, go through scratch planes
                // declared where they are used: a local array is cleared where it is declared,
                // and a plain single prediction writes straight into the picture.
                if ref0 and ref1
                {
                    var tempA: [16 * 16] T
                    var tempB: [16 * 16] T
                    .mcPlaneList!{T}(mb, job, 0, ref0, plane, tempA.buffer, 16)
                    .mcPlaneList!{T}(mb, job, 1, ref1, plane, tempB.buffer, 16)
                    .combineBi!{T}(mb, job, tempA.buffer, tempB.buffer, dst, dstStride, job.width, job.height, luma: plane == 0, plane: plane == 0 ? 0 : plane - 1)
                }
                else
                {
                    let list      = ref0 ? 0_u32 : 1_u32
                    let reference = ref0 ? ref0 : unwrap ref1
                    if .hasNonDefaultUniWeight
                    {
                        var tempA: [16 * 16] T
                        .mcPlaneList!{T}(mb, job, list, reference, plane, tempA.buffer, 16)
                        let entry  = ref .refs[list, cast(u64, job.refIdx[list])]
                        let denom  = plane == 0 ? cast(s32, .lumaLog2Denom) : cast(s32, .chromaLog2Denom)
                        var weight = entry.lumaWeight
                        var offset = entry.lumaOffset
                        if plane == 1
                        {
                            weight = entry.cbWeight
                            offset = entry.cbOffset
                        }
                        else if plane == 2
                        {
                            weight = entry.crWeight
                            offset = entry.crOffset
                        }

                        weightOne!{T}(planeBlock(dst, dstStride, job.width, job.height), dstStride, tempA, 16, job.width, job.height, denom, weight, offset, frame.bitDepth)
                    }
                    else
                    {
                        .mcPlaneList!{T}(mb, job, list, reference, plane, dst, dstStride)
                    }
                }
            }

            if planeCount > 1 or frame.monochrome or dec.sps.separateColourPlanes
            {
                continue
            }

            if frame.chromaShiftY == 1
            {
                .compensateChroma!{1, T}(mb, job, frame, ref0, ref1)
            }
            else
            {
                .compensateChroma!{0, T}(mb, job, frame, ref0, ref1)
            }
        }

        .prefetchMotion!{T}(mb, 1)
    }

    // Compensates the two colour planes of one subsampled prediction region.
    mtd compensateChroma!{ShiftY: s32, T}(mb: *Mb, job: *McJob, frame: *Frame, ref0, ref1: maybe *Frame)
    {
        // Subsampled chroma. An eighth of a sample in 4:2:0 is a quarter in 4:2:2 on Y.
        let chromaWidth  = job.width / 2
        let chromaHeight = job.height >> ShiftY
        let chromaX      = mb.mbX * 8 + job.x / 2
        let chromaY      = (mb.mbY * 16 + job.y) >> ShiftY
        for plane in 2_u32
        {
            let chromaDst = frame.chromaAt!{T}(plane, chromaX, chromaY)
            if ref0 and ref1
            {
                var tempA: [(16 >> ShiftY) * 16] T
                var tempB: [(16 >> ShiftY) * 16] T
                .mcChromaList!{ShiftY, T}(mb, job, 0, ref0, plane, tempA.buffer, 16)
                .mcChromaList!{ShiftY, T}(mb, job, 1, ref1, plane, tempB.buffer, 16)
                .combineBi!{T}(mb, job, tempA.buffer, tempB.buffer, chromaDst, frame.strideChroma, chromaWidth, chromaHeight, luma: false, plane: plane)
            }
            else
            {
                let list      = ref0 ? 0_u32 : 1_u32
                let reference = ref0 ? ref0 : unwrap ref1
                if not .hasNonDefaultUniWeight
                {
                    // Both planes share the vector, the phase and the window, and a plain
                    // prediction writes straight into the picture: one pass predicts them.
                    let mvX = cast(s32, job.mv[list, 0])
                    let mvY = cast(s32, job.mv[list, 1]) + .refs[list, cast(u64, job.refIdx[list])].chromaShiftMv
                    predictChromaPair!{T}(planeBlock(chromaDst, frame.strideChroma, chromaWidth, chromaHeight), planeBlock(frame.chromaAt!{T}(1, chromaX, chromaY), frame.strideChroma, chromaWidth, chromaHeight), frame.strideChroma, reference, chromaX + (mvX >> 3), chromaY + (mvY >> (2 + ShiftY)), mvX & 7, (mvY << (1 - ShiftY)) & 7, chromaWidth, chromaHeight)
                    break
                }
                else
                {
                    var tempA: [(16 >> ShiftY) * 16] T
                    .mcChromaList!{ShiftY, T}(mb, job, list, reference, plane, tempA.buffer, 16)
                    let entry  = ref .refs[list, cast(u64, job.refIdx[list])]
                    let weight = plane == 0 ? entry.cbWeight : entry.crWeight
                    let offset = plane == 0 ? entry.cbOffset : entry.crOffset
                    weightOne!{T}(planeBlock(chromaDst, frame.strideChroma, chromaWidth, chromaHeight), frame.strideChroma, tempA, 16, chromaWidth, chromaHeight, cast(s32, .chromaLog2Denom), weight, offset, frame.bitDepth)
                }
            }
        }
    }

    // Asks the cache for the reference rows the next macroblocks will likely read, as FFmpeg's
    // `prefetch_motion` does. Neighbors tend to move alike, so the samples sixty-four columns past
    // this block's first vector are where the interpolation of the macroblocks four places to the
    // right lands. Unlike FFmpeg, which takes four of those sixteen luma rows and lets a run of
    // macroblocks cover the rest, every call takes all sixteen: the whole-sample copies stall
    // on nearly every row of a reference picture this large, and sampling the decode lane
    // counted fewer stalls in the copies than the extra hints cost. Chroma takes two rows of each
    // plane, rotating with the macroblock column. A prefetch never faults, so the rows need no
    // clamp: past the padding they only miss.
    #[Swag.Inline]
    mtd prefetchMotion!{T}(mb: *Mb, list: u32)
    {
        let job    = ref mb.firstJob
        let refIdx = job.refIdx[list]
        if refIdx < 0
        {
            return
        }

        let reference = .refs[list, cast(u64, refIdx)].frame
        if not reference
        {
            return
        }

        let x      = cast(s64, ((cast(s32, job.mv[list, 0]) >> 2) + mb.mbX * 16 + 8))
        let y      = cast(s64, ((cast(s32, job.mv[list, 1]) >> 2) + mb.mbY * 16))
        let stride = cast(s64, reference.strideLuma)
        let offset = (y + FramePadding) * stride + x + 64 + FramePadding
        let luma   = cast([*] const T, unwrap reference.lumaTarget) + offset
        for line in 16_s64
        {
            Swag.prefetch(luma + line * stride)
        }

        if reference.monochrome
        {
            return
        }

        // A 4:4:4 colour plane has the luma geometry and is read exactly as luma is.
        if reference.chromaShift == 0
        {
            for line in 16_s64
            {
                Swag.prefetch(cast([*] const T, unwrap reference.cbTarget) + offset + line * stride)
                Swag.prefetch(cast([*] const T, unwrap reference.crTarget) + offset + line * stride)
            }

            return
        }

        let chromaStride = cast(s64, reference.strideChroma)
        let chromaRow    = (y >> reference.chromaShiftY) + FramePadding + (mb.mbX & 3) * 2
        let chromaOffset = chromaRow * chromaStride + x / 2 + 64 + FramePadding
        for line in 2_s64
        {
            Swag.prefetch(cast([*] const T, unwrap reference.cbTarget) + chromaOffset + line * chromaStride)
            Swag.prefetch(cast([*] const T, unwrap reference.crTarget) + chromaOffset + line * chromaStride)
        }
    }

    // Waits until a reference picture holds every row one job reads from it.
    //
    // Luma's six-tap interpolator reaches at least as far as the chroma interpolator. A
    // window reaching past the picture needs the padding published with the last row.
    mtd awaitJobReference(mb: *Mb, job: *McJob, list: u32, reference: *Frame) fail
    {
        let mvY      = cast(s32, job.mv[list, 1])
        let lumaLast = mb.mbY * 16 + job.y + (mvY >> 2) + job.height + 3
        let rows     = lumaLast >= reference.mbHeight * 16 ? reference.progressComplete() : (Math.max(lumaLast, 0) >> 4) + 1

        let entry = ref .refs[list, cast(u64, job.refIdx[list])]
        if rows <= entry.readyRows
        {
            return
        }

        let observed = reference.awaitProgress(rows)
        if observed == FrameProgressFailed
        {
            fail InvalidFormatError{"H.264 reference picture did not decode"}
        }

        entry.readyRows = observed
    }

    // Interpolates one full-resolution plane of one job for one list.
    mtd mcPlaneList!{T}(mb: *Mb, job: *McJob, list: u32, reference: *Frame, plane: u32, dst: [*] T, dstStride: u64)
    {
        let mvX = cast(s32, job.mv[list, 0])
        let mvY = cast(s32, job.mv[list, 1])
        let x   = mb.mbX * 16 + job.x + (mvX >> 2)
        let y   = mb.mbY * 16 + job.y + (mvY >> 2)
        let dec = unwrap .dec

        // Separate-plane slices use luma interpolation on their matching reference plane.
        let referencePlane = dec.sps!.separateColourPlanes ? cast(u32, .header.colourPlaneId) : plane
        predictLuma!{T}(planeBlock(dst, dstStride, job.width, job.height), dstStride, reference, referencePlane, x, y, mvX & 3, mvY & 3, job.width, job.height)
    }

    // Interpolates one chroma plane of one job for one list.
    mtd mcChromaList!{ShiftY: s32, T}(mb: *Mb, job: *McJob, list: u32, reference: *Frame, plane: u32, dst: [*] T, dstStride: u64)
    {
        let mvX = cast(s32, job.mv[list, 0])
        let mvY = cast(s32, job.mv[list, 1]) + .refs[list, cast(u64, job.refIdx[list])].chromaShiftMv
        let x   = mb.mbX * 8 + job.x / 2 + (mvX >> 3)
        let y   = ((mb.mbY * 16 + job.y) >> ShiftY) + (mvY >> (2 + ShiftY))
        predictChromaPlane!{T}(planeBlock(dst, dstStride, job.width / 2, job.height >> ShiftY), dstStride, reference, plane, x, y, mvX & 7, (mvY << (1 - ShiftY)) & 7, job.width / 2, job.height >> ShiftY)
    }

    // Combines the two list predictions of one bidirectional job.
    mtd combineBi!{T}(_: *Mb, job: *McJob, src0, src1: [*] T, dst: [*] T, dstStride: u64, width, height: s32, luma: bool, plane: u32)
    {
        if .useWeights
        {
            let entry0 = ref .refs[0, cast(u64, job.refIdx[0])]
            let entry1 = ref .refs[1, cast(u64, job.refIdx[1])]
            var denom, w0, w1, o0, o1: s32
            if luma
            {
                denom = cast(s32, .lumaLog2Denom)
                w0    = entry0.lumaWeight
                w1    = entry1.lumaWeight
                o0    = entry0.lumaOffset
                o1    = entry1.lumaOffset
            }
            else
            {
                denom = cast(s32, .chromaLog2Denom)
                w0    = plane == 0 ? entry0.cbWeight : entry0.crWeight
                w1    = plane == 0 ? entry1.cbWeight : entry1.crWeight
                o0    = plane == 0 ? entry0.cbOffset : entry0.crOffset
                o1    = plane == 0 ? entry1.cbOffset : entry1.crOffset
            }

            weightPair!{T}(planeBlock(dst, dstStride, width, height), dstStride, planeBlock(src0, 16, 16, height), planeBlock(src1, 16, 16, height), 16, width, height, denom, w0, w1, o0, o1, .dec!.sps!.bitDepth)
            return
        }

        if .useImplicit
        {
            let w1 = cast(s32, .implicitW1[cast(u64, job.refIdx[0]), cast(u64, job.refIdx[1])])

            // Equal weights are the plain average, and that is what the two references of a
            // symmetric B picture carry. `(a * 32 + b * 32 + 32) >> 6` is `(a + b + 1) >> 1`
            // exactly, so this takes the rounded average instead of widening every sample to
            // thirty-two bits to multiply it by one half.
            if w1 != 32
            {
                weightPair!{T}(planeBlock(dst, dstStride, width, height), dstStride, planeBlock(src0, 16, 16, height), planeBlock(src1, 16, 16, height), 16, width, height, 5, 64 - w1, w1, 0, 0, .dec!.sps!.bitDepth)
                return
            }
        }

        averagePair!{T}(planeBlock(dst, dstStride, width, height), dstStride, planeBlock(src0, 16, width, height), 16, planeBlock(src1, 16, width, height), 16, width, height)
    }
}

// Reconstructs the inter macroblocks of one band, and records a failure for the decoder.
// Reconstructs the inter macroblocks of one band. A failure in another band stops this one too.
private func reconstructBand(decoder: *Decoder, first, end: u32) fail
{
    for index in first until end
    {
        if Swag.isCancelled()
        {
            return
        }

        let mb = ref decoder.parsedMbs[index]
        if mb.class == MbClassInter
        {
            try decoder.pictureSlices[mb.sliceIndex].reconstructMb(mb)
        }
    }
}

// Predicts a chroma block with only half of its left edge: only DC prediction, whose blocks each
// read the part of the edge beside them, allows it. Each half comes from a prediction that sees
// its own answer for the whole edge.
private func intraPredictChromaSplit!{T}(mode: u32, frame: *Frame, plane: u32, x, y: s32, edges: IntraEdges)
{
    let destination = frame.chromaAt!{T}(plane, x, y)
    let stride      = frame.strideChroma
    let halfRows    = 8_u64 >> cast(u32, frame.chromaShiftY)
    var upper: [8, 8] T
    for half in 2_u64
    {
        if frame.chromaShiftY == 0
        {
            predictChroma!{T, 16}(mode, intraArea(destination, stride, 8, 16), stride, edges.left[half], edges.top, frame.bitDepth)
        }
        else
        {
            predictChroma!{T, 8}(mode, intraArea(destination, stride, 8, 8), stride, edges.left[half], edges.top, frame.bitDepth)
        }

        if half == 0
        {
            for row in halfRows
            {
                Memory.copy(ref upper[row, 0], destination + row * stride, #sizeof(upper[row]))
            }
        }
    }

    for row in halfRows
    {
        Memory.copy(destination + row * stride, ref upper[row, 0], #sizeof(upper[row]))
    }
}

// Predicts a lossless 8x8 block from its neighbors as they are, which the
// encoders [[Decoder.legacy444]] names did where section 8.3.2.2.1 filters them.
private func copyNeighbors8x8!{T}(mode: u32, destination: [*] T, stride: u64)
{
    for y in 8_u64
    {
        let row = destination + y * stride
        for x in 8_u64
        {
            row[x] = mode == IntraVertical ? (row - stride)[x] : (row - 1)[0]
        }
    }
}

// Chroma DC scan for the two-by-four block grid of a 4:2:2 macroblock.
private const Chroma422DcScan = [0, 2, 1, 4, 6, 3, 5, 7]

// Adds spatial residuals in sample order, section 8.5.15. A vertical or horizontal intra
// mode first restores its differences across the full prediction block. Coefficients stay
// in the entropy decoder's transposed blocks, with separate first samples for DC syntax.
private func addBypassResidual!{Width: u64, Height: u64, Block: u64, SeparateDc: bool, T, C}(destination: [*] T, stride: u64, residual: [*] const C, mode: u32, dc: maybe [*] const C, bitDepth: u32)
{
    const BlocksPerRow = Width / Block
    let maximum = maximumSample!{T}(bitDepth)
    var columns: [Width] s32
    for y in Height
    {
        let row        = destination + y * stride
        var horizontal = 0_s32
        for x in Width
        {
            let block = y / Block * BlocksPerRow + x / Block
            let index = x % Block * Block + y % Block
            var delta = cast(s32, residual[block * Block * Block + index])
            #static if SeparateDc
            {
                if index == 0
                {
                    delta = cast(s32, dc![block])
                }
            }

            if mode == IntraVertical
            {
                columns[x] += delta
                delta      = columns[x]
            }
            else if mode == IntraHorizontal
            {
                horizontal += delta
                delta      = horizontal
            }

            row[x] = clampSample!{T}(cast(s32, row[x]) + delta, maximum)
        }
    }
}

// The dequantized DC of the intra 16x16 block at `raster`, from the transformed DC block.
#[Swag.Inline]
private func intra16Dc!{C}(dcBlock: [*] const C, raster: s32, scale: s32)->s32
{
    let level = dcBlock[cast(u64, raster)]
    #static if C == s16
    {
        return Math.clamp((cast(s32, level) * scale + 32) >> 6, -32768, 32767)
    }
    else
    {
        return clampCoefficient!{C}((cast(s64, level) * scale + 32) >> 6)
    }
}

// The dequantized DC of a 4:2:0 chroma block, from its transformed level.
#[Swag.Inline]
private func chromaDc!{C}(level: C, scale: u32)->s32
{
    #static if C == s16
    {
        return Math.clamp((cast(s32, level) * cast(s32, scale)) >> 5, -32768, 32767)
    }
    else
    {
        return clampCoefficient!{C}((cast(s64, level) * scale) >> 5)
    }
}

// Adds one 4x4 block of a colour plane, already dequantized in raster order, to its prediction.
#[Swag.Inline]
private func addPlane4x4Residual!{T, C}(storage: PlaneResidual!{C}, raster: s32, destination: [*] T, stride: u64, bitDepth: u32)
{
    // A lone coefficient at the first position is a flat block, which skips the transform.
    let block = storage.ac + cast(u64, raster) * 16
    if storage.nz[cast(u64, raster)] == 1 and block[0] != 0
    {
        addFlat4x4!{T}(planeBlock(destination, stride, 4, 4), stride, cast(s32, block[0]), bitDepth)
        return
    }

    addBlock4x4!{T, C}(planeBlock(destination, stride, 4, 4), stride, block[0 until 16], bitDepth)
}
