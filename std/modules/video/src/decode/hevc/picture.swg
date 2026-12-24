//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns access units, picture lifetime, slice segment data, and entropy synchronization.
//
#global namespace Hevc
#global internal

using Core, Core.Errors

// The row below sets this bit in the published column count before waiting.
private const WppWaiting = 0x8000_0000_u32

// One independently entropy-coded wavefront row.
//
// The row borrows all picture-wide storage from `owner`, while `worker` owns the arithmetic,
// prediction, coefficient, and transform scratch that makes reconstruction independent. HEVC
// lets a row advance once the row above is two coding tree blocks ahead.
#[Swag.ReflectPublic]
private struct WppRowJob
{
    using base:    Swag.Task
    owner:         maybe *Decoder
    worker:        maybe *Decoder
    bounds:        maybe [*] const u64
    jobs:          maybe [*] WppRowJob
    progress:      maybe [*] u32
    states:        maybe [*] CabacState
    events:        maybe [*] Sync.Event
    failed:        maybe *u32
    row:           u32
    rowCount:      u32
    width:         u32
    nextScheduled: bool
    errorText:     String
}

impl Decoder
{
    // Reads one network abstraction layer unit, clause 7.3.1.
    //
    // A unit that carries coded picture data starts a picture when it says so, and continues the
    // one already open otherwise. `payload` still carries the two-byte unit header.
    mtd readNalUnit(payload: [..] const u8)->bool fail => try .readNalUnitMode(payload, false)

    // Reads one unit while leaving a coded picture's entropy data for a frame owner.
    mtd prepareNalUnit(payload: [..] const u8)->bool fail => try .readNalUnitMode(payload, true)

    private mtd readNalUnitMode(payload: [..] const u8, deferPicture: bool)->bool fail
    {
        // The end-of-sequence and end-of-bitstream units are a header and nothing else.
        if payload.count < 2
        {
            fail InvalidFormatError{"HEVC network abstraction layer unit is truncated"}
        }

        if (payload[0] & 0x80) != 0
        {
            fail InvalidFormatError{"HEVC network abstraction layer unit sets the forbidden bit"}
        }

        let layerId         = (cast(u32, payload[0] & 1) << 5) | cast(u32, (payload[1] >> 3) & 0x1F)
        let temporalIdPlus1 = cast(u32, payload[1] & 7)

        // A decoder of the base layer ignores the units of every other one, clause 7.4.2.2.
        if layerId
        {
            return false
        }

        if not temporalIdPlus1
        {
            fail InvalidFormatError{"HEVC NAL unit needs a positive temporal_id_plus1"}
        }

        let nalType    = cast(u32, (payload[0] >> 1)) & 0x3F
        let temporalId = temporalIdPlus1 - 1
        let body       = payload[2 until payload.count]

        switch nalType
        {
        case NalVps:
            return false

        case NalSps, NalPps:

            // The filters of an open picture still read its sets, which this one may replace.
            if .current
            {
                let size = cast(u32, payload.count)
                .waitingSets.add([cast(u8, size >> 24), cast(u8, (size >> 16) & 0xFF), cast(u8, (size >> 8) & 0xFF), cast(u8, size & 0xFF)])
                .waitingSets.add(payload)
                return false
            }

            try .installWaitingSets()
            discard try .readParameterSet(nalType, body)
            return false

        case NalPrefixSei:
            .messages.readUnit(body)
            return false

        case NalAud, NalEos, NalEob, NalFillerData, NalSuffixSei:
            return false
        }

        if not isVideoCodingNal(nalType)
        {
            return false
        }

        return try .decodeSliceSegment(body, nalType, temporalId, deferPicture)
    }

    // Installs the sets that arrived while the previous picture was open.
    private mtd installWaitingSets() fail
    {
        if not .waitingSets.count
        {
            return
        }

        var units: Array!{u8}
        Core.swap(ref units, ref .waitingSets)
        let data   = units.toSlice()
        var offset = 0_u64
        while offset < data.count
        {
            let size = (cast(u64, data[offset]) << 24) |
                       (cast(u64, data[offset + 1]) << 16) |
                       (cast(u64, data[offset + 2]) << 8) |
                       cast(u64, data[offset + 3])
            let unit = data[offset + 4 until offset + 4 + size]
            offset += 4 + size
            discard try .readParameterSet(cast(u32, (unit[0] >> 1)) & 0x3F, unit[2 until size])
        }
    }

    // Decodes one slice segment, clauses 7.3.6.1 and 7.3.8.1.
    //
    // Returns whether the unit started a new picture, which is what tells the caller a picture
    // finished before it.
    private mtd decodeSliceSegment(body: [..] const u8, nalType, temporalId: u32, deferPicture: bool)->bool fail
    {
        // A caller feeding units one at a time takes the picture that just closed from here; one
        // feeding whole access units closed it already.
        if body.count and body[0] & 0x80 != 0
        {
            .finishedFrame = try .finishPicture()
            try .installWaitingSets()
        }

        unescapeRbsp(ref .rbsp, body)
        var reader: BitReader
        reader.init(.rbsp.toSlice())

        // The picture parameter set is needed to read the rest of the header, and its identifier
        // is the second field, so a first pass reads just enough to resolve it.
        let firstInPicture = reader.bit() != 0
        if isIrapNal(nalType)
        {
            discard reader.bit()
        }

        let ppsId = reader.ue()
        if ppsId >= 64 or not .pps[ppsId].valid
        {
            fail InvalidFormatError{"HEVC slice names a picture parameter set that was not received"}
        }

        let pps = ref .pps[ppsId]
        let sps = .sequenceOf(pps)
        if not sps
        {
            fail InvalidFormatError{"HEVC picture parameter set names a sequence that was not received"}
        }

        if (.lumaOnly or (.monochromeStillOnly and not sps.chromaArrayType)) and (deferPicture or not isIrapNal(nalType))
        {
            fail UnsupportedFormatError{"HEVC luma-only decoding requires an independently coded still"}
        }

        reader.init(.rbsp.toSlice())
        var header: SliceHeader
        try header.read(ref reader, sps, pps, nalType, ref .previousHeader)
        header.nalType    = nalType
        header.temporalId = temporalId

        if isIrapNal(nalType) and header.sliceType != SliceTypeI
        {
            fail InvalidFormatError{"HEVC random access picture contains an inter slice"}
        }

        var started = false
        if firstInPicture
        {
            try .startPicture(sps, pps, ref header, nalType)
            started = true
        }
        else if not .current
        {
            // A picture whose first segment was lost cannot be reconstructed.
            fail InvalidFormatError{"HEVC slice segment continues a picture that was never started"}
        }
        else if sps != .activeSps or pps != .activePps
        {
            fail InvalidFormatError{"HEVC slice segments of one picture name different parameter sets"}
        }

        if not header.dependent
        {
            .previousHeader = header
            .sliceAddrRs    = header.segmentAddress
            .sliceIndex     = cast(u32, .sliceParams.count)
            .sliceParams.add(SliceDeblock{header.deblockingDisabled, header.loopFilterAcrossSlices, cast(s8, header.betaOffsetDiv2), cast(s8, header.tcOffsetDiv2), [pps.cbQpOffset, pps.crQpOffset]})
        }

        .header = header
        .header.sliceAddress = .sliceAddrRs
        .header.initType     = .initTypeOf(ref header)

        if not header.dependent
        {
            try .applyReferencePictureSet(ref header, sps)
            .sliceParams[.sliceIndex].refPoc      = .refList.poc
            .sliceParams[.sliceIndex].refLongTerm = .refList.longTerm
        }

        if deferPicture
        {
            .preparedBody.clear()
            .preparedBody.add(body)
            .preparedHeaderBit = reader.bitPos
            .preparedPicture   = true
            return started
        }

        try .awaitReferencePictures()
        try .decodeSliceData(ref reader, body, sps, pps)
        return started
    }

    // Completes the picture header published by [[prepareNalUnit]].
    mtd decodePreparedPicture()->maybe *Frame fail
        where ends .saoLines
        where ends .saoRuns
    {
        if not .preparedPicture
        {
            return null
        }

        var reader: BitReader
        reader.bitPos    = .preparedHeaderBit
        .preparedPicture = false
        .rowFiltering    = .publishRowProgress and not .activePps!.tilesEnabled
        if not .rowFiltering
        {
            try .awaitReferencePictures()
        }

        try .decodeSliceData(ref reader, .preparedBody.toSlice(), unwrap .activeSps, unwrap .activePps)
        return try .finishPicture()
    }

    // Publishes failure so pictures already prepared from this one never wait forever.
    mtd failPreparedPicture()
    {
        .preparedPicture = false
        if .current
        {
            .current.publishProgress(FrameProgressFailed)
            .current = null
        }
    }

    // Waits until every picture this slice predicts from is complete.
    //
    // A single-lane decoder observes completed references immediately. Frame-threaded streams
    // can publish prediction state before reconstruction, so their later lanes wait here instead
    // of reading a reference plane while its owner is still writing it.
    private mtd awaitReferencePictures() fail
    {
        for list in ListCount
        {
            for index in .refList.count[list]
            {
                let frame = .refList.frames[list, index]
                if not frame
                {
                    continue
                }

                if frame.waitProgress(frame.progressComplete()) == FrameProgressFailed
                {
                    fail InvalidFormatError{"HEVC inter block has no decoded reference picture"}
                }
            }
        }
    }

    // Returns the context initialization type of one slice, equation 9-7.
    private mtd const initTypeOf(header: *const SliceHeader)->u32
    {
        if header.sliceType == SliceTypeI
        {
            return 0
        }

        if header.sliceType == SliceTypeP
        {
            return header.cabacInitFlag ? 2 : 1
        }

        return header.cabacInitFlag ? 1 : 2
    }

    // Opens a new picture and prepares every per-picture table, clause 8.1.3.
    private mtd startPicture(sps: *const Sps, pps: *const Pps, header: *const SliceHeader, nalType: u32) fail
    {
        try .activate(sps, pps)

        .updatePictureOrder(nalType, header.temporalId, header.pocLsb, sps)

        let frame = .acquireFrame()
        if not frame
        {
            fail InvalidFormatError{"HEVC decoded picture buffer has no free picture"}
        }

        frame.prepare(sps, monochrome: sps.chromaArrayType == 0 or .lumaOnly)
        frame.poc          = .pocValue
        frame.marking      = .ShortTerm
        frame.outputNeeded = header.picOutputFlag and not (isRaslNal(nalType) and .raslSuppressed)
        frame.isIrap       = isIrapNal(nalType)
        frame.noRaslOutput = .noRaslOutput
        try .holdReference(frame, .ShortTerm)
        .current = frame
        .messages.startPicture(frame.isIrap and frame.noRaslOutput)
        .messages.current.apply(ref frame.color)

        .rowFiltering    = false
        .filteredRows    = 0
        .offsetRows      = 0
        .extendedLines   = 0
        .collocatedRows  = 0
        .offsetRowActive = [false, false, false]

        .sliceParams.clear()
        .sliceIndex           = 0
        .sliceAddrRs          = 0
        .saoUsed              = false
        .ctbAddrTs            = 0
        .usesMissingReference = false
        .firstPicture         = false

        let blocks = cast(u64, .gridWidth) * cast(u64, .gridHeight)
        Memory.set(.predMode.storage(), ModeInter, blocks)
        Memory.set(.intraModeY.storage(), IntraDc, blocks)
        Memory.set(.ctDepth.storage(), 0, blocks)
        Memory.set(.skipFlag.storage(), 0, blocks)
        Memory.set(.cbfLuma.storage(), 0, blocks)
        Memory.set(.edgeFlags.storage(), 0, blocks)
        Memory.set(.qpY.storage(), 0, blocks)

        if sps.saoEnabled
        {
            .sao.resize(cast(u64, sps.sizeInCtbs))
            for index in cast(u64, sps.sizeInCtbs)
            {
                .sao[index] = {}
            }
        }

        .ctbSliceIndex.resize(cast(u64, sps.sizeInCtbs))
        Memory.set(.ctbSliceAddr.storage(), 0, cast(u64, sps.sizeInCtbs) * #sizeof(u32))
        Memory.set(.ctbSliceIndex.storage(), 0, cast(u64, sps.sizeInCtbs) * #sizeof(u32))
    }

    // Finishes the open picture: loop filters, edge extension, and publication.
    //
    // Returns the picture that finished, or nothing when none was open.
    mtd finishPicture()->maybe *Frame fail
        where ends .saoLines
        where ends .saoRuns
    {
        let frame = .current
        if not frame
        {
            return null
        }

        if .ctbAddrTs != .activeSps!.sizeInCtbs
        {
            fail InvalidFormatError{"HEVC slice segments do not cover the whole picture"}
        }

        if .usesMissingReference
        {
            fail InvalidFormatError{"HEVC inter block refers to a picture that was never decoded"}
        }

        if .rowFiltering
        {
            // The rows were predicted from reference rows as those became final. What became of
            // each reference as a whole is checked here, before this picture says it is complete.
            defer .rowFiltering = false
            try .awaitReferencePictures()
            .storeCollocatedMotion()
            .advanceRowFilters(.activeSps.heightInCtbs, final: true)
            frame.extendRows(.extendedLines, frame.height)
        }
        else
        {
            .deblockPicture()
            .applySampleAdaptiveOffset()
            .storeCollocatedMotion()
            frame.extendRows(0, frame.height)
        }

        // The first published rows already carried the top padding. Later lanes can read it
        // now, and only the bottom padding has to wait until the whole picture is final.
        frame.extendBorders(includeTop: not .extendedLines)
        frame.publishProgress(frame.progressComplete())
        .current = null
        return frame
    }

    // Takes note that the first `decodedRows` coding tree block rows are decoded: stores their
    // collocated motion, filters the rows that no later block predicts from, and publishes them.
    private mtd completeDecodedRows(decodedRows: u32)
    {
        let sps   = unwrap .activeSps
        let frame = unwrap .current
        let lines = Math.min(decodedRows << sps.ctbLog2Size, sps.height)
        .storeCollocatedMotion(Math.min((lines + (1 << ColMotionLog2) - 1) >> ColMotionLog2, frame.colHeight))
        .advanceRowFilters(decodedRows, final: false)
    }

    // Filters every row that `decodedRows` decoded rows make final, clauses 8.7.2 and 8.7.3.
    //
    // Intra prediction reads the unfiltered row above, so a row is deblocked once the row below
    // it is decoded. The offset pass reads one deblocked line of the row below, whose top edge is
    // filtered with that row, so it runs one row further behind. The order every sample sees is
    // the order of the whole picture: vertical edges, horizontal edges, offsets.
    private mtd advanceRowFilters(decodedRows: u32, final: bool)
    {
        let sps        = unwrap .activeSps
        let frame      = unwrap .current
        let deblockEnd = final ? decodedRows : Math.max(decodedRows, 1) - 1
        while .filteredRows < deblockEnd
        {
            .deblockCtbRow(.filteredRows)
            .filteredRows += 1
        }

        let offsetEnd = final ? decodedRows : Math.max(.filteredRows, 1) - 1
        while .offsetRows < offsetEnd
        {
            .applySaoCtbRow(.offsetRows)
            .offsetRows += 1
        }

        let lines = Math.min(.offsetRows << sps.ctbLog2Size, sps.height)
        if final or Frame.progressOfLines(lines) <= Frame.progressOfLines(.extendedLines)
        {
            return
        }

        frame.extendRows(.extendedLines, lines)
        if not .extendedLines
        {
            frame.extendTopBorder()
        }

        .extendedLines = lines
        frame.publishProgress(Frame.progressOfLines(lines))
    }

    // Finishes a still that neither publishes reference padding nor exports collocated motion.
    mtd finishStillPicture()->maybe *Frame fail
        where ends .saoLines
        where ends .saoRuns
    {
        let frame = .current
        if not frame
        {
            return null
        }

        if .ctbAddrTs != .activeSps!.sizeInCtbs
        {
            fail InvalidFormatError{"HEVC still picture does not decode its complete grid"}
        }

        if .usesMissingReference
        {
            fail InvalidFormatError{"HEVC still picture predicts from a picture its item does not hold"}
        }

        .deblockPicture()
        .applySampleAdaptiveOffset()
        .current = null
        return frame
    }

    // Copies the motion of the finished picture into the grid later pictures read, clause 8.5.3.2.8.
    //
    // Rows up to `endRow` of that grid are stored, starting after the ones already there.
    private mtd storeCollocatedMotion(endRow: u32 = Swag.U32.Max)
    {
        let frame = unwrap .current
        let step  = 1_u32 << (ColMotionLog2 - MinBlockLog2)
        let first = .collocatedRows
        .collocatedRows = Math.max(first, Math.min(endRow, frame.colHeight))

        for row in first until .collocatedRows
        {
            for column in frame.colWidth
            {
                let block  = cast(u64, (row * step)) * cast(u64, .gridWidth) + cast(u64, (column * step))
                let source = ref .motion[block]
                let slice  = ref .sliceParams[.sliceOfBlock(block)]

                // An intra block stores no motion, so its place holds that of an earlier picture.
                var record: ColMotion
                record.predFlags = .predMode[block] == ModeIntra ? 0_u8 : source.predFlags
                for list in ListCount
                {
                    if (cast(u32, record.predFlags) & (1_u32 << list)) == 0
                    {
                        continue
                    }

                    record.mv[list, 0] = source.mv[list, 0]
                    record.mv[list, 1] = source.mv[list, 1]

                    let index = cast(u32, source.refIdx[list])
                    record.refPoc[list] = slice.refPoc[list, index]
                    if slice.refLongTerm[list, index]
                    {
                        record.longTermRef |= cast(u8, (1_u32 << list))
                    }
                }

                frame.colMotion[cast(u64, row) * cast(u64, frame.colWidth) + cast(u64, column)] = record
            }
        }
    }

    // Decodes the coding tree units of one slice segment, clause 7.3.8.1.
    private mtd decodeSliceData(reader: *BitReader, body: [..] const u8, sps: *const Sps, pps: *const Pps) fail
    {
        if .ctbRsToTs[.header.segmentAddress] != .ctbAddrTs
        {
            fail InvalidFormatError{"HEVC slice segment does not start where the one before it ends"}
        }

        // The slice data starts on the byte boundary the header ended at.
        let headerBytes  = reader.bitPos >> 3
        let escapedStart = escapedOffsetOf(body, headerBytes)
        if escapedStart >= body.count
        {
            fail InvalidFormatError{"HEVC slice segment carries no data"}
        }

        let data = body[escapedStart until body.count]

        // Every entry point splits the data into a substream of its own.
        var escapedBounds: Array!{u64}
        escapedBounds.add(0)
        var running = 0_u64
        for offset in .header.entryPointOffsets
        {
            running += cast(u64, offset)
            if running >= data.count
            {
                fail InvalidFormatError{"HEVC slice entry point runs past the end of its segment"}
            }

            escapedBounds.add(running)
        }

        var bounds: Array!{u64}
        unescapeRbspWithBounds(ref .rbsp, data, escapedBounds.toSlice(), ref bounds)
        bounds.add(.rbsp.count)

        // A complete untiled WPP picture has one independently coded substream per coding tree
        // block row. Decode those rows concurrently; less regular slice layouts keep the exact
        // sequential path below.
        if pps.entropyCodingSync and
           not pps.tilesEnabled and
           not .header.dependent and
           not .header.segmentAddress and
           sps.widthInCtbs >= 2 and
           bounds.count == cast(u64, sps.heightInCtbs) + 1 and
           not .header.cuChromaQpOffsetEnabled and
           .allowWavefrontWorkers and
           not .rowFiltering and
           Swag.workerCount() > 1
        {
            try .decodeWavefrontRows(ref bounds, sps)
            return
        }

        var substream = 0_u64
        .ctbAddrTs = .ctbRsToTs[.header.segmentAddress]
        .ctbAddrRs = .header.segmentAddress

        // The quantization parameter predictor restarts at the first group of a slice, of a tile,
        // and of a coding tree block row under wavefront processing, clause 8.6.1. A dependent
        // segment continues the slice it belongs to, so only the other two apply to it.
        let startsRow  = pps.entropyCodingSync and .columnInTile(.ctbAddrRs, sps, pps) == 0
        let startsTile = pps.tilesEnabled and (.ctbAddrTs == 0 or .tileId[.ctbAddrTs] != .tileId[.ctbAddrTs - 1])
        if not .header.dependent or startsRow or startsTile
        {
            .currentQp    = .header.sliceQp
            .qpYPred      = .header.sliceQp
            .qpYPrev      = .header.sliceQp
            .cuQpDeltaVal = 0
        }

        // The chroma offsets last until a unit states others, or the slice ends.
        if not .header.dependent
        {
            .cuChromaQpOffset = [0, 0]
        }

        // A segment that starts a coding tree block row resumes the wavefront rather than the
        // slice, so the row decision comes before the dependent-segment one, clause 9.3.1.
        .claimCodingTreeBlock()
        try .startSubstream(ref substream, ref bounds)
        if startsRow and
           .wppState.valid and
           .aboveRightAvailable(.ctbAddrRs, sps)
        {
            .cabac.restore(ref .wppState)
        }
        else if .header.dependent and .dependentState.valid and not startsRow and not startsTile
        {
            .cabac.restore(ref .dependentState)
        }
        else
        {
            .cabac.initContexts(.header.initType, .header.sliceQp, pps.extendedContexts)
        }

        for
        {
            if .ctbAddrTs >= sps.sizeInCtbs
            {
                fail InvalidFormatError{"HEVC slice segment runs past the end of its picture"}
            }

            try .codingTreeUnit()

            // Wavefront processing resumes the next row of a tile from the adaptation this one reached
            // at its second block, clause 9.3.2.4.
            if pps.entropyCodingSync and .columnInTile(.ctbAddrRs, sps, pps) == 1
            {
                .cabac.save(ref .wppState)
            }

            let endOfSlice = .cabac.terminate() != 0
            if .cabac.hasOverrun()
            {
                fail InvalidFormatError{"HEVC slice segment data is truncated"}
            }

            .ctbAddrTs += 1
            if .rowFiltering and .ctbAddrTs % sps.widthInCtbs == 0
            {
                .completeDecodedRows(.ctbAddrTs / sps.widthInCtbs)
            }

            if .ctbAddrTs < sps.sizeInCtbs
            {
                .claimCodingTreeBlock()
            }

            if endOfSlice
            {
                .cabac.save(ref .dependentState)
                break
            }

            if .ctbAddrTs >= sps.sizeInCtbs
            {
                fail InvalidFormatError{"HEVC slice segment does not end inside its picture"}
            }

            let nextRs  = .ctbTsToRs[.ctbAddrTs]
            let newTile = pps.tilesEnabled and .tileId[.ctbAddrTs] != .tileId[.ctbAddrTs - 1]
            let newRow  = pps.entropyCodingSync and .columnInTile(nextRs, sps, pps) == 0
            if not newTile and not newRow
            {
                continue
            }

            // A new substream restarts the arithmetic engine on its own bytes.
            .claimCodingTreeBlock()
            try .startSubstream(ref substream, ref bounds)
            if newTile
            {
                .cabac.initContexts(.header.initType, .header.sliceQp, pps.extendedContexts)
            }
            else if .wppState.valid and .aboveRightAvailable(nextRs, sps)
            {
                .cabac.restore(ref .wppState)
            }
            else
            {
                .cabac.initContexts(.header.initType, .header.sliceQp, pps.extendedContexts)
            }

            .qpYPrev      = .header.sliceQp
            .cuQpDeltaVal = 0
        }
    }

    // Returns how many coding tree blocks of its tile a block has on its left.
    #[Swag.Inline]
    private mtd const columnInTile(ctbAddrRs: u32, sps: *const Sps, pps: *const Pps)->u32
    {
        let column = ctbAddrRs % sps.widthInCtbs
        if not pps.tilesEnabled
        {
            return column
        }

        return column - pps.colBoundary[.tileId[.ctbRsToTs[ctbAddrRs]] % pps.numTileColumns]
    }

    // Records which slice the coding tree block about to be decoded belongs to.
    //
    // Availability is answered from this, and the wavefront decision asks about the block above
    // and to the right before the block itself is decoded, so it is claimed first.
    private mtd claimCodingTreeBlock()
    {
        .ctbAddrRs = .ctbTsToRs[.ctbAddrTs]
        .ctbSliceAddr[.ctbAddrRs]  = .sliceAddrRs
        .ctbSliceIndex[.ctbAddrRs] = .sliceIndex
    }

    // Reports whether the block above and to the right of a coding tree block was decoded, which
    // is what decides whether a wavefront row resumes or restarts.
    private mtd const aboveRightAvailable(ctbAddrRs: u32, sps: *const Sps)->bool
    {
        let ctbX = ctbAddrRs % sps.widthInCtbs
        let ctbY = ctbAddrRs / sps.widthInCtbs
        if not ctbY or ctbX + 1 >= sps.widthInCtbs
        {
            return false
        }

        let x = cast(s32, ((ctbX + 1) << sps.ctbLog2Size))
        let y = cast(s32, ((ctbY - 1) << sps.ctbLog2Size))
        return .isAvailable(cast(s32, (ctbX << sps.ctbLog2Size)), cast(s32, (ctbY << sps.ctbLog2Size)), x, y)
    }

    // Points the arithmetic decoder at the next substream of the slice segment.
    //
    // A segment states one entry point per substream it contains, so running out of them means
    // the segment and its entry points disagree about where its rows begin.
    private mtd startSubstream(substream: *u64, bounds: *Array!{u64}) fail
    {
        let index = deref substream
        deref substream = index + 1
        if index + 1 >= bounds.count
        {
            fail InvalidFormatError{"HEVC slice segment has fewer entry points than substreams"}
        }

        let first = bounds[index]
        let last  = bounds[index + 1]
        if last <= first
        {
            fail InvalidFormatError{"HEVC slice segment substream is empty"}
        }

        try .cabac.start(.rbsp.storage() + first, last - first)
    }

    // Decodes a full-picture wavefront slice using one private scratch decoder per row.
    private mtd decodeWavefrontRows(bounds: *Array!{u64}, sps: *const Sps) fail
    {
        let rowCount = sps.heightInCtbs
        let width    = sps.widthInCtbs

        var jobs:     Array!{WppRowJob}
        var progress: Array!{u32}
        var states:   Array!{CabacState}
        jobs.resize(rowCount)
        progress.resize(rowCount)
        states.resize(rowCount)

        .ensureWavefrontWorkers(rowCount)
        let workers = unwrap .wavefrontWorkers
        let events  = unwrap .wavefrontEvents
        defer
        {
            for row in rowCount
            {
                .detachWavefrontWorker(ref workers[row])
            }
        }

        // The failure path broadcasts to every row, including those that never waited.
        defer #fail
        {
            for row in rowCount
            {
                events[row].reset()
            }
        }

        for row in rowCount
        {
            .prepareWavefrontWorker(ref workers[row])
        }

        var failed = 0_u32
        for row in rowCount
        {
            let job = ref jobs[row]
            job.owner    = me
            job.worker   = ref workers[row]
            job.bounds   = bounds.buffer
            job.jobs     = jobs.buffer
            job.progress = progress.buffer
            job.states   = states.buffer
            job.events   = events
            job.failed   = ref failed
            job.row      = row
            job.rowCount = rowCount
            job.width    = width
        }

        submitWppRow(ref jobs[0])

        for index in rowCount
        {
            jobs[index].wait()
        }

        for index in rowCount
        {
            if jobs[index].errorText.length
            {
                fail InvalidFormatError{Errors.mkString(jobs[index].errorText.toString())}
            }

            .saoUsed = .saoUsed or workers[index].saoUsed
            .usesMissingReference = .usesMissingReference or workers[index].usesMissingReference
        }

        workers[rowCount - 1].cabac.save(ref .dependentState)
        .ctbAddrTs = sps.sizeInCtbs
        .ctbAddrRs = sps.sizeInCtbs - 1
    }

    // Keep each row's decoder and event warm while the frame owner sees the same row count.
    private mtd ensureWavefrontWorkers(rows: u32)
    {
        if rows == .wavefrontRowCount
        {
            return
        }

        .releaseWavefrontWorkers()
        let workers = cast([*] Decoder, Memory.alloc(cast(u64, rows) * #sizeof(Decoder)))
        let events  = cast([*] Sync.Event, Memory.alloc(cast(u64, rows) * #sizeof(Sync.Event)))
        Swag.init(workers, rows)
        Swag.init(events, rows)
        for row in rows
        {
            events[row].init()
        }

        .wavefrontWorkers  = workers
        .wavefrontEvents   = events
        .wavefrontRowCount = rows
    }

    mtd releaseWavefrontWorkers()
        where ends .wavefrontEvents
        where ends .wavefrontWorkers
    {
        let rows = .wavefrontRowCount
        if not rows
        {
            return
        }

        Swag.drop(.wavefrontEvents, rows)
        Memory.free(.wavefrontEvents, cast(u64, rows) * #sizeof(Sync.Event))
        Swag.drop(.wavefrontWorkers, rows)
        Memory.free(.wavefrontWorkers, cast(u64, rows) * #sizeof(Decoder))
        .wavefrontWorkers  = null
        .wavefrontEvents   = null
        .wavefrontRowCount = 0
    }

    // Gives a row decoder borrowed views of the picture-wide arrays. Its own fixed scratch and
    // arithmetic reader stay private, so concurrently reconstructed rows never share temporaries.
    private mtd prepareWavefrontWorker(worker: *Decoder)
    {
        worker.activeSps   = .activeSps
        worker.activePps   = .activePps
        worker.current     = .current
        worker.header      = .header
        worker.refList     = .refList
        worker.gridWidth   = .gridWidth
        worker.gridHeight  = .gridHeight
        worker.sliceAddrRs = .sliceAddrRs
        worker.sliceIndex  = .sliceIndex

        // Motion vector scaling states its distances against the order count of the picture being
        // decoded, clause 8.5.3.2.8. A row decoder that does not carry that count scales every
        // temporal and spatial candidate against zero, and predicts from the wrong place.
        worker.pocValue             = .pocValue
        worker.saoUsed              = false
        worker.usesMissingReference = false
        worker.cuChromaQpOffset     = [0, 0]

        worker.ctbRsToTs.buffer     = .ctbRsToTs.buffer
        worker.ctbRsToTs.count      = .ctbRsToTs.count
        worker.ctbTsToRs.buffer     = .ctbTsToRs.buffer
        worker.ctbTsToRs.count      = .ctbTsToRs.count
        worker.tileId.buffer        = .tileId.buffer
        worker.tileId.count         = .tileId.count
        worker.ctbSliceAddr.buffer  = .ctbSliceAddr.buffer
        worker.ctbSliceAddr.count   = .ctbSliceAddr.count
        worker.ctbSliceIndex.buffer = .ctbSliceIndex.buffer
        worker.ctbSliceIndex.count  = .ctbSliceIndex.count
        worker.sliceParams.buffer   = .sliceParams.buffer
        worker.sliceParams.count    = .sliceParams.count
        worker.predMode.buffer      = .predMode.buffer
        worker.predMode.count       = .predMode.count
        worker.intraModeY.buffer    = .intraModeY.buffer
        worker.intraModeY.count     = .intraModeY.count
        worker.ctDepth.buffer       = .ctDepth.buffer
        worker.ctDepth.count        = .ctDepth.count
        worker.skipFlag.buffer      = .skipFlag.buffer
        worker.skipFlag.count       = .skipFlag.count
        worker.qpY.buffer           = .qpY.buffer
        worker.qpY.count            = .qpY.count
        worker.cbfLuma.buffer       = .cbfLuma.buffer
        worker.cbfLuma.count        = .cbfLuma.count
        worker.motion.buffer        = .motion.buffer
        worker.motion.count         = .motion.count
        worker.edgeFlags.buffer     = .edgeFlags.buffer
        worker.edgeFlags.count      = .edgeFlags.count
        worker.sao.buffer           = .sao.buffer
        worker.sao.count            = .sao.count
    }

    // Removes borrowed array headers before normal Decoder destruction sees the worker.
    private mtd detachWavefrontWorker(worker: *Decoder)
    {
        worker.ctbRsToTs.buffer     = null
        worker.ctbTsToRs.buffer     = null
        worker.tileId.buffer        = null
        worker.ctbSliceAddr.buffer  = null
        worker.ctbSliceIndex.buffer = null
        worker.sliceParams.buffer   = null
        worker.predMode.buffer      = null
        worker.intraModeY.buffer    = null
        worker.ctDepth.buffer       = null
        worker.skipFlag.buffer      = null
        worker.qpY.buffer           = null
        worker.cbfLuma.buffer       = null
        worker.motion.buffer        = null
        worker.edgeFlags.buffer     = null
        worker.sao.buffer           = null
        worker.current              = null
        worker.activeSps            = null
        worker.activePps            = null
    }

    // Reconstructs one row while maintaining the two-CTU WPP lead over the row below.
    private mtd decodeWavefrontRow(job: *WppRowJob) fail
    {
        let row = job.row
        .currentQp        = .header.sliceQp
        .qpYPred          = .header.sliceQp
        .qpYPrev          = .header.sliceQp
        .cuQpDeltaVal     = 0
        .isCuQpDeltaCoded = false
        let first = job.bounds![row]
        let last  = job.bounds[row + 1]
        try .cabac.start(job.owner!.rbsp.storage() + first, last - first)

        if row
        {
            if not .waitWavefrontProgress(job, row - 1, 2)
            {
                return
            }

            .cabac.restore(unwrap job.states + row - 1)
        }
        else
        {
            .cabac.initContexts(.header.initType, .header.sliceQp, .activePps!.extendedContexts)
        }

        for column in job.width
        {
            if row
            {
                let needed = Math.min(column + 2, job.width)
                if not .waitWavefrontProgress(job, row - 1, needed)
                {
                    return
                }
            }

            .ctbAddrRs = row * job.width + column
            .ctbAddrTs = .ctbAddrRs
            .claimCodingTreeBlock()
            try .codingTreeUnit()

            if column == 1
            {
                .cabac.save(unwrap job.states + row)
                scheduleNextWppRow(job)
            }

            let endOfSlice = .cabac.terminate() != 0
            if .cabac.hasOverrun()
            {
                fail InvalidFormatError{"HEVC slice segment data is truncated"}
            }

            let previous = Atomic.exchange(unwrap job.progress + row, column + 1)
            if previous & WppWaiting
            {
                job.events![row].signal()
            }

            let finalBlock = row + 1 == job.rowCount and column + 1 == job.width
            if endOfSlice != finalBlock
            {
                fail InvalidFormatError{"HEVC wavefront slice ends outside its final coding tree block"}
            }
        }
    }

    // Arm the wakeup only if the observed progress is still current. Publishing more columns
    // clears the bit and signals the auto-reset event, even if this row has yet to enter wait.
    private mtd waitWavefrontProgress(job: *WppRowJob, row, needed: u32)->bool
    {
        let progress = unwrap job.progress + row
        let failed   = unwrap job.failed
        var current  = Atomic.get(progress)
        while (current & ~WppWaiting) < needed and Atomic.get(failed) == 0
        {
            if Atomic.compareExchange(progress, current, current | WppWaiting) == current and Atomic.get(failed) == 0
            {
                job.events![row].wait()
            }

            current = Atomic.get(progress)
        }

        return Atomic.get(failed) == 0
    }
}

private func runWppRow(job: *WppRowJob)
{
    if Atomic.get(unwrap job.failed) != 0
    {
        scheduleNextWppRow(job)
        return
    }

    catch job.worker!.decodeWavefrontRow(job) as e
    {
        job.errorText = Errors.message(e)
        Atomic.exchange(job.failed, 1)
        for index in job.rowCount
        {
            job.events![index].signal()
        }
    }

    scheduleNextWppRow(job)
}

// A WPP row becomes runnable when its predecessor has decoded its second coding tree block.
// Submission at that exact point keeps every scheduler job useful instead of queueing waiters.
private func scheduleNextWppRow(job: *WppRowJob)
{
    if job.nextScheduled
    {
        return
    }

    job.nextScheduled = true
    if job.row + 1 < job.rowCount
    {
        submitWppRow(unwrap job.jobs + job.row + 1)
    }
}

// Hands one row to the runtime scheduler.
private func submitWppRow(job: *WppRowJob)
{
    job.submit(func|job|() { runWppRow(job) })
}
