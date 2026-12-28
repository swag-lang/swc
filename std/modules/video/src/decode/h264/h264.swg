#global namespace H264
#global internal

//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Separate colour planes: CAVLC/CABAC IDR and P pictures, with full-coverage slices per plane.
//! Role: This file owns decoder state, access units, parameter-set dispatch, and picture ordering.
//

using Core, Core.Errors, Core.Math

// Macroblock classes stored per decoded macroblock for neighbor prediction and deblocking.
const MbClassIntra4x4   = 0_u8
const MbClassIntra8x8   = 1_u8
const MbClassIntra16x16 = 2_u8
const MbClassIPcm       = 3_u8
const MbClassInter      = 4_u8

// One decoded macroblock's summary, kept for the neighbors and the deblocking filter.
struct MbInfo
{
    class:        u8     // One of the MbClass values.
    cbpLuma:      u8     // One coded bit per 8x8 quadrant.
    cbpChroma:    u8     // 0 none, 1 DC only, 2 DC and AC.
    qp:           u8     // Luma QP used by the macroblock.
    chromaMode:   u8     // Intra chroma prediction mode.
    transform8x8: bool
    skipped:      bool     // P or B skip, for the CABAC skip contexts.
    direct:       bool     // B skip or B_Direct_16x16, for the CABAC type contexts.
    sliceId:      u16      // Which slice decoded the macroblock.

    // Deblocking parameters of the owning slice.
    deblockIdc:  u8
    alphaOffset: s8
    betaOffset:  s8

    // Uniform-motion summary for the deblocking fast path: an inter macroblock with no luma
    // coefficients and one motion over its whole grid has strength zero on every inner edge,
    // and one strength for a whole edge against another uniform macroblock.
    uniform: bool

    // How finely the motion of an inter macroblock is cut, for the strengths of its inner edges:
    // two sides of an edge that share one motion region differ only by their coefficients.
    innerMotion: u8

    compact: bool     // A P-skip that published only `Decoder.skipMotion`, not the block grids.
    isField: bool     // Coded as part of a field, for the pairs of an adaptive frame.

    // An inter macroblock of a switching slice, whose edges are filtered as intra ones.
    switching: bool

    // Set in the summary of a left edge made of two macroblocks. Its block grids then answer for
    // what the class usually does, and one bit per half says which one takes the 8x8 transform
    // and which one holds raw samples.
    composed:           bool
    composedTransforms: u8
    composedPcm:        u8
}

impl MbInfo
{
    // Reports whether the loop filter gives the edges of the macroblock their intra strengths.
    #[Swag.Inline]
    mtd const filtersAsIntra()->bool => .class != MbClassInter or .switching
}

// The values of `MbInfo.innerMotion`.
const InnerMotionWhole    = 0_u8     // One motion over the macroblock.
const InnerMotionQuadrant = 1_u8     // One motion over each 8x8 quadrant.
const InnerMotionBlock    = 2_u8     // Finer than a quadrant, or not an inter macroblock.

// The most pictures one picture can reference, which is what the frame pool holds.
const MaxReferenceIdentities = 64

// The order count of a leading picture that was left out, before those of all the others.
private const SkippedLeadingOrder = -0x4000_0000_s32

// Motion of one 4x4 block on one reference list, in the shape its readers want it.
//
// Prediction asks a neighbor for its vector and its reference index, and the loop filter asks
// both sides of an edge for their vector and which picture it points at. Held as four separate
// picture-wide arrays those answers cost four cache streams for one question, and publishing a
// block costs four stores; held together they cost one stream, and one sixteen-byte store
// publishes two blocks. `refId` is a compact identity of the referenced picture, allocated per
// picture, which is what the filter compares — a picture order count answers the same question
// in four times the bytes.
struct BlockMotion
{
    mvX:    s16
    mvY:    s16
    refIdx: s8
    refId:  s8
    unused: [2] u8
}

// Packed stores publish whole records, so the record has to be exactly what they assume.
#assert(#sizeof(BlockMotion) == 8)
#assert(#offsetof(BlockMotion.mvX) == 0)
#assert(#offsetof(BlockMotion.mvY) == 2)
#assert(#offsetof(BlockMotion.refIdx) == 4)
#assert(#offsetof(BlockMotion.refId) == 5)

// Reads ITU-T H.264 video: one access unit in, one decoded frame out.
//
// The decoder is fed complete access units in decode order, each holding the NAL units of one
// frame, which is what an ISO-BMFF sample is. It performs no output reordering of its own: the
// container knows each sample's composition time and reorders decoded frames itself, so the
// decoder only keeps the reference frames prediction needs.
//
// Progressive and interlaced 4:2:0, 4:2:2, and 4:4:4 streams of 8 to 10 bits are supported. The decoder handles CAVLC and CABAC entropy coding, I, P, and B slices,
// multiple slices per picture, multiple and long-term reference frames, explicit and implicit
// weighted prediction, spatial and temporal direct modes, 8x8 transforms, and scaling lists.
struct Decoder
{
    spsSet:        Array!{Sps}
    ppsSet:        Array!{Pps}
    setsRevision:  u64      // Counts the definitions read, so that a lane knows when another one has newer sets.
    setsUncertain: bool     // A seek left the lanes with the sets of different places.
    nalLengthSize: u32

    // Frame size the container states, or zero. A camera may code whole macroblocks and leave the
    // rows to hide to the container.
    containerWidth:  s32
    containerHeight: s32

    rbsp:         Array!{u8}             // Unescape scratch, reused across NAL units.
    messages:     ColorMessageState      // What the stream says about its colours outside its sequence sets.
    preparedRbsp: Array!{Array!{u8}}     // Owns the bytes of deferred slices until their lane decodes them.

    sps: maybe *Sps     // Active sequence set of the current picture.
    pps: maybe *Pps     // Active picture set of the current picture.

    pool:      Array!{*Frame}     // Every allocated frame, owned by the decoder.
    shortRefs: Array!{*Frame}     // Short-term references, most recent first.
    longRefs:  Array!{*Frame}     // Long-term references, ascending index.
    current:   maybe *Frame       // Picture being decoded.

    // Per-macroblock state of the current picture.
    mbInfo:  Array!{MbInfo}
    dcFlags: Array!{u8}     // Three per macroblock: luma, Cb, and Cr DC coded flags.

    // Per-4x4-block state of the current picture, on the absolute block grid: index
    // `(mbY * 4 + y) * gridPitch + mbX * 4 + x`, and half that pitch for chroma. An interlaced
    // stream keeps the blocks of each macroblock together instead, four to a row, because the
    // neighbors of a macroblock need not be the ones around it in the frame.
    gridPitch:   u64
    chromaPitch: u64
    intraModes:  Array!{s8}     // Intra 4x4 prediction mode, DC for non-intra blocks.
    nonZeroLuma: Array!{u8}     // Nonzero AC coefficient count, for entropy contexts.

    // Chroma nonzero counts, one per chroma 4x4 block: four per macroblock in 4:2:0, eight
    // in 4:2:2, and the sixteen of the luma grid in 4:4:4.
    nonZeroCb: Array!{u8}
    nonZeroCr: Array!{u8}
    codedLuma: Array!{u8}     // Any coefficient coded in the block, for deblocking.

    // Per-4x4-block motion state of the current picture, one array per reference list.
    motionL0: Array!{BlockMotion}
    motionL1: Array!{BlockMotion}

    // The motion of each P-skip macroblock, which never publishes its grid, as the lanes the
    // deblocking filter compares: written once by the bookkeeping instead of rebuilt from the
    // macroblock job for every edge that reads it.
    skipMotion:  Array!{Simd.S16x8}
    mvdL0:       Array!{s16}     // Motion vector differences, for the CABAC contexts.
    mvdL1:       Array!{s16}
    directFlags: Array!{u8}     // Whether the block was coded in a direct mode.

    // Absolute block indices wrap over the rows still live in raster decoding and filtering.
    // Dispersed slices and separate planes address their full grids through the identity mask.
    motionContextMask: u64 = Swag.U64.Max

    // Compact identities of the pictures this one references, in first-seen order; identity 0
    // means no reference. A picture cannot reference more pictures than the pool holds, so the
    // table never fills and the scan that allocates one runs a few entries per slice reference.
    refIdentityPoc:   [MaxReferenceIdentities] s32
    refIdentityCount: u32

    // Entropy parsing stays serial inside a slice. Parsed macroblocks and their immutable
    // slice contexts remain here until inter reconstruction fans out through the runtime scheduler.
    parsedMbs:          Array!{Mb}
    parsedResiduals:    Array!{MbResidual!{s16}}
    parsedResiduals422: Array!{MbResidual422!{s16}}     // The colour planes of a 4:2:2 picture, if any.
    parsedResiduals444: Array!{MbResidual444!{s16}}     // The colour planes of a 4:4:4 picture, if any.
    deepResiduals:      Array!{DeepResidual}            // The macroblocks of a picture with deeper samples, or one for each slice reconstructed at once.
    parsedExtraJobs:    Array!{MbExtraJobs}
    pictureSlices:      Array!{Slice}
    partitionRbsp:      Array!{Array!{u8}}     // The residual partitions of each of those slices.
    groupMaps:          [2] Array!{u8}         // The slice group of each macroblock, or of each pair in an adaptive frame, with one map for each field.
    groupCycles:        [2] u32                // What the slices say about the growth of those groups.

    // Interlaced streams. The current picture is a field of its frame while fields are coded.
    interlaced:    bool              // The active sequence can code fields.
    isAdaptive:    bool              // The current frame chooses frame or field coding for each macroblock pair.
    secondField:   bool              // The current field completes the frame its first field started.
    startsField:   bool              // The slice being read opened the second field.
    pictureSerial: s32               // Number of the next interlaced frame.
    loneField:     u8                // The only field the last picture coded of its frame, as `Frame.structure` states it, or zero.
    loneFrameNum:  u32               // Frame number of that field.
    fieldPoc:      [2] s32           // Order count of each field of the picture `computePoc` last saw.
    fieldContexts: Array!{Slice}     // Reconstruction state of the field macroblocks, two for each slice.
    keptPps:       Array!{*Pps}      // Sets its slices still use after another one took their identifier.
    composedLeft:  MbInfo            // Summary of a left edge made of two macroblocks.

    decodedMbs: u64
    sliceCount: u32

    // A single inter slice can reconstruct completed row bands while CABAC continues below.
    // The jobs and their contexts live in the decoder until finishPicture joins them.
    pipelineSingleSlice: bool
    pipelineBandCount:   u32
    pipelineScheduled:   u32
    pipelineGroup:       Swag.TaskGroup     // Reconstructs the bands already parsed; joined before the picture is used.

    // Current picture order before marking publishes the rebased reference.
    currentDecodePoc: s32

    // Picture order state carried between pictures.
    prevPocMsb:         s32
    prevPocLsb:         s32
    prevFrameNum:       u32
    prevFrameNumOffset: s32
    absentReference:    Frame     // Fills the end of a reference list that is longer than the references there are.
    startsRefresh:      bool      // The next picture starts a gradual refresh, and its references were not decoded.
    skippedLeading:     u32       // Leading reference pictures left out in front of the next picture.
    prevRefFrameNum:    u32 = Swag.U32.Max     // Frame number of the last reference picture, or this when there is none yet.

    // Reference marking of the current picture, parsed from its first slice header.
    markingParsed:   bool
    idrLongTerm:     bool
    adaptiveMarking: bool
    mmcoOps:         Array!{MmcoOp}
    isIdrPicture:    bool
    isRefPicture:    bool

    // The stream has two mistakes that x264 made before build 151, and other encoders with it: a
    // lossless 8x8 intra block predicts from unfiltered neighbors, and the coded flag of a 4:4:4
    // 8x8 block takes a neighbor with the 4x4 transform for a missing one.
    legacy444:      bool
    referencesHeld: bool     // Slice reference pictures are pinned until reconstruction finishes.
    preparedData:   bool     // The picture has published setup but has not parsed its macroblocks.
    frameThreaded:  bool     // This picture may overlap complete neighboring pictures.

    // A single-slice picture reconstructs, filters and publishes each macroblock row as the
    // entropy decoder finishes it, so the next picture predicts from the rows it already has
    // instead of waiting for the whole reference.
    inlineRecon: bool
}

// One memory-management control operation of a slice header.
struct MmcoOp
{
    op:   u32
    arg0: u32
    arg1: u32
}

impl Decoder
{
    // Parses an ISO-BMFF `avcC` decoder configuration: NAL length size plus the initial
    // sequence and picture parameter sets.
    mtd configure(record: [..] const u8) fail
        where ends .ppsSet
        where ends .spsSet
    {
        if record.count < 7
        {
            fail InvalidFormatError{"H.264 decoder configuration is truncated"}
        }

        if record[0] != 1
        {
            fail UnsupportedFormatError{"H.264 decoder configuration has an unknown version"}
        }

        .nalLengthSize = cast(u32, (record[4] & 3)) + 1
        var offset   = 5_u64
        let spsCount = cast(u64, (record[offset] & 0x1F))
        offset += 1
        for _ in spsCount
        {
            offset = try .configureSet(record, offset)
        }

        if offset >= record.count
        {
            fail InvalidFormatError{"H.264 decoder configuration is truncated"}
        }

        let ppsCount = cast(u64, record[offset])
        offset += 1
        for _ in ppsCount
        {
            offset = try .configureSet(record, offset)
        }
    }

    // Reads one length-prefixed parameter set of the configuration record.
    private mtd configureSet(record: [..] const u8, offset: u64)->u64 fail
    {
        if offset + 2 > record.count
        {
            fail InvalidFormatError{"H.264 decoder configuration is truncated"}
        }

        let size  = (cast(u64, record[offset]) << 8) | cast(u64, record[offset + 1])
        let start = offset + 2
        if size < 1 or start + size > record.count
        {
            fail InvalidFormatError{"H.264 decoder configuration is truncated"}
        }

        try .handleNal(record[start until start + size])
        return start + size
    }

    // Releases every frame the decoder owns.
    mtd opDrop()
    {
        .releasePictureReferences()
        .releaseKeptSets()
        for frame in .pool
        {
            Memory.delete(frame)
        }
    }

    // Returns a frame to the pool once the container no longer displays it.
    mtd releaseFrame(frame: *Frame)
    {
        Atomic.exchange(ref frame.heldByCaller, 0)
    }

    // Flushes prediction state before decoding from a container sync sample.
    mtd restart()
    {
        .releasePictureReferences()
        for reference in .shortRefs
        {
            reference.isShortTerm = false
        }

        for reference in .longRefs
        {
            reference.isLongTerm = false
        }

        .shortRefs.clear()
        .longRefs.clear()
        .pictureSlices.clear()
        .current            = null
        .preparedData       = false
        .frameThreaded      = false
        .inlineRecon        = false
        .prevPocMsb         = 0
        .prevPocLsb         = 0
        .prevFrameNum       = 0
        .prevFrameNumOffset = 0
        .prevRefFrameNum    = Swag.U32.Max
        .messages.restart()
        .skippedLeading = 0
        .loneField      = 0
        .setsUncertain  = true
    }

    // Abandons a parsed picture when its container pipeline is flushed by a seek.
    mtd discardAccessUnit()
        where ends .pictureSlices
    {
        .waitReconstructionJobs()
        .failPreparedAccessUnit()
        .pictureSlices.clear()
        .current       = null
        .frameThreaded = false
    }

    // Starts from the prediction state produced by the preceding decoder lane.
    //
    // Frame storage stays owned by the lane that allocated it. The copied lists only borrow
    // those frames, as slice reference lists already do, and both lanes live for the complete
    // stream. Per-picture arrays remain lane-local so two consecutive pictures can be in flight.
    mtd inheritPredictionState(previous: *Decoder)
    {
        .shortRefs.clear()
        .shortRefs.reserve(previous.shortRefs.count)
        for reference in previous.shortRefs
        {
            .shortRefs.add(reference)
        }

        .longRefs.clear()
        .longRefs.reserve(previous.longRefs.count)
        for reference in previous.longRefs
        {
            .longRefs.add(reference)
        }

        .prevPocMsb         = previous.prevPocMsb
        .prevPocLsb         = previous.prevPocLsb
        .prevFrameNum       = previous.prevFrameNum
        .prevFrameNumOffset = previous.prevFrameNumOffset
        .prevRefFrameNum    = previous.prevRefFrameNum
        .pictureSerial      = previous.pictureSerial
        .loneField          = previous.loneField
        .loneFrameNum       = previous.loneFrameNum
        .messages.inherit(ref previous.messages)
        .inheritParameterSets(previous)
    }

    // Copies the parameter sets the preceding picture found in band.
    private mtd inheritParameterSets(previous: *Decoder)
    {
        if .setsRevision == previous.setsRevision and not .setsUncertain
        {
            return
        }

        .setsRevision  = previous.setsRevision
        .setsUncertain = false
        var renewed: [32] bool
        if .spsSet.count < previous.spsSet.count
        {
            .spsSet.resize(previous.spsSet.count)
        }

        for ref sps, id in previous.spsSet where sps.valid
        {
            let own = ref .spsSet[id]
            if not own.valid or not samePayload(own.payload.toSlice(), sps.payload.toSlice())
            {
                deref own   = deref sps
                renewed[id] = true
            }
        }

        if .ppsSet.count < previous.ppsSet.count
        {
            .ppsSet.resize(previous.ppsSet.count)
        }

        for ref pps, id in previous.ppsSet where pps.valid
        {
            let own = ref .ppsSet[id]
            if not own.valid or
               renewed[pps.spsId] or
               not samePayload(own.payload.toSlice(), pps.payload.toSlice())
            {
                deref own = deref pps
            }
        }
    }

    // Decodes one access unit and returns its frame, or null when the unit carries no picture.
    //
    // The returned frame stays valid until it is both released with [[releaseFrame]] and no
    // longer referenced by the stream itself.
    mtd decodeAccessUnit(sample: [..] const u8)->maybe *Frame fail
    {
        .frameThreaded = false
        if not try .parseAccessUnit(sample, false)
        {
            return null
        }

        if .preparedData
        {
            return try .decodePreparedAccessUnit()
        }

        return try .finishAccessUnit()
    }

    // Publishes a picture's prediction state before its entropy data is decoded. This is the
    // setup boundary that lets the next frame thread start while this picture's slices decode.
    mtd prepareAccessUnit(sample: [..] const u8)->bool fail
    {
        .frameThreaded = true
        .inlineRecon   = false
        let sliceNals = .countPreparedSlices(sample)
        if not sliceNals
        {
            return try .parseAccessUnit(sample, true)
        }

        .current       = null
        .markingParsed = false
        .inlineRecon   = sliceNals == 1
        .mmcoOps.clear()
        .pipelineSingleSlice = false
        .pipelineBandCount   = 0
        .pipelineScheduled   = 0
        .preparedData        = false

        var offset = 0_u64
        while offset < sample.count
        {
            if offset + .nalLengthSize > sample.count
            {
                fail InvalidFormatError{"H.264 sample ends inside a NAL length prefix"}
            }

            var size = 0_u64
            for _ in .nalLengthSize
            {
                size   = (size << 8) | cast(u64, sample[offset])
                offset += 1
            }

            if size < 1 or size > sample.count - offset
            {
                fail InvalidFormatError{"H.264 sample ends inside a NAL unit"}
            }

            try .handleNal(sample[offset until offset + size], true)
            offset += size
        }

        if not .current
        {
            return false
        }

        if .sps!.separateColourPlanes
        {
            try .validateSeparatePlanes()
        }

        if .interlaced
        {
            try .prepareInterlacedPicture()
            return true
        }

        if .sps.separateColourPlanes
        {
            .preparedData = true
            return true
        }

        .inlineRecon = .inlineRecon or .canReconstructOrderedSlices()
        .prepareMotionContexts(.current, raster: .inlineRecon and .pictureSlices[0].header.firstMb == 0)
        if .inlineRecon and .sps.bitDepth > 8
        {
            .deepResiduals.resize(.pictureSlices.count)
        }

        try .applyMarking(.current)
        .holdPictureReferences()
        .preparedData = true
        return true
    }

    // Ordered slices that start on macroblock rows can share the single-slice reconstruction
    // pipeline. The actual entropy slice ends are checked while decoding their data.
    private mtd canReconstructOrderedSlices()->bool
    {
        if .pictureSlices.count < 2 or
           .pictureSlices[0].header.firstMb != 0 or
           .pictureSlices[0].pps != .pps or
           .pictureSlices[0].partitions.isUsed or
           .pps!.groups.count > 1
        {
            return false
        }

        // Large pictures benefit from reusing coefficients while they are still in cache.
        // The smallest measured win used a 2560x1440 picture with 14,400 macroblocks.
        const MinOrderedMacroblockCount = 14_400_u32
        let mbWidth = cast(u32, .sps!.mbWidth)
        let mbCount = mbWidth * cast(u32, .sps.mbHeight)

        if mbCount < MinOrderedMacroblockCount
        {
            return false
        }

        var firstMb = 0_u32
        for index in 1_u64 until .pictureSlices.count
        {
            let slice = ref .pictureSlices[index]
            let start = slice.header.firstMb
            if slice.pps != .pps or
               slice.partitions.isUsed or
               start <= firstMb or
               start >= mbCount or
               start % mbWidth != 0
            {
                return false
            }

            firstMb = start
        }

        return true
    }

    // Completes entropy parsing and the picture work started by [[prepareAccessUnit]].
    mtd decodePreparedAccessUnit()->maybe *Frame fail
    {
        if .preparedData
        {
            if .interlaced
            {
                return try .decodeInterlacedPicture()
            }

            if .sps!.separateColourPlanes
            {
                return try .decodeSeparatePlanes()
            }

            // Rows complete in order from the first one, which a lone slice may not hold.
            if .inlineRecon and .pictureSlices[0].header.firstMb != 0
            {
                fail InvalidFormatError{"H.264 access unit does not cover the whole picture"}
            }

            // With other pictures in flight, every row publishes its metadata as it is parsed
            // and a B slice waits for the co-located row it reads rather than for the whole
            // reference, so a B picture runs a few rows behind the P picture after it.
            let parallelOrdered = .inlineRecon and frameThreadProcessors() > 1
            var needsParseWait  = false
            if .inlineRecon and not parallelOrdered and .pictureSlices.count == 1
            {
                let slice = ref .pictureSlices[0]
                if slice.header.type == SliceTypeB
                {
                    try .awaitReferenceProgress(false)
                }

                try slice.decodeData()
            }
            else
            {
                for ref slice in .pictureSlices where slice.header.type == SliceTypeB
                {
                    needsParseWait = true
                    break
                }

                if needsParseWait and not parallelOrdered
                {
                    try .awaitReferenceProgress(false)
                }

                let activeSps = .sps
                let activePps = .pps
                let ordered   = .inlineRecon
                for ref slice, index in .pictureSlices
                {
                    .pps = slice.pps
                    .sps = ref .spsSet[.pps!.spsId]

                    var endMb = 0_u32
                    if ordered
                    {
                        let next = index + 1
                        endMb = next < .pictureSlices.count ? .pictureSlices[next].header.firstMb : cast(u32, (.sps.mbWidth * .sps.mbHeight))
                    }

                    if parallelOrdered
                    {
                        try slice.decodeDataWithRowProgress(endMb)
                    }
                    else
                    {
                        try slice.decodeData(endMb)
                    }

                    if ordered and slice.mbAddr != endMb
                    {
                        fail InvalidFormatError{"H.264 access unit does not cover the whole picture"}
                    }
                }

                .sps = activeSps
                .pps = activePps
            }

            try .validatePicture()
            if parallelOrdered
            {
                // Row waits cover the metadata and pixels sampled during reconstruction. Check
                // every listed reference's final outcome before publishing this picture.
                if needsParseWait
                {
                    try .awaitReferenceProgress(false)
                }

                try .awaitReferenceProgress(true)
            }

            let frame = unwrap .current
            frame.publishParsedRows(frame.progressComplete())
            if parallelOrdered
            {
                .completeInlinePicture()
            }

            .preparedData = false
        }

        return try .finishAccessUnit()
    }

    // Publishes a failed frame so dependent frame threads cannot wait forever.
    mtd failPreparedAccessUnit()
    {
        if .current
        {
            let frame = .current.frame()
            frame.publishParsedRows(FrameProgressFailed)
            frame.publishProgress(FrameProgressFailed)
        }

        .preparedData = false
        .inlineRecon  = false
        .releasePictureReferences()
    }

    // Parses one access unit and applies its reference marking without reconstructing it.
    //
    // Entropy parsing only reads reference metadata. Keeping reconstruction for
    // [[finishAccessUnit]] lets a second decoder lane parse the following picture while this
    // lane reconstructs, filters, and pads the current one.
    mtd parseAccessUnit(sample: [..] const u8, deferReconstruction: bool)->bool fail
    {
        .current       = null
        .markingParsed = false
        .inlineRecon   = false
        .mmcoOps.clear()
        .pipelineSingleSlice = not deferReconstruction and .countPreparedSlices(sample) == 1
        .pipelineBandCount   = 0
        .pipelineScheduled   = 0
        .preparedData        = false
        defer .waitReconstructionJobs()
        var offset = 0_u64
        while offset < sample.count
        {
            if offset + .nalLengthSize > sample.count
            {
                fail InvalidFormatError{"H.264 sample ends inside a NAL length prefix"}
            }

            var size = 0_u64
            for _ in .nalLengthSize
            {
                size   = (size << 8) | cast(u64, sample[offset])
                offset += 1
            }

            if size < 1 or size > sample.count - offset
            {
                fail InvalidFormatError{"H.264 sample ends inside a NAL unit"}
            }

            try .handleNal(sample[offset until offset + size])
            offset += size
        }

        if not .current
        {
            return false
        }

        if .sps!.separateColourPlanes
        {
            try .validateSeparatePlanes()
        }

        if .interlaced
        {
            try .prepareInterlacedPicture()
            return true
        }

        if .sps.separateColourPlanes
        {
            .preparedData = true
            return true
        }

        // The other slices decoded as they came.
        for ref slice in .pictureSlices where slice.partitions.isUsed
        {
            .pps = slice.pps
            try slice.decodeData()
        }

        try .validatePicture()
        try .applyMarking(.current)
        .holdPictureReferences()
        .current.publishParsedRows(.current.progressComplete())
        return true
    }

    // Reconstructs, filters, and pads the access unit left by [[parseAccessUnit]].
    mtd finishAccessUnit()->*Frame fail
    {
        Swag.assert(.current != null)
        defer .releasePictureReferences()
        if .inlineRecon
        {
            // Reconstruction, filtering and padding already ran row by row beside the entropy
            // decoder, and the last row was published by [[completeInlinePicture]].
            let published = .current
            .inlineRecon = false
            Atomic.exchange(ref published.heldByCaller, 1)
            .current = null
            return published
        }

        if .frameThreaded
        {
            try .awaitReferenceProgress(true)
        }

        try .reconstructPicture()
        deblockPicture(me)
        return .completeAccessUnit()
    }

    // Checks that every picture of the access unit has slices for its three planes. Decoding finds out
    // whether they cover it.
    private mtd validateSeparatePlanes() fail
    {
        if .pictureSlices.count < 3
        {
            fail InvalidFormatError{"H.264 separate colour picture needs a slice for each plane"}
        }

        var first = .pictureSlices[0].header
        var seen  = 0_u32
        for ref slice in .pictureSlices
        {
            let plane = 1_u32 << slice.header.colourPlaneId

            // The second field is a picture of its own.
            if seen == 7_u32 and slice.header.structure != first.structure
            {
                first = slice.header
                seen  = 0
            }

            if slice.header.noPriorOutput != first.noPriorOutput or
               not samePicture(first, slice.header, true, true)
            {
                fail InvalidFormatError{"H.264 separate colour slices do not form one complete picture"}
            }

            seen |= plane
        }

        if seen != 7_u32
        {
            fail InvalidFormatError{"H.264 separate colour picture needs a slice for each plane"}
        }
    }

    // Decode each plane's slices together so coverage and neighbor checks span the whole plane.
    // Separate-plane streams use one lane, so reference pictures are complete before this step.
    private mtd decodeSeparatePlanes()->*Frame fail
    {
        let frame = unwrap .current
        for plane in 3_u32
        {
            frame.selectPlane(plane)
            defer frame.selectLumaPlane(0)

            .clearPictureMacroblocks()
            for ref slice in .pictureSlices where slice.header.colourPlaneId == cast(u8, plane)
            {
                // Direct prediction reads the motion the same plane had in the reference.
                let colocated = slice.refs[1, 0].frame
                if slice.header.type == SliceTypeB and colocated
                {
                    colocated.selectFrameMotion(plane)
                }

                try slice.decodeData()
            }

            try .validatePicture()
            for ref mb in .parsedMbs
            {
                try .pictureSlices[mb.sliceIndex].reconstructMb(mb)
            }

            for row in .sps!.mbHeight
            {
                deblockRow(me, row)
            }
        }

        try .applyMarking(frame)
        frame.publishParsedRows(frame.progressComplete())
        .preparedData = false
        return .completeAccessUnit()
    }

    mtd completeAccessUnit()->*Frame
    {
        let result = unwrap .current
        result.extendEdges()

        result.publishProgress(result.progressComplete())
        Atomic.exchange(ref result.heldByCaller, 1)
        .current = null
        return result
    }

    // Pins every borrowed slice reference while later pictures may change reference marking.
    mtd holdPictureReferences()
    {
        Swag.assert(not .referencesHeld)
        for ref slice in .pictureSlices
        {
            for list in 2_u64
            {
                for index in slice.refCount[list]
                {
                    let frame = slice.refs[list, index].frame
                    if frame
                    {
                        Atomic.add(ref frame.frame().reconstructionHolds, 1)
                    }
                }
            }
        }

        .referencesHeld = true
    }

    // Releases the slice references pinned by [[holdPictureReferences]].
    mtd releasePictureReferences()
    {
        if not .referencesHeld
        {
            return
        }

        for ref slice in .pictureSlices
        {
            for list in 2_u64
            {
                for index in slice.refCount[list]
                {
                    let frame = slice.refs[list, index].frame
                    if frame
                    {
                        Atomic.add(ref frame.frame().reconstructionHolds, ~0_u32)
                    }
                }
            }
        }

        .referencesHeld = false
    }

    // Waits for the metadata or pixels borrowed by this picture's reference lists.
    mtd awaitReferenceProgress(decoded: bool) fail
    {
        for ref slice in .pictureSlices
        {
            for list in 2_u64
            {
                for index in slice.refCount[list]
                {
                    let picture = slice.refs[list, index].frame
                    if not picture
                    {
                        continue
                    }

                    // The second field of a frame can predict from the first, which this decoder
                    // completes itself before it starts the second.
                    let frame = picture.frame()
                    if frame == .current!.frame()
                    {
                        slice.refs[list, index].readyRows = frame.progressComplete()
                        continue
                    }

                    if decoded
                    {
                        // The whole picture is waited for here, so reconstruction never has to
                        // consult the shared counter again for this entry.
                        let complete = frame.progressComplete()
                        if frame.awaitProgress(complete) == FrameProgressFailed
                        {
                            fail InvalidFormatError{"H.264 inter block has no reference picture"}
                        }

                        slice.refs[list, index].readyRows = complete
                        continue
                    }

                    if frame.awaitParsedRows(frame.progressComplete()) == FrameProgressFailed
                    {
                        fail InvalidFormatError{"H.264 inter block has no reference picture"}
                    }
                }
            }
        }
    }

    // Counts coded-picture NAL units that can be prepared together. If a parameter set follows
    // a slice, parse each slice immediately to keep its parameter-set pointers valid.
    private mtd const countPreparedSlices(sample: [..] const u8)->u32
    {
        var count  = 0_u32
        var offset = 0_u64
        while offset < sample.count
        {
            if offset + .nalLengthSize > sample.count
            {
                return 0
            }

            var size = 0_u64
            for _ in .nalLengthSize
            {
                size   = (size << 8) | cast(u64, sample[offset])
                offset += 1
            }

            if size < 1 or size > sample.count - offset
            {
                return 0
            }

            let nalType = sample[offset] & 0x1F
            if nalType == 1 or nalType == 2 or nalType == 5
            {
                count += 1
            }
            else if count and (nalType == 7 or nalType == 8)
            {
                return 0
            }

            offset += size
        }

        return count
    }

    // Returns the first stored sequence parameter set, which carries the stream geometry.
    mtd firstSps()->maybe *Sps
    {
        for ref stored in .spsSet where stored.valid
        {
            return stored
        }

        return null
    }

    // Reports whether an access unit can be omitted while seeking past it. POC type 0 updates
    // its carried order state only for reference pictures, so a non-reference picture cannot
    // affect either prediction or the order of a later target. Other POC types keep the
    // conservative path because their frame-number state also advances on non-reference input.
    mtd const canSkipWhileSeeking(sample: [..] const u8)->bool
    {
        if .nalLengthSize == 0
        {
            return false
        }

        for ref sps in .spsSet where sps.valid and sps.pocType != 0
        {
            return false
        }

        var hasPicture = false
        var offset     = 0_u64
        while offset < sample.count
        {
            if offset + .nalLengthSize > sample.count
            {
                return false
            }

            var size = 0_u64
            for _ in .nalLengthSize
            {
                size   = (size << 8) | cast(u64, sample[offset])
                offset += 1
            }

            if size < 1 or size > sample.count - offset
            {
                return false
            }

            let header  = sample[offset]
            let nalType = header & 0x1F
            if nalType == 1 or nalType == 2 or nalType == 5
            {
                hasPicture = true
                if header & 0x60
                {
                    return false
                }
            }
            // The pictures after it may use the parameter sets it carries.
            else if nalType == 7 or nalType == 8
            {
                return false
            }

            offset += size
        }

        return hasPicture
    }

    // Reports whether the first slice of an access unit stands without other pictures.
    mtd const startsWithIntra(sample: [..] const u8)->bool
    {
        var offset = 0_u64
        while offset + .nalLengthSize < sample.count
        {
            var size = 0_u64
            for _ in .nalLengthSize
            {
                size   = (size << 8) | cast(u64, sample[offset])
                offset += 1
            }

            if size < 1 or size > sample.count - offset
            {
                return false
            }

            let nalType = sample[offset] & 0x1F
            if nalType == 1 or nalType == 2
            {
                // Two short codes start the slice, and an escaped byte cannot fall inside them.
                var bits: BitReader
                bits.init(sample[offset + 1 until offset + size])
                discard bits.ue()
                let sliceType = bits.ue() % 5
                return sliceType != SliceTypeP and sliceType != SliceTypeB and sliceType != SliceTypeSp
            }

            if nalType == 5
            {
                return true
            }

            offset += size
        }

        return false
    }

    // Reads the frame number of the first slice in an access unit of a stream of progressive frames.
    mtd const pictureNumber(sample: [..] const u8)->PictureNumber
    {
        // The fields before the number take less than this, whatever their values are.
        const MaxPrefix = 32_u64
        for unit in .unitsOf(sample) where unit.kind == 1 or unit.kind == 2 or unit.kind == 5
        {
            var rbsp: Array!{u8}
            unescapeRbsp(ref rbsp, unit.bytes[until Math.min(unit.bytes.count, MaxPrefix)])
            var bits: BitReader
            bits.init(rbsp.toSlice())
            discard bits.ue()
            discard bits.ue()
            let id = bits.ue()
            if id >= .ppsSet.count or not .ppsSet[id].valid or .ppsSet[id].spsId >= .spsSet.count
            {
                break
            }

            let sps = ref .spsSet[.ppsSet[id].spsId]
            if not sps.valid or not sps.frameMbsOnly or sps.separateColourPlanes
            {
                break
            }

            let value = bits.read(sps.log2MaxFrameNum)
            if bits.overran
            {
                break
            }

            return {isFound: true, isIdr: unit.kind == 5, isReference: unit.isReference, value: value, span: 1_u32 << sps.log2MaxFrameNum}
        }

        return {}
    }

    // Reports whether an access unit holds slices of a picture.
    mtd const hasPicture(sample: [..] const u8)->bool
    {
        for unit in .unitsOf(sample) where unit.kind == 1 or unit.kind == 2 or unit.kind == 5
        {
            return true
        }

        return false
    }

    // Reports whether an access unit holds a picture that others can predict from.
    mtd const holdsReference(sample: [..] const u8)->bool
    {
        for unit in .unitsOf(sample) where unit.isReference and (unit.kind == 1 or unit.kind == 2 or unit.kind == 5)
        {
            return true
        }

        return false
    }

    // Reports whether an access unit holds an IDR picture.
    mtd const isIdr(sample: [..] const u8)->bool
    {
        for unit in .unitsOf(sample) where unit.kind == 5
        {
            return true
        }

        return false
    }

    // Reads which fields the slices of an access unit code, and the frame number of the first one.
    mtd const codedFields(sample: [..] const u8)->CodedFields
    {
        const MaxPrefix = 32_u64
        var result: #returntype
        for unit in .unitsOf(sample) where unit.kind == 1 or unit.kind == 2 or unit.kind == 5
        {
            var rbsp: Array!{u8}
            unescapeRbsp(ref rbsp, unit.bytes[until Math.min(unit.bytes.count, MaxPrefix)])
            var bits: BitReader
            bits.init(rbsp.toSlice())
            discard bits.ue()
            discard bits.ue()
            result.hasPicture = true
            let id = bits.ue()
            if id >= .ppsSet.count or not .ppsSet[id].valid or .ppsSet[id].spsId >= .spsSet.count
            {
                return {hasPicture: true}
            }

            let sps = ref .spsSet[.ppsSet[id].spsId]
            if not sps.valid or sps.frameMbsOnly
            {
                return {hasPicture: true}
            }

            if sps.separateColourPlanes
            {
                discard bits.read(2)
            }

            let frameNum = bits.read(sps.log2MaxFrameNum)
            let isField  = bits.bit() != 0
            let isBottom = isField and bits.bit() != 0
            if bits.overran
            {
                return {hasPicture: true}
            }

            if not result.fields
            {
                result.frameNum = frameNum
            }

            result.fields |= isField ? isBottom ? StructureBottom : StructureTop : StructureFrame
        }

        return result
    }

    // Returns the recovery point an access unit states, if any.
    mtd const recoveryPoint(sample: [..] const u8)->RecoveryPoint
    {
        for unit in .unitsOf(sample) where unit.kind == 6
        {
            var rbsp: Array!{u8}
            unescapeRbsp(ref rbsp, unit.bytes)
            let point = RecoveryPoint.find(rbsp.toSlice())
            if point.isFound
            {
                return point
            }
        }

        return {}
    }

    // Splits a length-prefixed access unit, and stops before a unit that exceeds it.
    private mtd const unitsOf(sample: [..] const u8)->Array!{SampleUnit}
    {
        var units: Array!{SampleUnit}
        var offset = 0_u64
        while .nalLengthSize and offset + .nalLengthSize < sample.count
        {
            var size = 0_u64
            for _ in .nalLengthSize
            {
                size   = (size << 8) | cast(u64, sample[offset])
                offset += 1
            }

            if size < 1 or size > sample.count - offset
            {
                break
            }

            units.add({sample[offset] & 0x1F, (sample[offset] & 0x60) != 0, sample[offset + 1 until offset + size]})
            offset += size
        }

        return units
    }

    // Dispatches one NAL unit.
    private mtd handleNal(nal: [..] const u8, prepareOnly: bool = false) fail
    {
        let header = nal[0]
        if header & 0x80
        {
            fail InvalidFormatError{"H.264 NAL unit has a set forbidden bit"}
        }

        let refIdc  = cast(u32, header) >> 5
        let nalType = cast(u32, header) & 0x1F

        switch nalType
        {
        case 1, 5:
            unescapeRbsp(ref .rbsp, nal[1 until nal.count])
            try .decodeSliceNal(refIdc, nalType == 5, not prepareOnly)

        case 7, 8:
            if .current and .sps!.separateColourPlanes
            {
                fail InvalidFormatError{"H.264 parameter set interrupts a separate colour picture"}
            }

            // The slices of the current picture hold on to their sets. A sequence set can only
            // repeat there.
            if .current and .repeatsParameterSet(nal)
            {
                break
            }

            if .current and nalType == 7
            {
                fail InvalidFormatError{"H.264 sequence parameter set changes inside a picture"}
            }

            if .current and .interlaced
            {
                try .readFieldPictureSet(nal)
            }
            else
            {
                discard try .readParameterSet(nal)
            }

        case 2:
            unescapeRbsp(ref .rbsp, nal[1 until nal.count])
            try .decodeSliceNal(refIdc, false, not prepareOnly, isPartitioned: true)

        case 3, 4:
            unescapeRbsp(ref .rbsp, nal[1 until nal.count])
            .addPartition(nalType - 3)

        case 6:
            .messages.readUnit(nal[1 until nal.count])

        default:

            // Access-unit delimiters, filler, and end markers carry nothing the
            // decoder needs. The units of scalable and multiview extensions add to a picture that
            // decodes without them.
            break
        }
    }

    // Decodes one coded slice NAL unit, or the first partition of one.
    private mtd decodeSliceNal(refIdc: u32, isIdr: bool, decodeData: bool = true, isPartitioned: bool = false) fail
    {
        var slice: Slice
        if not (try slice.parseHeader(me, refIdc, isIdr))
        {
            return
        }

        if slice.header.type == SliceTypeI
        {
            .pipelineSingleSlice = false
        }

        let separatePlanes = .sps!.separateColourPlanes
        if isPartitioned
        {
            if slice.pps!.cabac or separatePlanes or .sps.bitDepth > 8 or not .sps.frameMbsOnly
            {
                fail UnsupportedFormatError{"video decoder only supports H.264 data partitions in progressive 8-bit CAVLC streams"}
            }

            slice.partitions.isUsed     = true
            slice.partitions.hidesInter = slice.pps.constrainedIntra
            slice.partitions.id         = slice.bits.ue()
        }

        // Macroblocks of these pictures only decode once every slice is known.
        let wholePicture = separatePlanes or not .sps.frameMbsOnly
        if not .current
        {
            if wholePicture or isPartitioned or slice.pps!.groups.count > 1
            {
                .inlineRecon         = false
                .pipelineSingleSlice = false
            }

            .isRefPicture = refIdc != 0
            .isIdrPicture = isIdr
            if not isIdr
            {
                try .fillFrameNumGap(ref slice.header)
            }

            let poc = .computePoc(ref slice.header)
            if .startsRefresh
            {
                .startsRefresh = false
                try .seedReferences(slice.header.frameNum, poc)
            }

            try .startPicture(slice.header.frameNum, poc, deferMotionContexts: not decodeData and not wholePicture)
            if .interlaced
            {
                try .startInterlacedPicture(slice.header)
            }
        }
        else if .startsField
        {
            .startSecondField(ref slice.header)
        }

        if separatePlanes and .sliceCount >= Swag.U16.Max
        {
            fail InvalidFormatError{"H.264 separate colour picture has too many slices"}
        }

        .sliceCount      += 1
        slice.sliceId    = cast(u16, .sliceCount)
        slice.target     = .current
        slice.currentPoc = .current!.poc
        if slice.header.type != SliceTypeI
        {
            try slice.buildLists()
        }

        if slice.pps!.groups.count > 1
        {
            slice.groupMap = try .sliceGroupMap(ref slice)
        }

        .pictureSlices.add(#move slice)
        let index = .pictureSlices.count - 1
        if decodeData and not wholePicture and not isPartitioned
        {
            try .pictureSlices[index].decodeData()
        }
        else if not .inlineRecon
        {
            if .preparedRbsp.count <= index
            {
                .preparedRbsp.resize(index + 1)
            }

            Core.swap(ref .rbsp, ref .preparedRbsp[index])
        }
    }

    // Gives the partitioned slice that `rbsp` names its intra or its inter residual.
    private mtd addPartition(part: u32)
    {
        var bits: BitReader
        bits.init(.rbsp.toSlice())
        let id    = bits.ue()
        var index = .pictureSlices.count
        while index
        {
            index -= 1
            let slice = ref .pictureSlices[index]
            if not slice.partitions.isUsed or slice.partitions.id != id
            {
                continue
            }

            // The partitions of a redundant slice, which has no other trace, repeat its identifier.
            if slice.partitions.present[part] or (slice.pps!.redundantPicCntPresent and bits.ue() != 0)
            {
                return
            }

            // The bytes stay in place until the end of the picture.
            let slot = index * 2 + part
            if .partitionRbsp.count <= slot
            {
                .partitionRbsp.resize(slot + 1)
            }

            Core.swap(ref .rbsp, ref .partitionRbsp[slot])
            slice.partitions.bits[part]    = bits
            slice.partitions.present[part] = true
            return
        }
    }

    // Returns the slice group of each macroblock of the picture of `slice`, or of each pair of
    // macroblocks when the picture is an adaptive frame, section 8.2.2.8.
    private mtd sliceGroupMap(slice: *const Slice)->[*] const u8 fail
    {
        let field = .interlaced and .secondField ? 1_u64 : 0_u64
        let map   = ref .groupMaps[field]
        if not map.isEmpty()
        {
            if .groupCycles[field] != slice.header.groupCycle
            {
                fail InvalidFormatError{"H.264 slices of one picture disagree on their slice groups"}
            }

            return map.storage()
        }

        let sps   = unwrap .sps
        let width = cast(u64, sps.mbWidth)
        .groupCycles[field] = slice.header.groupCycle
        slice.pps!.groups.map(map, cast(u32, width), slice.header.groupCycle)

        // Each row of units covers two rows of a frame that has no field macroblock.
        if .interlaced and not .isAdaptive and slice.header.structure == StructureFrame
        {
            let unitRows = map.count / width
            map.resize(map.count * 2)
            var row = unitRows * 2
            while row > 1
            {
                row -= 1
                Memory.copy(map.storage() + row * width, map.storage() + (row >> 1) * width, width)
            }
        }

        return map.storage()
    }

    // Reads a parameter set from either a container packet or an Annex B index scan.
    //
    // Returns its identifier, and whether its definition differs from the one in force.
    mtd readParameterSet(nal: [..] const u8, readVuiTiming = false)->struct { id: u32, isNew: bool } fail
        where ends .ppsSet
        where ends .spsSet
    {
        let isNew = not .repeatsParameterSet(nal)
        if (nal[0] & 31) == 8 and isNew and .dropsPictureSet()
        {
            return {0, false}
        }

        let id = (nal[0] & 31) == 7 ? (try .parseSpsNal(readVuiTiming, isNew)) : (try .parsePpsNal(isNew))
        if isNew
        {
            .setsRevision += #wrap 1
        }

        return {id, isNew}
    }

    // Drops the picture set in `rbsp` when it depends on a sequence set the decoder does not have,
    // as the sets for the other views of a multiview stream do. Only a slice that uses it fails.
    private mtd dropsPictureSet()->bool
    {
        var probe: BitReader
        probe.init(.rbsp.toSlice())
        let id    = probe.ue()
        let spsId = probe.ue()
        if probe.overran or id > 255 or spsId > 31 or (spsId < .spsSet.count and .spsSet[spsId].valid)
        {
            return false
        }

        if id < .ppsSet.count
        {
            .ppsSet[id].valid = false
        }

        return true
    }

    // Reports whether a parameter set repeats the one already stored under its identifier. The
    // payload stays in `rbsp`.
    private mtd repeatsParameterSet(nal: [..] const u8)->bool
    {
        unescapeRbsp(ref .rbsp, nal[1 until nal.count])
        let bytes = .rbsp.toSlice()
        var probe: BitReader
        probe.init(bytes)
        if (nal[0] & 31) == 7
        {
            probe.skip(24)
            let id = probe.ue()
            return id < .spsSet.count and
                   .spsSet[id].valid and
                   samePayload(.spsSet[id].payload.toSlice(), bytes)
        }

        let id = probe.ue()
        return id < .ppsSet.count and
               .ppsSet[id].valid and
               samePayload(.ppsSet[id].payload.toSlice(), bytes)
    }

    // Parses one sequence parameter set and stores it under its identifier.
    private mtd parseSpsNal(readVuiTiming, isNew: bool)->u32 fail
    {
        // The identifier sits after the fixed 24-bit profile and level header.
        var probe: BitReader
        probe.init(.rbsp.toSlice())
        probe.skip(24)
        let id = probe.ue()
        if probe.overran or id > 31
        {
            fail InvalidFormatError{"H.264 sequence parameter set is truncated"}
        }

        if not isNew
        {
            return id
        }

        var parsed: Sps
        try parsed.parse(.rbsp.toSlice(), readVuiTiming)
        parsed.cropToContainer(.containerWidth, .containerHeight)
        let first = .firstSps()
        if first and first.separateColourPlanes != parsed.separateColourPlanes
        {
            fail UnsupportedFormatError{"H.264 stream changes whether its colour planes are coded separately"}
        }

        if .spsSet.count <= id
        {
            .spsSet.resize(id + 1)
        }

        parsed.payload.add(.rbsp.toSlice())
        .spsSet[id] = #move parsed

        // A picture set takes its scaling lists from the sequence set in force when it is used.
        for ref pps in .ppsSet where pps.valid and pps.spsId == id
        {
            var renewed: Pps
            var isUsable = true
            discard catch renewed.parse(pps.payload.toSlice(), ref .spsSet[id])
            {
                isUsable = false
            }

            // One written for the replaced sequence set can make no sense with the new one.
            if not isUsable
            {
                pps.valid = false
                continue
            }

            renewed.payload = #move pps.payload
            deref pps       = #move renewed
        }

        return id
    }

    // Parses one picture parameter set and stores it under its identifier.
    private mtd parsePpsNal(isNew: bool)->u32 fail
    {
        var probe: BitReader
        probe.init(.rbsp.toSlice())
        let id = probe.ue()
        if probe.overran or id > 255
        {
            fail InvalidFormatError{"H.264 picture parameter set is truncated"}
        }

        if not isNew
        {
            return id
        }

        let spsId = probe.ue()
        if spsId > 31 or spsId >= .spsSet.count or not .spsSet[spsId].valid
        {
            fail InvalidFormatError{"H.264 picture set references an unknown sequence set"}
        }

        var parsed: Pps
        try parsed.parse(.rbsp.toSlice(), ref .spsSet[spsId])
        if .ppsSet.count <= id
        {
            .ppsSet.resize(id + 1)
        }

        parsed.payload.add(.rbsp.toSlice())
        .ppsSet[id] = #move parsed
        return id
    }

    // Infers the reference frames of the frame numbers a stream skips, section 8.2.5.2. They push
    // older references out as the frames they stand for would have. A sequence that does not allow
    // gaps has lost those frames, and the blocks that predict from them cannot be decoded.
    private mtd fillFrameNumGap(header: *SliceHeader) fail
    {
        let sps         = unwrap .sps
        let maxFrameNum = 1_u32 << sps.log2MaxFrameNum
        if .prevRefFrameNum == Swag.U32.Max or header.frameNum == .prevRefFrameNum
        {
            return
        }

        // Only as many as the reference buffer holds can matter.
        let skipped = (header.frameNum - #wrap .prevRefFrameNum - #wrap 1) & (maxFrameNum - 1)
        let count   = Math.min(skipped, cast(u32, Math.max(sps.maxRefFrames, 1)))
        let isRef   = .isRefPicture
        .isRefPicture = true
        defer .isRefPicture = isRef
        for index in count
        {
            var missing: SliceHeader
            missing.structure = StructureFrame
            missing.frameNum  = (header.frameNum - #wrap (count - index)) & (maxFrameNum - 1)

            // Order counts of type 0 come from the pictures themselves, which these do not have. The
            // lists of B slices do without a frame that was never coded, cannot be known when the
            // frame is lost, and have a leading picture that was left out behind all the others.
            var poc = sps.gapsAllowed ? 0 : SkippedLeadingOrder
            if sps.pocType != 0
            {
                poc = .computePoc(ref missing)
            }
            else
            {
                .fieldPoc = [poc, poc]
            }

            let frame = try .takeFrame()
            frame.prepare(sps.mbWidth, sps.mbHeight, sps.chromaShift(), sps.chromaShiftY(), monochrome: sps.isMonochrome(), bitDepth: sps.bitDepth)
            frame.frameNum     = missing.frameNum
            frame.poc          = poc
            frame.isMissing    = true
            frame.hasLostOrder = sps.pocType == 0 and not sps.gapsAllowed and skipped > .skippedLeading
            .prevRefFrameNum   = missing.frameNum
            if sps.frameMbsOnly
            {
                .slideReferenceWindow(frame)
            }
            else
            {
                .slideInterlacedWindow(frame)
            }
        }
    }

    // Fills the reference buffer with flat pictures for a decode that starts at a gradual refresh.
    //
    // The blocks not refreshed yet predict from them. The stream only lets other blocks of the same
    // kind use the result, and refreshes all of them before the first picture that is shown.
    private mtd seedReferences(frameNum: u32, poc: s32) fail
    {
        let sps = unwrap .sps
        if not sps.frameMbsOnly or sps.separateColourPlanes
        {
            return
        }

        let maxFrameNum = 1_u32 << sps.log2MaxFrameNum
        var distance    = Math.max(sps.maxRefFrames, 1)
        while distance
        {
            let frame = try .takeFrame()
            frame.prepare(sps.mbWidth, sps.mbHeight, sps.chromaShift(), sps.chromaShiftY(), monochrome: sps.isMonochrome(), bitDepth: sps.bitDepth)
            frame.setColorSignal(sps, ref .messages.current)
            frame.setWindow(sps)
            frame.fillFlat()
            frame.frameNum = (frameNum - #wrap distance) & (maxFrameNum - 1)
            frame.poc      = poc - #wrap cast(s32, distance) * 2
            frame.publishParsedRows(frame.progressComplete())
            frame.publishProgress(frame.progressComplete())
            .slideReferenceWindow(frame)
            distance -= 1
        }
    }

    // Returns a frame of the pool that nothing uses.
    private mtd takeFrame()->*Frame fail
    {
        var found: maybe *Frame
        for candidate in .pool where Atomic.get(ref candidate.heldByCaller) == 0 and
                                     Atomic.get(ref candidate.reconstructionHolds) == 0 and
                                     not candidate.isReference()
        {
            found = candidate
            break
        }

        if not found
        {
            if .pool.count >= 34
            {
                fail InvalidFormatError{"H.264 stream holds more frames alive than a valid stream can"}
            }

            let created = Memory.new!{Frame}()
            .pool.add(created)
            found = created
        }

        return found
    }

    // Allocates or reuses a frame for the picture that starts decoding.
    mtd startPicture(frameNum: u32, poc: s32, deferMotionContexts: bool = false) fail
    {
        let sps   = unwrap .sps
        let frame = try .takeFrame()
        frame.prepare(sps.mbWidth, sps.mbHeight, sps.chromaShift(), sps.chromaShiftY(), monochrome: sps.isMonochrome(), bitDepth: sps.bitDepth)
        .messages.startPicture(.isIdrPicture)
        frame.setColorSignal(sps, ref .messages.current)
        frame.setWindow(sps)
        frame.frameNum    = frameNum
        frame.poc         = poc
        .current          = frame
        .currentDecodePoc = poc
        .interlaced       = not sps.frameMbsOnly
        .isAdaptive       = false
        .gridPitch        = .interlaced ? 4_u64 : cast(u64, sps.mbWidth) * 4
        .chromaPitch      = .interlaced ? 2_u64 : cast(u64, sps.mbWidth) * 2
        .fieldContexts.clear()

        // The grids of an interlaced picture end with room for the neighbors a macroblock pair
        // has to compose out of others.
        let mbCount     = cast(u64, sps.mbWidth) * cast(u64, sps.mbHeight)
        let blocks      = (mbCount + (.interlaced ? ComposedMbCount : 0)) * 16
        let chromaCells = sps.isMonochrome() ? 0_u64 : blocks >> (sps.chromaShift() + sps.chromaShiftY())
        if .mbInfo.count != mbCount or .nonZeroLuma.count != blocks or .nonZeroCb.count != chromaCells
        {
            .mbInfo.resize(mbCount)
            .dcFlags.resize(mbCount * 3)
            .intraModes.resize(blocks)
            .nonZeroLuma.resize(blocks)
            .nonZeroCb.resize(chromaCells)
            .nonZeroCr.resize(chromaCells)
            .skipMotion.resize(mbCount)
            .parsedMbs.resize(mbCount)
        }

        if not deferMotionContexts
        {
            .prepareMotionContexts(frame, raster: false)
        }

        // A picture reconstructed after its complete parse keeps every macroblock's coefficients
        // and extra motion regions alive until then, and their addresses have to stay put, so
        // the storage is reserved whole. A picture reconstructed row by row consumes both
        // immediately and uses the slice scratch instead.
        if not .inlineRecon
        {
            .parsedExtraJobs.reserve(mbCount)
            if sps.bitDepth > 8
            {
                .deepResiduals.reserve(mbCount)
            }
            else
            {
                .parsedResiduals.reserve(mbCount)
                if sps.is444()
                {
                    .parsedResiduals444.reserve(mbCount)
                }
                else if sps.is422()
                {
                    .parsedResiduals422.reserve(mbCount)
                }
            }
        }

        .clearPictureMacroblocks()
        .sliceCount       = 0
        .refIdentityCount = 0
        .pictureSlices.clear()
        .groupMaps[0].clear()
        .groupMaps[1].clear()
        .releaseKeptSets()
        .pipelineBandCount = .pipelineSingleSlice and not .interlaced ? Math.min(Swag.workerCount(), ReconstructionBands, cast(u32, sps.mbHeight)) : 0
        .pipelineScheduled = 0
    }

    // While decoding row R, the delayed filter processes R-1 and reads the outer edge in
    // R-2. Later pictures read the separate, full-resolution motion export owned by Frame.
    private mtd prepareMotionContexts(frame: *Frame, raster: bool)
    {
        let rowBlocks = cast(u64, frame.mbWidth) * 16
        var blocks    = rowBlocks * cast(u64, frame.mbHeight) + (.interlaced ? ComposedMbCount * 16 : 0)
        .motionContextMask = Swag.U64.Max
        if raster and frame.chromaShift != 0
        {
            let capacity = Math.roundUpToPowerOf2(rowBlocks * 3)
            if capacity < blocks
            {
                blocks = capacity
                .motionContextMask = capacity - 1
            }
        }

        .motionL0.resize(blocks)
        .motionL1.resize(blocks)
        .codedLuma.resize(blocks)
        .mvdL0.resize(blocks * 2)
        .mvdL1.resize(blocks * 2)
        .directFlags.resize(blocks)
    }

    mtd clearPictureMacroblocks()
    {
        .parsedResiduals.clear()
        .parsedResiduals422.clear()
        .parsedResiduals444.clear()
        .deepResiduals.clear()
        .parsedExtraJobs.clear()

        // A stale slice id would make a mb from the previous picture look like a neighbor.
        for ref info in .mbInfo
        {
            info.sliceId = 0
        }

        .decodedMbs = 0
    }

    // Returns the compact identity of the referenced picture whose order count is `poc`.
    //
    // The loop filter asks whether two blocks predict from the same picture, which the order
    // count answers in four bytes per block per list. One byte answers it just as well once the
    // pictures this one references are numbered, and they are few: this allocates on first use
    // and is called once per reference of a slice, not once per block.
    mtd referenceIdentity(poc: s32)->s8
    {
        for index in .refIdentityCount
        {
            if .refIdentityPoc[index] == poc
            {
                return cast(s8, (index + 1))
            }
        }

        Swag.assert(.refIdentityCount < MaxReferenceIdentities)
        .refIdentityPoc[.refIdentityCount] = poc
        .refIdentityCount += 1
        return cast(s8, .refIdentityCount)
    }

    // Verifies that the parsed slices cover the complete current picture.
    mtd validatePicture() fail
    {
        let sps     = unwrap .sps
        let mbCount = cast(u64, sps.mbWidth) * cast(u64, .current!.mbHeight)
        if .decodedMbs != mbCount
        {
            fail InvalidFormatError{"H.264 access unit does not cover the whole picture"}
        }
    }

    // Applies the reference-picture marking of the finished picture, section 8.2.5.
    private mtd applyMarking(frame: *Frame) fail
    {
        try .markReferences(frame)
        if .isRefPicture
        {
            .prevRefFrameNum = frame.frameNum
        }
    }

    // Marks the finished picture and the references it keeps or drops.
    private mtd markReferences(frame: *Frame) fail
    {
        if .isIdrPicture
        {
            for reference in .shortRefs
            {
                reference.isShortTerm = false
            }

            for reference in .longRefs
            {
                reference.isLongTerm = false
            }

            .shortRefs.clear()
            .longRefs.clear()

            if not .isRefPicture
            {
                return
            }

            if .idrLongTerm
            {
                frame.isLongTerm  = true
                frame.longTermIdx = 0
                .longRefs.add(frame)
            }
            else
            {
                frame.isShortTerm = true
                .shortRefs.insertAt(0, frame)
            }

            return
        }

        if not .isRefPicture
        {
            return
        }

        if .adaptiveMarking
        {
            try .applyMmco(frame)
        }

        if not frame.isLongTerm
        {
            .slideReferenceWindow(frame)
        }
    }

    // Adds a short-term reference: the oldest one leaves when the buffer is full.
    private mtd slideReferenceWindow(frame: *Frame)
    {
        let maxRefs = cast(u64, Math.max(.sps!.maxRefFrames, 1))
        while .shortRefs.count + .longRefs.count >= maxRefs and .shortRefs.count
        {
            let oldest = .shortRefs.back()
            oldest.isShortTerm = false
            discard .shortRefs.popBack()
        }

        frame.isShortTerm = true
        .shortRefs.insertAt(0, frame)
    }

    // Executes the memory-management control operations of the current picture.
    private mtd applyMmco(frame: *Frame) fail
    {
        let maxFrameNum = 1_s32 << .sps!.log2MaxFrameNum
        for operation in .mmcoOps
        {
            switch operation.op
            {
            case 1:
                let wanted = cast(s32, frame.frameNum) - cast(s32, (operation.arg0 + 1))
                for index in .shortRefs.count where .mmcoPicNum(.shortRefs[index], frame, maxFrameNum) == wanted
                {
                    .shortRefs[index].isShortTerm = false
                    .shortRefs.removeAtOrdered(index)
                    break
                }

            case 2:
                for index in .longRefs.count where .longRefs[index].longTermIdx == cast(s32, operation.arg0)
                {
                    .longRefs[index].isLongTerm = false
                    .longRefs.removeAtOrdered(index)
                    break
                }

            case 3:
                let wanted = cast(s32, frame.frameNum) - cast(s32, (operation.arg0 + 1))
                for index in .shortRefs.count where .mmcoPicNum(.shortRefs[index], frame, maxFrameNum) == wanted
                {
                    let moved = .shortRefs[index]
                    .shortRefs.removeAtOrdered(index)
                    moved.isShortTerm = false
                    .unmarkLongIndex(cast(s32, operation.arg1))
                    moved.isLongTerm  = true
                    moved.longTermIdx = cast(s32, operation.arg1)
                    .insertLong(moved)
                    break
                }

            case 4:
                let maxIdx = cast(s32, operation.arg0) - 1
                var index  = 0_u64
                while index < .longRefs.count
                {
                    if .longRefs[index].longTermIdx > maxIdx
                    {
                        .longRefs[index].isLongTerm = false
                        .longRefs.removeAtOrdered(index)
                        continue
                    }

                    index += 1
                }

            case 5:
                for reference in .shortRefs
                {
                    reference.isShortTerm = false
                }

                for reference in .longRefs
                {
                    reference.isLongTerm = false
                }

                .shortRefs.clear()
                .longRefs.clear()
                .resetOrderAfterMarking(.pictureSlices[0].header.deltaPocBottom)
                frame.frameNum = 0
                frame.poc      = 0

            case 6:
                .unmarkLongIndex(cast(s32, operation.arg0))
                frame.isLongTerm  = true
                frame.longTermIdx = cast(s32, operation.arg0)
                .insertLong(frame)

            default:
                fail InvalidFormatError{"H.264 slice carries an unknown reference marking operation"}
            }
        }
    }

    // Returns the picture number of a short-term reference relative to the current picture.
    private mtd const mmcoPicNum(reference, frame: *Frame, maxFrameNum: s32)->s32
    {
        let wrap = cast(s32, reference.frameNum) > cast(s32, frame.frameNum) ? cast(s32, reference.frameNum) - maxFrameNum : cast(s32, reference.frameNum)
        return wrap
    }

    // Removes any long-term reference already using `index`.
    private mtd unmarkLongIndex(index: s32)
    {
        for position in .longRefs.count where .longRefs[position].longTermIdx == index
        {
            .longRefs[position].isLongTerm = false
            .longRefs.removeAtOrdered(position)
            break
        }
    }

    // Inserts a long-term reference keeping the list sorted by index.
    mtd insertLong(frame: *Frame)
        where .longRefs keeps frame
        where ends .longRefs
    {
        for position in .longRefs.count where .longRefs[position].longTermIdx > frame.longTermIdx
        {
            .longRefs.insertAt(position, frame)
            return
        }

        .longRefs.add(frame)
    }

    // Returns the order count of the field or frame a header starts, out of its two fields'.
    #[Swag.Inline]
    private mtd const headerPoc(header: *SliceHeader)->s32
    {
        switch header.structure
        {
        case StructureTop:    return .fieldPoc[0]
        case StructureBottom: return .fieldPoc[1]
        default: return Math.min(.fieldPoc[0], .fieldPoc[1])
        }
    }

    // Whether the marking just parsed restarts the picture order and the frame numbers.
    mtd const resetsOrder()->bool
    {
        for operation in .mmcoOps where operation.op == 5
        {
            return true
        }

        return false
    }

    // MMCO 5 rebases both fields against their minimum. Type 0 uses the rebased
    // top field of this frame as the next reference's previous LSB.
    mtd resetOrderAfterMarking(deltaPocBottom: s32)
    {
        .prevPocMsb         = 0
        .prevPocLsb         = Math.max(0, -deltaPocBottom)
        .prevFrameNum       = 0
        .prevFrameNumOffset = 0
    }

    // Computes the picture order count of the picture a slice header starts, section 8.2.1.
    mtd computePoc(header: *SliceHeader)->s32
    {
        let sps         = unwrap .sps
        let maxFrameNum = 1_s32 << sps.log2MaxFrameNum
        let frameNum    = cast(s32, header.frameNum)

        switch sps.pocType
        {
        case 0:
            let maxLsb = 1_s32 << sps.log2MaxPocLsb
            let lsb    = cast(s32, header.pocLsb)
            var msb    = .prevPocMsb
            if header.isIdr
            {
                msb         = 0
                .prevPocLsb = 0
            }

            if lsb < .prevPocLsb and .prevPocLsb - lsb >= maxLsb / 2
            {
                msb += maxLsb
            }
            else if lsb > .prevPocLsb and lsb - .prevPocLsb > maxLsb / 2
            {
                msb -= maxLsb
            }

            let top    = msb + lsb
            let bottom = top + header.deltaPocBottom
            if .isRefPicture
            {
                .prevPocMsb = msb
                .prevPocLsb = lsb
            }

            .fieldPoc = [top, bottom]
            return .headerPoc(header)

        case 1:
            var frameNumOffset = 0_s32
            if not header.isIdr
            {
                frameNumOffset = .prevFrameNumOffset
                if cast(s32, .prevFrameNum) > frameNum
                {
                    frameNumOffset += maxFrameNum
                }
            }

            .prevFrameNumOffset = frameNumOffset
            .prevFrameNum       = header.frameNum

            let cycleCount  = cast(s32, .sps.pocCycle.count)
            var absFrameNum = frameNumOffset + frameNum
            if not cycleCount
            {
                absFrameNum = 0
            }
            else if not .isRefPicture and absFrameNum > 0
            {
                absFrameNum -= 1
            }

            var expectedDelta = 0_s64
            for offset in sps.pocCycle
            {
                expectedDelta += offset
            }

            var expected = 0_s64
            if absFrameNum > 0
            {
                let cycles  = (absFrameNum - 1) / cycleCount
                let inCycle = (absFrameNum - 1) % cycleCount
                expected = cast(s64, cycles) * expectedDelta
                for index in cast(u64, inCycle) + 1
                {
                    expected += .sps.pocCycle[index]
                }
            }

            if not .isRefPicture
            {
                expected += sps.offsetForNonRefPic
            }

            // Far below any real count, so that the difference of two counts stays exact.
            let top = cast(s32, Math.clamp(expected + header.deltaPoc0, -0x3000_0000_s64, 0x3000_0000_s64))
            .fieldPoc = [top, top + sps.offsetForTopToBottom + header.deltaPoc1]
            return .headerPoc(header)

        case 2:
            var frameNumOffset = 0_s32
            if not header.isIdr
            {
                frameNumOffset = .prevFrameNumOffset
                if cast(s32, .prevFrameNum) > frameNum
                {
                    frameNumOffset += maxFrameNum
                }
            }

            .prevFrameNumOffset = frameNumOffset
            .prevFrameNum       = header.frameNum

            let base = 2 * (frameNumOffset + frameNum)
            let poc  = .isRefPicture ? base : base - 1
            .fieldPoc = [poc, poc]
            return poc
        }

        return 0
    }
}

private func samePayload(a, b: [..] const u8)->bool => a.count == b.count and Memory.compare(a.buffer, b.buffer, a.count) == 0
