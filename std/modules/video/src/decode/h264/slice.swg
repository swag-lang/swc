#global namespace H264
#global internal

//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns slice headers, reference lists, and prediction weights.
//

using Core, Core.Errors

// Slice coding types, after folding the redundant 5..9 range onto 0..4.
const SliceTypeP = 0_u32
const SliceTypeB = 1_u32
const SliceTypeI = 2_u32

// An SP slice, which decodes as a P slice whose prediction is quantized again.
const SliceTypeSp = 3_u32

private const ExtendedProfile = 88_u8

// Everything a slice header declares, before reference lists are resolved.
struct SliceHeader
{
    firstMb:        u32
    type:           u32
    allSameType:    bool     // The in-stream type promised every slice of the picture is alike.
    colourPlaneId:  u8
    ppsId:          u32
    frameNum:       u32
    isIdr:          bool
    isReference:    bool
    structure:      u8     // The fields the picture covers, as `Frame.structure` states them.
    noPriorOutput:  bool
    idrPicId:       u16
    pocLsb:         u32
    deltaPocBottom: s32
    deltaPoc0:      s32
    deltaPoc1:      s32
    directSpatial:  bool
    refCount:       [2] u32
    cabacInitIdc:   u32
    qp:             s32
    deblockIdc:     u32
    alphaOffset:    s32
    betaOffset:     s32
    groupCycle:     u32     // How far the first slice group has grown.
    switching:      SwitchingSlice
}

// The residual of a slice that codes it apart from its prediction, section 7.3.2.9. The slice reads
// everything else from its own data.
struct SlicePartitions
{
    isUsed:     bool
    hidesInter: bool     // Intra macroblocks do not count the coefficients of inter ones.
    id:         u32
    present:    [2] bool
    bits:       [2] BitReader     // The residual of intra macroblocks, then of inter ones.
}

// One resolved reference picture of a slice, with its explicit prediction weights.
struct RefPic
{
    frame:  maybe *Frame
    poc:    s32
    isLong: bool

    // Names the picture in the motion exported to direct prediction: the order count in a
    // progressive stream; the frame number and the fields it covers in an interlaced one.
    key: s32

    // What prediction from a field of the other parity adds to the vertical chroma vector, since
    // the 4:2:0 chroma lines of the two fields do not sit at the same height as their luma ones.
    chromaShiftMv: s32

    // Compact identity of `frame` among the pictures this one references. The loop filter
    // compares this instead of the order count, one byte per block instead of four.
    identity: s8

    // Rows of the reference this slice has already seen published. Reconstruction reads it
    // before every predicted block, and the shared counter behind it costs a locked
    // instruction, so the last answer is kept here and only refreshed when a block needs more.
    readyRows: s32

    lumaWeight: s32
    lumaOffset: s32
    cbWeight:   s32
    cbOffset:   s32
    crWeight:   s32
    crOffset:   s32
}

// One reference-list modification operation of a slice header.
private struct ListOp
{
    kind:  u32
    value: u32
}

// One slice being decoded: its header, entropy state, and resolved reference lists.
struct Slice
{
    dec:     maybe *Decoder
    pps:     maybe *Pps     // Kept because reconstruction runs after every slice parses.
    header:  SliceHeader
    bits:    BitReader     // CAVLC entropy source, shared with the header.
    cabac:   CabacReader
    isCabac: bool

    // Any explicit weight in either reference list changes a single-reference prediction.
    hasNonDefaultUniWeight: bool

    refs:            [2, 32] RefPic
    refCount:        [2] u32
    listOps:         [2] Array!{ListOp}     // Reference-list modifications, applied when lists build.
    lumaLog2Denom:   u32
    chromaLog2Denom: u32
    useWeights:      bool             // Explicit weights apply to every prediction.
    useImplicit:     bool             // Implicit weights apply to bidirectional predictions.
    implicitW1:      [32, 32] s16     // Implicit weight of the list-1 side, per reference pair.

    // The reference entries of the macroblock being parsed: the ones of this slice, or those its
    // field macroblocks use in a frame that mixes both.
    activeRefs: maybe [*] RefPic

    currentPoc: s32                    // Order count of the picture before its own marking rebases it.
    target:     maybe *Frame           // The picture its macroblocks are reconstructed into.
    fieldScan:  bool                   // Its macroblocks belong to a field: field scans and contexts.
    groupMap:   maybe [*] const u8     // The slice group of each macroblock, or of each pair in an adaptive frame, when there are several.
    partitions: SlicePartitions
    scanOrders: u64     // Where the orders of that scan start in `ResidualOrder`.

    // A macroblock reconstructed as soon as it is parsed consumes its coefficients and its
    // extra motion regions immediately, so one scratch record serves the whole slice instead of
    // one per macroblock of the picture. That removes about fifty megabytes per decoder lane at
    // this resolution, and the record stays in cache between the two passes over it.
    scratchResidual: MbResidual!{s16}

    // Whether every coefficient of `scratchResidual` is zero. A reconstructed 4:2:0 macroblock
    // zeroes the blocks its coded pattern let it write, as FFmpeg clears a block after adding
    // it, so the next macroblock starts from a clean record without clearing all of it.
    scratchClean: bool

    // The colour planes of the macroblock a 4:2:2 or 4:4:4 picture reconstructs inline.
    scratchResidual422: MbResidual422!{s16}
    scratchResidual444: MbResidual444!{s16}
    scratchExtraJobs:   MbExtraJobs

    // The record of the macroblock being parsed when it is reconstructed at once. Nothing reads
    // a parsed record afterwards on that path, so one record serves the slice and stays in cache
    // instead of a fresh one per macroblock of the picture.
    scratchMb: Mb

    qp:                  s32     // Current luma QP above the lowest of the bit depth, carried from macroblock to macroblock.
    lastQpDelta:         s32     // For the CABAC QP-delta context.
    mbX:                 s32
    mbY:                 s32
    mbAddr:              u32
    sliceId:             u16
    publishMetadataRows: bool
    neighbors:           MbNeighbors     // The macroblocks around the one being parsed.
    pair:                PairState       // The macroblock pair being parsed in an adaptive frame.
}

impl Slice
{
    // Reads one slice header, section 7.3.3, leaving the reader on the slice data.
    //
    // Returns false for a redundant slice, which a decoder ignores entirely.
    mtd parseHeader(dec: *Decoder, refIdc: u32, isIdr: bool)->bool fail
    {
        .dec = dec
        .bits.init(dec.rbsp.toSlice())

        .header.isIdr       = isIdr
        .header.isReference = refIdc != 0
        .header.firstMb     = .bits.ue()
        let rawType = .bits.ue()
        if rawType > 9
        {
            fail InvalidFormatError{"H.264 slice declares an unknown slice type"}
        }

        .header.allSameType = rawType >= 5
        .header.type        = rawType % 5
        if .header.type != SliceTypeI and isIdr
        {
            fail InvalidFormatError{"H.264 IDR picture carries a predicted slice"}
        }

        .header.ppsId = .bits.ue()
        if .header.ppsId >= dec.ppsSet.count or not dec.ppsSet[.header.ppsId].valid
        {
            fail InvalidFormatError{"H.264 slice references an unknown picture parameter set"}
        }

        let pps = ref dec.ppsSet[.header.ppsId]
        let sps = ref dec.spsSet[pps.spsId]
        if .header.type > SliceTypeI
        {
            // Only one profile has these slices. In any other the header is damaged.
            if sps.profile != ExtendedProfile
            {
                fail InvalidFormatError{"H.264 slice has a type its profile excludes"}
            }

            if .header.type != SliceTypeSp
            {
                fail UnsupportedFormatError{"video decoder does not support H.264 SI slices"}
            }

            // The profile has neither tool. The macroblocks of these slices rely on it.
            if pps.cabac or pps.transform8x8
            {
                fail InvalidFormatError{"H.264 SP slice uses a picture set its profile excludes"}
            }

            .header.switching.isUsed = true
            .header.type = SliceTypeP
        }

        if dec.current and dec.sps != sps
        {
            fail InvalidFormatError{"H.264 slices of one picture use several sequence parameter sets"}
        }

        dec.pps = pps
        dec.sps = sps
        .pps    = pps

        // The sequence set may have changed since the picture set was read.
        if pps.groups.count > 1 and pps.groups.unitCount != sps.mapUnitCount()
        {
            fail InvalidFormatError{"H.264 slice groups do not fit the picture"}
        }

        if sps.separateColourPlanes
        {
            let plane = .bits.read(2)
            if plane > 2
            {
                fail InvalidFormatError{"H.264 separate colour plane slice needs a plane id from 0 to 2"}
            }

            .header.colourPlaneId = cast(u8, plane)
        }

        .header.frameNum  = .bits.read(sps.log2MaxFrameNum)
        .header.structure = StructureFrame
        if not sps.frameMbsOnly
        {
            if .bits.bit()
            {
                .header.structure = .bits.bit() ? StructureBottom : StructureTop
            }

            // The first slice of the second field ends the field before it, whose reference
            // marking comes ahead of everything this slice says about references.
            if dec.current
            {
                try dec.enterField(.header)
            }
        }

        let isField = .header.structure != StructureFrame
        if isIdr
        {
            let pictureId = .bits.ue()
            if pictureId > Swag.U16.Max
            {
                fail InvalidFormatError{"H.264 slice declares an out-of-range IDR picture identifier"}
            }

            .header.idrPicId = cast(u16, pictureId)
        }

        if sps.pocType == 0
        {
            .header.pocLsb = .bits.read(sps.log2MaxPocLsb)
            if pps.picOrderPresent and not isField
            {
                .header.deltaPocBottom = .bits.seBounded()
            }
        }
        else if sps.pocType == 1 and not sps.deltaPocAlwaysZero
        {
            .header.deltaPoc0 = .bits.seBounded()
            if pps.picOrderPresent and not isField
            {
                .header.deltaPoc1 = .bits.seBounded()
            }
        }

        if pps.redundantPicCntPresent
        {
            if .bits.ue() > 0
            {
                return false
            }
        }

        if .header.type == SliceTypeB
        {
            .header.directSpatial = .bits.bit() != 0
        }

        .header.refCount[0] = pps.defaultRefCount[0]
        .header.refCount[1] = pps.defaultRefCount[1]
        if .header.type != SliceTypeI
        {
            if .bits.bit()
            {
                .header.refCount[0] = .bits.ue() + 1
                if .header.type == SliceTypeB
                {
                    .header.refCount[1] = .bits.ue() + 1
                }
            }

            // The field macroblocks of an adaptive frame address twice as many references.
            let maxRefCount = sps.mbAdaptive and not isField ? 16_u32 : 32_u32
            if .header.refCount[0] > maxRefCount or .header.refCount[1] > maxRefCount
            {
                fail InvalidFormatError{"H.264 slice declares an out-of-range reference count"}
            }
        }

        // Reference list modifications are parsed now and applied while building the lists.
        for list in 2
        {
            if .header.type == SliceTypeI or (list == 1 and .header.type != SliceTypeB)
            {
                continue
            }

            if not .bits.bit()
            {
                continue
            }

            for
            {
                let kind = .bits.ue()
                if kind == 3
                {
                    break
                }

                if kind > 2
                {
                    fail InvalidFormatError{"H.264 slice carries an unknown reference-list modification"}
                }

                let value = .bits.ue()
                if value > 0x1_FFFF
                {
                    fail InvalidFormatError{"H.264 slice reorders an impossible reference"}
                }

                .listOps[list].add(ListOp{kind, value})
                if .listOps[list].count > 64
                {
                    fail InvalidFormatError{"H.264 slice carries more list modifications than references"}
                }
            }
        }

        // Explicit prediction weights sit here in the header; the lists themselves resolve
        // only once the picture is known, in [[buildLists]].
        .lumaLog2Denom   = 0
        .chromaLog2Denom = 0
        .useWeights      = false
        .useImplicit     = false
        .initDefaultWeights()
        let explicitWeights = (.header.type == SliceTypeP and pps.weightedPred) or (.header.type == SliceTypeB and pps.weightedBipredIdc == 1)
        if explicitWeights
        {
            let hasChroma = sps.chromaArrayType != 0
            .useWeights    = true
            .lumaLog2Denom = .bits.ue()
            if hasChroma
            {
                .chromaLog2Denom = .bits.ue()
            }

            if .lumaLog2Denom > 7 or .chromaLog2Denom > 7
            {
                fail InvalidFormatError{"H.264 slice declares an out-of-range weight denominator"}
            }

            .initDefaultWeights()
            try .parseWeights(ref .bits, ref .header, hasChroma)
        }
        else if .header.type == SliceTypeB and pps.weightedBipredIdc == 2
        {
            .useImplicit = true
        }

        // Reference marking, kept for the end of the picture; every slice repeats it.
        if refIdc != 0 and not dec.markingParsed
        {
            dec.markingParsed   = true
            dec.adaptiveMarking = false
            dec.idrLongTerm     = false
            if isIdr
            {
                .header.noPriorOutput = .bits.bit() != 0
                dec.idrLongTerm       = .bits.bit() != 0
            }
            else if .bits.bit()
            {
                dec.adaptiveMarking = true
                for
                {
                    let op = .bits.ue()
                    if op == 0
                    {
                        break
                    }

                    if op > 6
                    {
                        fail InvalidFormatError{"H.264 slice carries an unknown reference marking operation"}
                    }

                    var operation: MmcoOp
                    operation.op = op
                    if op == 1 or op == 3
                    {
                        operation.arg0 = .bits.ue()
                    }

                    if op == 2
                    {
                        operation.arg0 = .bits.ue()
                    }

                    if op == 3
                    {
                        operation.arg1 = .bits.ue()
                    }

                    if op == 4 or op == 6
                    {
                        operation.arg0 = .bits.ue()
                    }

                    // Neither a difference of picture numbers nor a long-term index is larger.
                    if operation.arg0 > 0x1_FFFF or operation.arg1 > 0x1_FFFF
                    {
                        fail InvalidFormatError{"H.264 slice marks an impossible reference"}
                    }

                    dec.mmcoOps.add(operation)
                    if dec.mmcoOps.count > 64
                    {
                        fail InvalidFormatError{"H.264 slice carries more marking operations than references"}
                    }
                }
            }
        }
        else if refIdc != 0 and isIdr
        {
            if sps.separateColourPlanes
            {
                .header.noPriorOutput = .bits.bit() != 0
                if (.bits.bit() != 0) != dec.idrLongTerm
                {
                    fail InvalidFormatError{"H.264 separate colour planes disagree on reference marking"}
                }
            }
            else
            {
                .bits.skip(2)
            }
        }
        else if refIdc != 0
        {
            // Later slices repeat the marking of the first; skip it without storing.
            if .bits.bit()
            {
                .skipRepeatedMarking()
            }
        }

        if pps.cabac and .header.type != SliceTypeI
        {
            .header.cabacInitIdc = .bits.ue()
        }

        if .header.cabacInitIdc > 2
        {
            fail InvalidFormatError{"H.264 slice declares an unknown CABAC initialization"}
        }

        .header.qp = pps.initQp + .bits.seBounded()
        if .header.qp < -sps.qpOffset() or .header.qp > 51
        {
            fail InvalidFormatError{"H.264 slice declares an out-of-range QP"}
        }

        if .header.switching.isUsed
        {
            .header.switching.isSecondary = .bits.bit() != 0
            .header.switching.qs = pps.initQs + .bits.seBounded()
            if .header.switching.qs < 0 or .header.switching.qs > 51
            {
                fail InvalidFormatError{"H.264 SP slice declares an out-of-range QS"}
            }
        }

        if pps.deblockControlPresent
        {
            .header.deblockIdc = .bits.ue()
            if .header.deblockIdc > 2
            {
                fail InvalidFormatError{"H.264 slice declares an unknown deblocking mode"}
            }

            if .header.deblockIdc != 1
            {
                let alpha = .bits.seBounded()
                let beta  = .bits.seBounded()
                if Math.abs(alpha) > 6 or Math.abs(beta) > 6
                {
                    fail InvalidFormatError{"H.264 slice declares an out-of-range deblocking offset"}
                }

                .header.alphaOffset = alpha * 2
                .header.betaOffset  = beta * 2
            }
        }

        if pps.groups.evolves()
        {
            .header.groupCycle = .bits.read(pps.groups.cycleBits())
        }

        if .bits.overran
        {
            fail InvalidFormatError{"H.264 slice header is truncated"}
        }

        .isCabac    = pps.cabac
        .qp         = .header.qp + sps.qpOffset()
        .fieldScan  = isField
        .scanOrders = isField ? ResidualFieldOrders : 0
        return true
    }

    // Fills the default explicit weights of every possible reference entry.
    private mtd initDefaultWeights()
    {
        .hasNonDefaultUniWeight = false
        for list in 2_u64
        {
            for index in 32_u64
            {
                let entry = ref .refs[list, index]
                entry.lumaWeight = 1_s32 << .lumaLog2Denom
                entry.lumaOffset = 0
                entry.cbWeight   = 1_s32 << .chromaLog2Denom
                entry.cbOffset   = 0
                entry.crWeight   = entry.cbWeight
                entry.crOffset   = 0
            }
        }
    }

    // Skips the adaptive marking operations repeated by a later slice of the same picture.
    private mtd skipRepeatedMarking()
    {
        for
        {
            let op = .bits.ue()
            if op == 0 or .bits.overran
            {
                break
            }

            if op == 1 or op == 2 or op == 4 or op == 6
            {
                discard .bits.ue()
            }
            else if op == 3
            {
                discard .bits.ue()
                discard .bits.ue()
            }
        }
    }

    // Builds both reference lists, section 8.2.4, once the current picture exists.
    mtd buildLists() fail
    {
        let dec         = unwrap .dec
        let current     = unwrap dec.current
        let maxFrameNum = 1_s32 << dec.sps!.log2MaxFrameNum

        // Picture numbers of the short-term references, relative to this slice.
        for reference in dec.shortRefs
        {
            reference.frameNumWrap = cast(s32, reference.frameNum) > cast(s32, .header.frameNum) ? cast(s32, reference.frameNum) - maxFrameNum : cast(s32, reference.frameNum)
            reference.picNum       = reference.frameNumWrap
        }

        dec.absentReference.isMissing = true
        var initial: [2] Array!{*Frame}
        if dec.interlaced
        {
            dec.numberReferences(.header.frameNum)
            .initInterlacedList(ref initial[0], 0)
            if .header.type == SliceTypeB
            {
                .initInterlacedList(ref initial[1], 1)
            }
        }
        else if .header.type == SliceTypeP
        {
            for reference in dec.shortRefs
            {
                initial[0].add(reference)
            }

            Slice.sortByPicNumDescending(ref initial[0])
        }
        else
        {
            // List 0: past pictures by descending order count, then future ones ascending.
            for reference in dec.shortRefs where not .skipsMissing(reference)
            {
                initial[0].add(reference)
                initial[1].add(reference)
            }

            Slice.sortForB(ref initial[0], current.poc, false)

            Slice.sortForB(ref initial[1], current.poc, true)
        }

        for list in 2_u64
        {
            if dec.interlaced or (list == 1 and .header.type != SliceTypeB)
            {
                break
            }

            for reference in dec.longRefs
            {
                initial[list].add(reference)
            }
        }

        // Two identical bidirectional lists swap their first two entries.
        if .header.type == SliceTypeB and initial[1].count > 1 and Slice.sameList(initial[0], initial[1])
        {
            let first = initial[1][0]
            initial[1][0] = initial[1][1]
            initial[1][1] = first
        }

        // Nobody knows where a lost picture stood in these lists, so none of their places can be
        // trusted. The slice still names the pictures it moves by their numbers.
        if .header.type == SliceTypeB and .hasLostPlace()
        {
            for list in 2_u64
            {
                for i in initial[list].count
                {
                    initial[list][i] = ref dec.absentReference
                }
            }
        }

        for list in 2_u64
        {
            if list == 1 and .header.type != SliceTypeB
            {
                break
            }

            try .applyListOps(ref initial[list], .listOps[list], cast(u32, list))

            let wanted = .header.refCount[list]
            if not initial[list].count
            {
                fail InvalidFormatError{"H.264 predicted slice has no reference picture"}
            }

            .refCount[list] = wanted
            for index in wanted
            {
                let entry = ref .refs[list, index]
                let frame = index < initial[list].count ? initial[list][index] : ref dec.absentReference
                if frame.frame().isMissing
                {
                    // No block of a valid stream predicts from a frame that is not there.
                    entry.frame = null
                    entry.poc   = frame.poc
                    continue
                }

                if frame.serial < 0 and not frame.hasLayoutOf(current)
                {
                    fail InvalidFormatError{"H.264 picture predicts from a picture of another sequence"}
                }

                entry.frame  = frame
                entry.poc    = frame.poc
                entry.key    = frame.poc
                entry.isLong = frame.isLongTerm
                if dec.interlaced
                {
                    .describeInterlacedReference(entry)
                    continue
                }

                entry.identity = dec.referenceIdentity(frame.poc)
            }
        }

        if .header.type == SliceTypeB and not .refs[1, 0].frame
        {
            fail InvalidFormatError{"H.264 B slice has no co-located picture"}
        }

        if .useImplicit
        {
            .buildImplicitWeights()
        }
    }

    // Reports whether the initial list of a B slice leaves a skipped frame out: it is ordered by
    // the order counts, and type 0 gives none to that frame.
    #[Swag.Inline]
    mtd skipsMissing(reference: *Frame)->bool
    {
        let sps = unwrap .dec!.sps
        return reference.isMissing and sps.gapsAllowed and sps.pocType == 0 and .header.type == SliceTypeB
    }

    // Reports whether a reference picture was lost along with its order count.
    private mtd const hasLostPlace()->bool
    {
        for reference in .dec!.shortRefs where reference.hasLostOrder
        {
            return true
        }

        return false
    }

    // Parses the explicit prediction weights of both lists.
    internal mtd parseWeights(bits: *BitReader, header: *const SliceHeader, hasChroma: bool) fail
    {
        let listCount     = header.type == SliceTypeB ? 2 : 1
        let defaultLuma   = 1_s32 << .lumaLog2Denom
        let defaultChroma = 1_s32 << .chromaLog2Denom
        var hasNonDefault: bool
        for list in listCount
        {
            for index in header.refCount[list]
            {
                let entry = ref .refs[list, index]
                if bits.bit()
                {
                    entry.lumaWeight = bits.se()
                    entry.lumaOffset = bits.se()
                    if entry.lumaWeight < -128 or
                       entry.lumaWeight > 127 or
                       entry.lumaOffset < -128 or
                       entry.lumaOffset > 127
                    {
                        fail InvalidFormatError{"H.264 slice declares an out-of-range luma weight"}
                    }

                    if entry.lumaWeight != defaultLuma or entry.lumaOffset != 0
                    {
                        hasNonDefault = true
                    }
                }

                if hasChroma and bits.bit()
                {
                    entry.cbWeight = bits.se()
                    entry.cbOffset = bits.se()
                    entry.crWeight = bits.se()
                    entry.crOffset = bits.se()
                    if entry.cbWeight < -128 or
                       entry.cbWeight > 127 or
                       entry.crWeight < -128 or
                       entry.crWeight > 127 or
                       entry.cbOffset < -128 or
                       entry.cbOffset > 127 or
                       entry.crOffset < -128 or
                       entry.crOffset > 127
                    {
                        fail InvalidFormatError{"H.264 slice declares an out-of-range chroma weight or offset"}
                    }

                    if entry.cbWeight != defaultChroma or
                       entry.crWeight != defaultChroma or
                       entry.cbOffset != 0 or
                       entry.crOffset != 0
                    {
                        hasNonDefault = true
                    }
                }
            }
        }

        if bits.overran
        {
            fail InvalidFormatError{"H.264 slice header is truncated"}
        }

        .hasNonDefaultUniWeight = hasNonDefault
    }

    // Builds the implicit bidirectional weights, section 8.4.2.3.2.
    mtd buildImplicitWeights()
    {
        for index0 in .refCount[0]
        {
            for index1 in .refCount[1]
            {
                let ref0    = .refs[0, index0]
                let ref1    = .refs[1, index1]
                var weight1 = 32_s32
                if not ref0.isLong and not ref1.isLong and ref0.poc != ref1.poc
                {
                    let tb    = Math.clamp(.currentPoc - ref0.poc, -128, 127)
                    let td    = Math.clamp(ref1.poc - ref0.poc, -128, 127)
                    let tx    = (16384 + Math.abs(td / 2)) / td
                    let scale = Math.clamp((tb * tx + 32) >> 6, -1024, 1023)
                    if (scale >> 2) >= -64 and (scale >> 2) <= 128
                    {
                        weight1 = scale >> 2
                    }
                }

                .implicitW1[index0, index1] = cast(s16, weight1)
            }
        }
    }

    // Applies the reference-list modification operations, section 8.2.4.3.
    private mtd applyListOps(list: *Array!{*Frame}, ops: Array!{ListOp}, listIndex: u32) fail
    {
        if not ops.count
        {
            return
        }

        let dec    = unwrap .dec
        let wanted = .header.refCount[listIndex]

        // The two fields of a frame have picture numbers of their own, the odd ones belonging to
        // the parity of the current field.
        let isField     = .header.structure != StructureFrame
        let maxFrameNum = 1_s32 << (dec.sps!.log2MaxFrameNum + (isField ? 1_u32 : 0_u32))
        let currentNum  = isField ? cast(s32, .header.frameNum) * 2 + 1 : cast(s32, .header.frameNum)

        // The list is modified at its declared size; extend it before inserting.
        while list.count < cast(u64, wanted) and list.count
        {
            list.add(ref dec.absentReference)
        }

        var insertPos  = 0_u64
        var picNumPred = currentNum
        for operation in ops
        {
            var target: maybe *Frame
            if operation.kind == 2
            {
                target = dec.findLongReference(cast(s32, operation.value))
            }
            else
            {
                let delta  = cast(s32, operation.value) + 1
                var picNum = operation.kind == 0 ? picNumPred - delta : picNumPred + delta
                if picNum < 0
                {
                    picNum += maxFrameNum
                }
                else if picNum >= maxFrameNum
                {
                    picNum -= maxFrameNum
                }

                picNumPred = picNum
                let wrapped = picNum > currentNum ? picNum - maxFrameNum : picNum
                target = dec.findShortReference(wrapped)
            }

            if not target
            {
                fail InvalidFormatError{"H.264 slice reorders a reference picture that does not exist"}
            }

            // Insert at the running position, then drop the duplicate further down.
            let frame = target
            list.insertAt(insertPos, frame)
            insertPos += 1
            var scan = insertPos
            while scan < list.count
            {
                if list[scan] == frame
                {
                    list.removeAtOrdered(scan)
                    break
                }

                scan += 1
            }
        }
    }

    // Sorts short-term references by descending picture number, for P lists.
    func sortByPicNumDescending(list: *Array!{*Frame})
    {
        for outer in list.count
        {
            for inner in outer + 1 until list.count
            {
                if list[inner].picNum > list[outer].picNum
                {
                    let swap = list[outer]
                    list[outer] = list[inner]
                    list[inner] = swap
                }
            }
        }
    }

    // Sorts short-term references for a B list: past then future for list 0, the reverse for
    // list 1, each side ordered outward from the current picture.
    func sortForB(list: *Array!{*Frame}, currentPoc: s32, list1: bool)
    {
        for outer in list.count
        {
            for inner in outer + 1 until list.count
            {
                if Slice.bBefore(list[inner], list[outer], currentPoc, list1)
                {
                    let swap = list[outer]
                    list[outer] = list[inner]
                    list[inner] = swap
                }
            }
        }
    }

    // Reports whether `a` precedes `b` in a B reference list.
    private func bBefore(a, b: *Frame, currentPoc: s32, list1: bool)->bool
    {
        let aPast = a.poc <= currentPoc
        let bPast = b.poc <= currentPoc
        if aPast != bPast
        {
            return list1 ? not aPast : aPast
        }

        if aPast
        {
            return a.poc > b.poc
        }

        return a.poc < b.poc
    }

    // Reports whether both initial lists hold the same pictures in the same order.
    private func sameList(a, b: Array!{*Frame})->bool
    {
        if a.count != b.count
        {
            return false
        }

        for index in a.count where a[index] != b[index]
        {
            return false
        }

        return true
    }
}
