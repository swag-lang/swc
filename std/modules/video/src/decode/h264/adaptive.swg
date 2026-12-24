//! Format: H.264/AVC decoder component.
//! Supported: Macroblock-adaptive frame/field coding, and direct prediction in every kind of interlaced picture.
//! Not supported: The formats listed in `h264.swg`.
//! Role: This file owns the macroblock pairs of adaptive frames and the neighbors they see.
//
#global namespace H264
#global internal

using Core, Core.Errors, Core.Math

// An adaptive frame codes its macroblocks in pairs, one above the other. A frame pair holds two
// ordinary macroblocks; a field pair holds the rows of the top field in its first macroblock and
// those of the bottom field in its second. A pair can sit beside one of the other kind, and then
// what lies left of a block or above it is found by its row in the frame.
//
// The parser reads neighbors as whole macroblocks on the block grids. Between two pairs of one
// kind they are the macroblocks themselves; otherwise the blocks around the macroblock are
// gathered, with their motion scaled to its own kind, in room kept at the end of the grids.

// Which gathered neighbor each macroblock of that room holds.
private const ComposedLeft     = 0_u64
private const ComposedTop      = 1_u64
private const ComposedTopRight = 2_u64
private const ComposedTopLeft  = 3_u64
private const ComposedCorner   = 4_u64     // The blocks above and to the left of the left edge.

const ComposedMbCount = 5_u64

// How the motion of a neighbor reads from a macroblock of the other kind, section 8.4.1.3.1.
private enum MotionScale
{
    None
    FrameToField     // Half the vertical distance, and two fields for each reference frame.
    FieldToFrame
}

// The macroblock pair being parsed.
struct PairState
{
    column:   s32
    row:      s32     // In pairs.
    isField:  bool
    isBottom: bool     // The second macroblock of the pair.
}

// One row of the frame inside a macroblock pair, as a macroblock and a row of it.
struct PairRow
{
    half: u64
    y:    s32
}

// Finds a row of a macroblock pair in its two macroblocks, for a plane `height` rows to each.
#[Swag.Inline]
func locatePairRow(isField: bool, row, height: s32)->PairRow
{
    if isField
    {
        return {cast(u64, row & 1), row >> 1}
    }

    return {row >= height ? 1_u64 : 0_u64, row >= height ? row - height : row}
}

impl Slice
{
    // Resolves the neighbors of a macroblock in a field, or in a frame that codes no field
    // macroblock, whose blocks are stored by macroblock.
    mtd resolvePictureNeighbors()
    {
        let dec    = unwrap .dec
        let width  = cast(u64, dec.sps!.mbWidth)
        let index  = cast(u64, .mbY) * width + cast(u64, .mbX)
        let isLast = .mbX + 1 == dec.sps.mbWidth
        .selectMacroblock(index)
        .resolveWhole(ref .neighbors.a, .mbX > 0, index - #wrap 1)
        .resolveWhole(ref .neighbors.b, .mbY > 0, index - #wrap width)
        .resolveWhole(ref .neighbors.c, .mbY > 0 and not isLast, index - #wrap width + #wrap 1)
        .resolveWhole(ref .neighbors.d, .mbY > 0 and .mbX > 0, index - #wrap width - #wrap 1)
    }

    // Addresses the records of the current macroblock.
    private mtd selectMacroblock(index: u64)
    {
        .neighbors.mbIndex    = index
        .neighbors.blockBase  = index * 16
        .neighbors.chromaBase = index * .chromaBlocks()
        .neighbors.splitLeft  = false
    }

    #[Swag.Inline]
    private mtd const chromaBlocks()->u64 => cast(u64, .dec!.sps!.chromaBlockRows()) * 2

    // Resolves a neighbor that is one macroblock of the same kind.
    #[Swag.Inline]
    private mtd resolveWhole(neighbor: *MbNeighbor, inPicture: bool, index: u64)
    {
        // The index of a macroblock outside the picture can wrap.
        let inside = inPicture ? index : 0
        fillNeighbor(neighbor, inPicture, .dec!.mbInfo.storage(), .sliceId, inside, inside * 16, inside * .chromaBlocks())
    }

    // Decodes the macroblock pairs of an adaptive frame, section 7.3.4.
    mtd decodeAdaptiveData() fail
    {
        let dec       = unwrap .dec
        let width     = cast(u32, dec.sps!.mbWidth)
        let pairCount = width * cast(u32, dec.sps.mbHeight) / 2
        let refCount  = .refCount

        // The slice goes on to reconstruct its frame macroblocks.
        defer
        {
            .refCount  = refCount
            .fieldScan = false
        }

        if .isCabac
        {
            .startCabacData()
        }

        let inter      = .header.type != SliceTypeI
        var pair       = .header.firstMb
        var skipRun    = 0_u32
        var readsRun   = true
        var endOfSlice = false
        while not endOfSlice
        {
            if pair >= pairCount
            {
                fail InvalidFormatError{"H.264 slice data runs past the end of the picture"}
            }

            .pair.column = cast(s32, pair % width)
            .pair.row    = cast(s32, pair / width)
            let first = cast(u64, .pair.row * 2 * dec.sps!.mbWidth + .pair.column)
            if dec.mbInfo[first].sliceId != 0
            {
                fail InvalidFormatError{"H.264 picture contains overlapping slices"}
            }

            // A pair without a flag of its own takes the kind of the pair beside it.
            var isField    = .inferPairField(first)
            var knowsField = false
            var skipped: [2] bool
            for half in 2_u64
            {
                if endOfSlice
                {
                    fail InvalidFormatError{"H.264 slice ends inside a macroblock pair"}
                }

                .selectPairHalf(isField, half == 1, refCount)
                if inter and .isCabac
                {
                    if half == 0
                    {
                        skipped[0] = .decodeSkipFlagCabac()
                        if skipped[0]
                        {
                            // The kind of a skipped macroblock comes with the one below it, so
                            // that flag and the skip flag before it are read first. The contexts
                            // see the first macroblock as skipped already.
                            let info = ref dec.mbInfo[first]
                            info.sliceId = .sliceId
                            info.class   = MbClassInter
                            info.skipped = true
                            .selectPairHalf(isField, true, refCount)
                            skipped[1] = .decodeSkipFlagCabac()
                            if not skipped[1]
                            {
                                isField    = .readPairFieldFlag(first)
                                knowsField = true
                            }

                            .selectPairHalf(isField, false, refCount)
                        }
                    }
                    else if not skipped[0]
                    {
                        skipped[1] = .decodeSkipFlagCabac()
                    }
                }
                else if inter
                {
                    if readsRun
                    {
                        skipRun  = .bits.ue()
                        readsRun = false
                    }

                    skipped[half] = skipRun > 0
                    if skipRun > 0
                    {
                        skipRun -= 1
                        if skipRun == 0
                        {
                            endOfSlice = not .bits.moreData()
                            if not endOfSlice and half == 0
                            {
                                isField    = .readPairFieldFlag(first)
                                knowsField = true
                                .selectPairHalf(isField, false, refCount)
                            }
                        }
                    }
                    else
                    {
                        readsRun = true
                    }
                }

                if not skipped[half] and not knowsField
                {
                    isField    = .readPairFieldFlag(first)
                    knowsField = true
                    .selectPairHalf(isField, half == 1, refCount)
                }

                try .decodePairHalf(ref dec.parsedMbs[cast(u64, pair) * 2 + half], skipped[half])
                if not .isCabac and not skipped[half]
                {
                    endOfSlice = not .bits.moreData()
                }
            }

            if .isCabac
            {
                endOfSlice = .terminate() != 0
                if .cabac.hasOverrun()
                {
                    fail InvalidFormatError{"H.264 slice data is truncated"}
                }

                if .cabac.invalid
                {
                    fail InvalidFormatError{"H.264 macroblock syntax does not decode"}
                }
            }

            pair += 1
            if let map = .groupMap
            {
                while pair < pairCount and map[pair] != map[.pair.row * cast(s32, width) + .pair.column]
                {
                    pair += 1
                }
            }
        }

        if not .isCabac and .bits.overran
        {
            fail InvalidFormatError{"H.264 slice data is truncated"}
        }
    }

    // Returns the kind of a pair that states none: that of the pair to its left in the slice, or
    // else of the one above, or a frame pair.
    private mtd const inferPairField(first: u64)->bool
    {
        let dec   = unwrap .dec
        let width = cast(u64, dec.sps!.mbWidth)
        if .pair.column > 0 and dec.mbInfo[first - 1].sliceId == .sliceId
        {
            return dec.mbInfo[first - 1].isField
        }

        if .pair.row > 0 and dec.mbInfo[first - width * 2].sliceId == .sliceId
        {
            return dec.mbInfo[first - width * 2].isField
        }

        return false
    }

    // Reads the flag that states the kind of a pair, section 9.3.3.1.1.2.
    private mtd readPairFieldFlag(first: u64)->bool
    {
        if not .isCabac
        {
            return .bits.bit() != 0
        }

        let dec     = unwrap .dec
        let width   = cast(u64, dec.sps!.mbWidth)
        var context = 70_u32
        if .pair.column > 0 and
           dec.mbInfo[first - 1].sliceId == .sliceId and
           dec.mbInfo[first - 1].isField
        {
            context += 1
        }

        if .pair.row > 0 and
           dec.mbInfo[first - width * 2].sliceId == .sliceId and
           dec.mbInfo[first - width * 2].isField
        {
            context += 1
        }

        return .decision(context) != 0
    }

    // Makes one macroblock of the pair the current one, coded as `isField` says.
    private mtd selectPairHalf(isField, isBottom: bool, refCount: [2] u32)
    {
        let dec  = unwrap .dec
        let half = isBottom ? 1_u64 : 0_u64
        .pair.isField  = isField
        .pair.isBottom = isBottom
        .fieldScan     = isField
        .scanOrders    = isField ? ResidualFieldOrders : 0
        .mbX           = .pair.column
        .mbY           = isField ? .pair.row : .pair.row * 2 + cast(s32, half)
        .activeRefs    = cast([*] RefPic, isField ? ref dec.fieldContexts[(cast(u64, .sliceId) - 1) * 2 + half].refs[0, 0] : ref .refs[0, 0])
        .refCount      = isField ? [refCount[0] * 2, refCount[1] * 2] : refCount
        .resolvePairNeighbors()
    }

    // Parses the selected macroblock and publishes what the ones after it read.
    private mtd decodePairHalf(mb: *Mb, isSkipped: bool) fail
    {
        let dec   = unwrap .dec
        let index = .neighbors.mbIndex
        mb.structure = StructureFrame
        if .pair.isField
        {
            mb.structure = .pair.isBottom ? StructureBottom : StructureTop
        }

        dec.current!.mbField[index] = .pair.isField ? 1 : 0
        dec.mbInfo[index].isField   = .pair.isField
        if isSkipped
        {
            try .decodeSkipMb(mb)
            return
        }

        .prepareMb(mb)
        if .isCabac
        {
            try .parseMbCabac(mb)
        }
        else
        {
            try .parseMbCavlc(mb)
        }

        .bookkeepMb(mb)
        if mb.class != MbClassInter
        {
            mb.intraEdges = .pairIntraEdges()
        }

        dec.decodedMbs += 1
    }

    // Resolves the neighbors of the selected macroblock, section 6.4.12.2.
    private mtd resolvePairNeighbors()
    {
        let dec      = unwrap .dec
        let width    = cast(u64, dec.sps!.mbWidth)
        let half     = .pair.isBottom ? 1_u64 : 0_u64
        let first    = cast(u64, .pair.row) * 2 * width + cast(u64, .pair.column)
        let hasLeft  = .pair.column > 0
        let hasAbove = .pair.row > 0
        .selectMacroblock(first + half * width)
        .resolvePairLeft(hasLeft, first - #wrap 1)

        // The second macroblock of a frame pair lies under the first, and what is right of that
        // one is not decoded yet.
        if .pair.isBottom and not .pair.isField
        {
            .resolveWhole(ref .neighbors.b, true, first)
            .resolveWhole(ref .neighbors.c, false, 0)
            .resolvePairBlocks(ref .neighbors.d, ComposedTopLeft, hasLeft, first - #wrap 1, 15, 3, 1)
            return
        }

        // Everything else lies at the bottom of the pairs above: a macroblock of the top field
        // reads their last row of that field, any other their last row.
        let row   = .pair.isField and not .pair.isBottom ? 30_s32 : 31_s32
        let above = first - #wrap width * 2
        .resolvePairBlocks(ref .neighbors.b, ComposedTop, hasAbove, above, row, 0, 4)
        .resolvePairBlocks(ref .neighbors.c, ComposedTopRight, hasAbove and .pair.column + 1 < dec.sps.mbWidth, above + #wrap 1, row, 0, 1)
        .resolvePairBlocks(ref .neighbors.d, ComposedTopLeft, hasAbove and hasLeft, above - #wrap 1, row, 3, 1)
    }

    // Resolves a neighbor whose blocks sit on one row of the pair at `first`: `count` blocks from
    // `column`. They read as the bottom row of a macroblock, which is where the parser looks.
    private mtd resolvePairBlocks(neighbor: *MbNeighbor, slot: u64, inPicture: bool, first: u64, row: s32, column, count: u64)
    {
        .resolveWhole(neighbor, inPicture, first)
        if not neighbor.available
        {
            return
        }

        let dec      = unwrap .dec
        let isField  = neighbor.info!.isField
        let location = locatePairRow(isField, row, 16)
        let index    = first + location.half * cast(u64, dec.sps!.mbWidth)
        .resolveWhole(neighbor, true, index)
        if isField == .pair.isField
        {
            return
        }

        // The neighbor was resolved again, in the pair where it was available.
        let resolved = neighbor
        let info     = unwrap resolved.info
        let target   = (dec.mbInfo.count + slot) * 16
        let source   = index * 16 + cast(u64, location.y >> 2) * 4
        for block in column until column + count
        {
            .composeBlock(target + 12 + block, source + block, info, isField ? .FieldToFrame : .FrameToField)
        }

        neighbor.blockBase = target
    }

    // Resolves the left edge. Beside a pair of the other kind each of its rows is looked up on its
    // own: the rows of a frame macroblock alternate between two field macroblocks, and those of a
    // field macroblock run through both frame macroblocks.
    private mtd resolvePairLeft(inPicture: bool, first: u64)
    {
        let neighbor = ref .neighbors.a
        .resolveWhole(neighbor, inPicture, first)
        if not neighbor.available
        {
            return
        }

        let dec     = unwrap .dec
        let width   = cast(u64, dec.sps!.mbWidth)
        let isField = neighbor.info!.isField
        if isField == .pair.isField
        {
            .resolveWhole(neighbor, true, first + (.pair.isBottom ? width : 0))
            return
        }

        let scale = isField ? MotionScale.FieldToFrame : MotionScale.FrameToField
        let start = .leftRow(0, 16, isField)
        .resolveWhole(neighbor, true, first + start.half * width)

        // Questions about the macroblock as a whole go to the one beside its first row.
        // The neighbor was resolved again, to a macroblock that is in the picture and in this slice.
        let resolved = neighbor
        let summary  = ref dec.composedLeft
        deref summary              = deref unwrap resolved.info
        summary.composed           = true
        summary.cbpLuma            = 0
        summary.composedTransforms = 0
        summary.composedPcm        = 0

        let target = (dec.mbInfo.count + ComposedLeft) * 16
        let corner = (dec.mbInfo.count + ComposedCorner) * 16
        for row in 4_s32
        {
            let place = .leftRow(row * 4, 16, isField)
            let index = first + place.half * width
            let info  = ref dec.mbInfo[index]
            .composeBlock(target + cast(u64, row) * 4 + 3, index * 16 + cast(u64, place.y >> 2) * 4 + 3, info, scale)
            if row & 1
            {
                continue
            }

            if info.cbpLuma & (place.y < 8 ? 2 : 8)
            {
                summary.cbpLuma |= row == 0 ? 2 : 8
            }

            if info.transform8x8
            {
                summary.composedTransforms |= row == 0 ? 1 : 2
            }
            else if info.class == MbClassIPcm
            {
                summary.composedPcm |= row == 0 ? 1 : 2
            }
        }

        for row in 3_s32
        {
            let place = .leftRow(row * 4 + 3, 16, isField)
            let index = first + place.half * width
            .composeBlock(corner + cast(u64, row) * 4 + 3, index * 16 + cast(u64, place.y >> 2) * 4 + 3, ref dec.mbInfo[index], scale)
        }

        if dec.sps.hasSubsampledChroma()
        {
            let rows   = dec.sps.chromaBlockRows()
            let blocks = .chromaBlocks()
            let chroma = (dec.mbInfo.count + ComposedLeft) * blocks
            for row in rows
            {
                let place  = .leftRow(row * 4, rows * 4, isField)
                let source = (first + place.half * width) * blocks + cast(u64, place.y >> 2) * 2 + 1
                let block  = chroma + cast(u64, row) * 2 + 1
                dec.nonZeroCb[block] = dec.nonZeroCb[source]
                dec.nonZeroCr[block] = dec.nonZeroCr[source]
            }

            neighbor.chromaBase = chroma
        }

        neighbor.info          = summary
        neighbor.blockBase     = target
        .neighbors.splitLeft   = true
        .neighbors.e           = deref neighbor
        .neighbors.e.blockBase = corner
    }

    // Finds what is left of row `y` of the selected macroblock in a pair of the other kind.
    #[Swag.Inline]
    private mtd const leftRow(y, height: s32, isField: bool)->PairRow
    {
        let half = .pair.isBottom ? 1_s32 : 0_s32
        return locatePairRow(isField, .pair.isField ? y * 2 + half : y + half * height, height)
    }

    // Gathers one block of a neighbor, with its motion as a macroblock of the other kind reads it.
    private mtd composeBlock(target, source: u64, info: *const MbInfo, scale: MotionScale)
    {
        let dec = unwrap .dec
        dec.nonZeroLuma[target] = dec.nonZeroLuma[source]
        if dec.sps!.is444()
        {
            dec.nonZeroCb[target] = dec.nonZeroCb[source]
            dec.nonZeroCr[target] = dec.nonZeroCr[source]
        }

        // The mode is stored as its reader would have derived it from the class.
        var mode = cast(s8, IntraDc)
        if info.class == MbClassIntra4x4 or info.class == MbClassIntra8x8
        {
            mode = dec.intraModes[source]
        }
        else if info.class == MbClassInter and .pps!.constrainedIntra
        {
            mode = -1
        }

        dec.intraModes[target] = mode
        if .header.type == SliceTypeI
        {
            return
        }

        let isInter = info.class == MbClassInter
        dec.directFlags[target] = isInter ? dec.directFlags[source] : 0
        for list in 2_u32
        {
            var motion     = BlockMotion{refIdx: -1}
            var difference = 0_s32
            let motions    = list == 0 ? dec.motionL0.storage() : dec.motionL1.storage()
            let diffs      = list == 0 ? dec.mvdL0.storage() : dec.mvdL1.storage()
            diffs[target * 2] = 0
            if isInter
            {
                motion            = motions[source]
                difference        = Math.abs(cast(s32, diffs[source * 2 + 1]))
                diffs[target * 2] = diffs[source * 2]
            }

            if scale == .FrameToField
            {
                motion.mvY = cast(s16, motion.mvY / 2)
                difference /= 2
                if motion.refIdx > 0
                {
                    motion.refIdx = cast(s8, motion.refIdx * 2)
                }
            }
            else
            {
                motion.mvY    = cast(s16, Math.clamp(cast(s32, motion.mvY) * 2, -32768, 32767))
                difference    *= 2
                motion.refIdx >>= 1
            }

            motions[target]       = motion
            diffs[target * 2 + 1] = cast(s16, Math.min(difference, 32767))
        }
    }

    // Returns the motion of the block above and to the left of the one at row `row + 1` of the
    // left edge, beside a pair of the other kind.
    mtd const splitLeftMotion(list: u32, row: s32)->NeighborMotion
    {
        let dec    = unwrap .dec
        let index  = .neighbors.e.blockBase + cast(u64, row) * 4 + 3
        let motion = list == 0 ? ref dec.motionL0[index] : ref dec.motionL1[index]
        return {available: true, intra: false, refIdx: motion.refIdx, mvX: motion.mvX, mvY: motion.mvY}
    }

    // Resolves which samples around the selected macroblock intra prediction can read, as the
    // bits of `Mb.intraEdges`.
    private mtd const pairIntraEdges()->u8
    {
        var edges = 0_u8
        if .servesIntra(.neighbors.b)
        {
            edges |= IntraEdgeTop
        }

        if .servesIntra(.neighbors.c)
        {
            edges |= IntraEdgeTopRight
        }

        if .servesIntra(.neighbors.d)
        {
            edges |= IntraEdgeTopLeft
        }

        if not .neighbors.splitLeft
        {
            return .servesIntra(.neighbors.a) ? edges | IntraEdgeLeftUpper | IntraEdgeLeftLower : edges
        }

        // A field macroblock has one frame macroblock beside each of its halves. Every block of a
        // frame macroblock lies beside both field macroblocks and needs the two of them.
        let dec    = unwrap .dec
        let first  = cast(u64, .pair.row * 2 * dec.sps!.mbWidth + .pair.column) - 1
        let isOpen = not .pps!.constrainedIntra
        let upper  = isOpen or dec.mbInfo[first].class != MbClassInter
        let lower  = isOpen or dec.mbInfo[first + cast(u64, dec.sps.mbWidth)].class != MbClassInter
        if upper and (.pair.isField or lower)
        {
            edges |= IntraEdgeLeftUpper
        }

        if lower and (.pair.isField or upper)
        {
            edges |= IntraEdgeLeftLower
        }

        return edges
    }

    #[Swag.Inline]
    private mtd const servesIntra(neighbor: MbNeighbor)->bool => neighbor.available and (not .pps!.constrainedIntra or neighbor.info!.class != MbClassInter)

    // Derives the direct motion of a macroblock or of one quadrant in an interlaced stream,
    // section 8.4.1.2. Direct 8x8 inference always applies there.
    mtd deriveDirectInterlaced(mb: *Mb, quad: s32)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let isSpatial = .header.directSpatial
        var prediction: DirectSpatial
        if isSpatial
        {
            prediction = .predictDirectSpatial(mb)
        }

        let quadFirst = quad < 0 ? 0_s32 : quad
        let quadLast  = quad < 0 ? 3_s32 : quad
        for current in quadFirst to quadLast
        {
            let qx     = current & 1
            let qy     = current >> 1
            var scale:  MotionScale
            let motion = .interlacedColMotion(qx, qy, ref scale)
            var refIdx: [2] s8
            var mv0:    [2] s16
            var mv1:    [2] s16
            if isSpatial
            {
                refIdx = [cast(s8, prediction.refIdx[0]), cast(s8, prediction.refIdx[1])]
                let isStill = not .activeRef(1, 0).isLong and
                              motion.refIdx == 0 and
                              motion.mv[0] >= -1 and
                              motion.mv[0] <= 1 and
                              motion.mv[1] >= -1 and
                              motion.mv[1] <= 1
                if not prediction.zero
                {
                    if refIdx[0] >= 0 and not (refIdx[0] == 0 and isStill)
                    {
                        mv0 = prediction.mv0
                    }

                    if refIdx[1] >= 0 and not (refIdx[1] == 0 and isStill)
                    {
                        mv1 = prediction.mv1
                    }
                }
            }
            else
            {
                .scaleTemporalMotion(motion, scale, ref refIdx, ref mv0, ref mv1)
            }

            .assignSkipMotion(mb, qx * 2, qy * 2, 2, 2, refIdx, mv0, mv1, true)
            .addJob(mb, qx * 2, qy * 2, 2, 2, refIdx, mv0, mv1)
        }
    }

    // Finds the co-located motion of one quadrant, section 8.4.1.2.1: the field or frame that
    // holds it, the macroblock there, and how its vertical distances compare with this one's.
    private mtd const interlacedColMotion(qx, qy: s32, scale: *MotionScale)->ColMotion
    {
        let dec       = unwrap .dec
        let reference = unwrap .activeRef(1, 0).frame
        let frame     = reference.frame()
        let width     = cast(u64, dec.sps!.mbWidth)
        let column    = cast(u64, .mbX)
        let isField   = .fieldScan
        let pairRow   = cast(u64, isField ? .mbY : .mbY >> 1)
        let first     = pairRow * 2 * width + column
        let isBottom  = isField ? 0_u64 : cast(u64, .mbY & 1)
        deref scale = .None

        // A frame macroblock reads the field nearer in time out of a pair of fields.
        let poc    = .currentPoc
        let nearer = Math.abs(frame.fieldPoc[0] - poc) < Math.abs(frame.fieldPoc[1] - poc) ? 0_u64 : 1_u64

        var source = frame
        var index  = first + isBottom * width
        var row    = cast(u64, qy) * 3
        if frame.codedAsFields
        {
            index = pairRow * width + column
            if isField
            {
                source = reference
            }
            else
            {
                source      = unwrap frame.fields[nearer]
                row         = isBottom * 2 + cast(u64, qy)
                deref scale = .FieldToFrame
            }
        }
        else if frame.mbField[first]
        {
            if isField
            {
                // A field macroblock of an adaptive frame serves the field of its own parity.
                let structure = .pair.isField ? (.pair.isBottom ? StructureBottom : StructureTop) : .header.structure
                index = first + (structure == StructureBottom ? width : 0)
            }
            else
            {
                index       = first + nearer * width
                row         = isBottom * 2 + cast(u64, qy)
                deref scale = .FieldToFrame
            }
        }
        else if isField
        {
            index       = first + cast(u64, qy) * width
            row         = cast(u64, qy) * 2
            deref scale = .FrameToField
        }

        return source.colMotion(index, index * 16 + row * 4 + cast(u64, qx) * 3)
    }

    // Scales co-located motion between the two references of a temporal direct block, section
    // 8.4.1.2.3.
    private mtd const scaleTemporalMotion(motion: ColMotion, scale: MotionScale, refIdx: *[2] s8, mv0, mv1: *[2] s16)
    {
        let dec    = unwrap .dec
        var poc    = .currentPoc
        var parity = cast(s32, .header.structure)
        if .pair.isField
        {
            let half = .pair.isBottom ? 1_u64 : 0_u64
            poc    = dec.fieldContexts[(cast(u64, .sliceId) - 1) * 2 + half].currentPoc
            parity = cast(s32, half) + 1
        }

        var index = 0_u64
        var x     = 0_s32
        var y     = 0_s32
        if motion.refIdx >= 0
        {
            // The reference is the picture the co-located block used, taken as this macroblock
            // takes its references: the field of its own parity, or the frame.
            var key = motion.poc
            x = cast(s32, motion.mv[0])
            y = cast(s32, motion.mv[1])
            if scale == .FrameToField
            {
                key = (key & ~3) | parity
                y   /= 2
            }
            else if scale == .FieldToFrame
            {
                key |= cast(s32, StructureFrame)
                y   *= 2
            }

            for candidate in cast(u64, .refCount[0]) where .activeRef(0, candidate).key == key
            {
                index = candidate
                break
            }
        }

        deref refIdx = [cast(s8, index), 0]
        let entry0 = .activeRef(0, index)
        let entry1 = .activeRef(1, 0)
        let td     = Math.clamp(entry1.poc - entry0.poc, -128, 127)
        if entry0.isLong or td == 0
        {
            deref mv0 = [cast(s16, x), cast(s16, Math.clamp(y, -32768, 32767))]
            return
        }

        let tb     = Math.clamp(poc - entry0.poc, -128, 127)
        let tx     = (16384 + Math.abs(td / 2)) / td
        let factor = Math.clamp((tb * tx + 32) >> 6, -1024, 1023)
        let x0     = Math.clamp((factor * x + 128) >> 8, -32768, 32767)
        let y0     = Math.clamp((factor * y + 128) >> 8, -32768, 32767)
        deref mv0 = [cast(s16, x0), cast(s16, y0)]
        deref mv1 = [cast(s16, Math.clamp(x0 - x, -32768, 32767)), cast(s16, Math.clamp(y0 - y, -32768, 32767))]
    }
}
