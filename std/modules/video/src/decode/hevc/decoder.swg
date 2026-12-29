//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns decoder state, the decoded picture buffer, reference picture sets, and reference lists.
//
#global namespace Hevc
#global internal

using Core, Core.Errors

// The granularity every per-block grid uses, in luma samples.
//
// Four samples is the smallest block the format gives its own motion, intra mode or coded-block
// flag to, so one grid at that pitch answers every neighbour question the decoding processes ask.
const MinBlockLog2 = 2_u32
const MinBlockSize = 1_u32 << MinBlockLog2

// Prediction modes, clause 7.4.9.5.
const ModeInter = 0_u8
const ModeIntra = 1_u8
const ModeSkip  = 2_u8

// Partition modes, Table 7-10.
const Part2Nx2N = 0_u32
const Part2NxN  = 1_u32
const PartNx2N  = 2_u32
const PartNxN   = 3_u32
const Part2NxnU = 4_u32
const Part2NxnD = 5_u32
const PartnLx2N = 6_u32
const PartnRx2N = 7_u32

// Intra prediction modes, Table 8-1.
const IntraPlanar    = 0_u8
const IntraDc        = 1_u8
const IntraAngular26 = 26_u8
const IntraAngular10 = 10_u8

// The decoded picture buffer never holds more than sixteen pictures plus the one being decoded.
const MaxDpbFrames = 17_u32

// One prediction block's motion, kept for every four-sample block of the current picture.
struct PuMotion
{
    mv:        [2, 2] s16     // [list][component], in quarter luma samples.
    refIdx:    [2] s8 = [-1, -1]
    predFlags: u8     // Bit 0 for list 0, bit 1 for list 1.
}

impl PuMotion
{
    // Reports whether two records are identical, including what their unused list holds.
    #[Swag.Inline]
    mtd const isSame(other: *const PuMotion)->bool
    {
        #assert(#sizeof(.mv) == #sizeof(u64) and #sizeof(.refIdx) == #sizeof(u16))
        return cast([*] const u64, ref .mv)[0] == cast([*] const u64, ref other.mv)[0] and
               cast([*] const u16, ref .refIdx)[0] == cast([*] const u16, ref other.refIdx)[0] and
               .predFlags == other.predFlags
    }
}

// The reference pictures one slice predicts from, resolved to entries of the decoded picture
// buffer, clause 8.3.4.
struct RefPicList
{
    frames:   [ListCount, MaxRefPics] maybe *Frame
    poc:      [ListCount, MaxRefPics] s32
    longTerm: [ListCount, MaxRefPics] bool
    count:    [ListCount] u32
}

// One picture in a decoder lane's logical decoded-picture buffer.
//
// The storage can belong to another lane. Marking therefore stays with the lane state while the
// frame carries an atomic hold that prevents its owner from reusing it during reconstruction.
struct DpbReference
{
    frame:   maybe *Frame
    marking: FrameMarking
}

// How a slice names a long-term reference: by its whole order count, or by the low bits alone.
private struct LongTermReference
{
    poc:  s32
    mask: u32
}

private impl LongTermReference
{
    mtd const names(frame: *const Frame)->bool => (cast #bit(u32, frame.poc) & .mask) == (cast #bit(u32, .poc) & .mask)
}

// The tables that a whole picture shares, held by the decoder that owns the picture.
struct PictureTables
{
    ctbRsToTs:     Array!{u32}
    ctbTsToRs:     Array!{u32}
    tileId:        Array!{u16}
    ctbSliceAddr:  Array!{u32}
    ctbSliceIndex: Array!{u32}
    sliceParams:   Array!{SliceDeblock}

    // Per-block state of the picture being decoded.
    predMode:   Array!{u8}
    intraModeY: Array!{u8}
    ctDepth:    Array!{u8}
    skipFlag:   Array!{u8}
    qpY:        Array!{s8}
    cbfLuma:    Array!{u8}
    motion:     Array!{PuMotion}
    edgeFlags:  Array!{u8}     // Bit 0 a transform edge, bit 1 a prediction edge.

    sao: Array!{SaoParameters}
}

// Views of the tables of a picture, which each decoder of its rows reads and fills.
struct PictureViews
{
    ctbRsToTs:     [..] u32 = []
    ctbTsToRs:     [..] u32 = []
    tileId:        [..] u16 = []
    ctbSliceAddr:  [..] u32 = []
    ctbSliceIndex: [..] u32 = []
    sliceParams:   [..] SliceDeblock = []

    // Per-block state of the picture being decoded.
    predMode:   [..] u8       = []
    intraModeY: [..] u8       = []
    ctDepth:    [..] u8       = []
    skipFlag:   [..] u8       = []
    qpY:        [..] s8       = []
    cbfLuma:    [..] u8       = []
    motion:     [..] PuMotion = []
    edgeFlags:  [..] u8       = []     // Bit 0 a transform edge, bit 1 a prediction edge.

    sao: [..] SaoParameters = []
}

// Decodes one H.265 stream, one access unit at a time.
//
// The decoder owns its parameter sets and its decoded picture buffer; a caller hands it the
// access units of one stream in decoding order and takes the reconstructed picture of each. It
// never holds the stream: everything it keeps between pictures is the reference state the next
// picture may predict from.
#[Swag.NoCopy]
struct Decoder
{
    sps:           [16] Sps
    pps:           [64] Pps
    activeSps:     maybe *const Sps
    activePps:     maybe *const Pps
    spsBytes:      [16] Array!{u8}     // The definition behind each sequence set, without its unit header.
    ppsBytes:      [64] Array!{u8}
    setsRevision:  u64                   // Counts the definitions read, so that a lane knows when another one has newer sets.
    setsUncertain: bool                  // A seek left the lanes with the sets of different places.
    messages:      ColorMessageState     // What the stream says about its colours outside its sequence sets.
    waitingSets:   Array!{u8}            // Set units received while a picture is open, each after its 32-bit size.

    dpb:            [MaxDpbFrames] Frame
    current:        maybe *Frame
    references:     [MaxDpbFrames] DpbReference
    referenceCount: u32

    // The picture the last slice header closed, for a caller that feeds units one at a time.
    finishedFrame: maybe *Frame

    header:            SliceHeader
    previousHeader:    SliceHeader
    refList:           RefPicList
    cabac:             CabacReader
    rbsp:              Array!{u8}
    preparedBody:      Array!{u8}
    preparedHeaderBit: u64
    preparedPicture:   bool

    // Wavefront and dependent-slice context storage, clause 9.3.2.4.
    wppState:       CabacState
    dependentState: CabacState

    allowWavefrontWorkers = true

    // Set by a stream that decodes several pictures at once. A picture then filters and
    // publishes its rows as it decodes them, and the pictures that predict from it wait for
    // the rows they read rather than for the whole picture.
    publishRowProgress:  bool
    rowFiltering:        bool         // The open picture is being filtered row by row.
    filteredRows:        u32          // Coding tree block rows deblocked so far.
    offsetRows:          u32          // Coding tree block rows whose sample offsets are applied.
    extendedLines:       u32          // Luma lines whose side padding is written.
    collocatedRows:      u32          // Rows of the collocated motion grid stored so far.
    offsetRowActive:     [3] bool     // Whether the last row applied offsets to each component.
    monochromeStillOnly: bool         // HEIF items accept monochrome as an independently coded still.
    lumaOnly:            bool         // An independently coded opacity item only needs its luma samples.

    // Private reconstruction scratch and wake events kept by this frame owner.
    wavefrontWorkers:  maybe [*] Decoder
    wavefrontEvents:   maybe [*] Sync.Event
    wavefrontRowCount: u32

    // Picture order count state, clause 8.3.1.
    pocMsb:         s32
    prevPocLsb:     u32
    prevPocMsb:     s32
    pocValue:       s32
    firstPicture:   bool = true
    noRaslOutput:   bool
    raslSuppressed: bool     // The random access point in force drops its skipped leading pictures.

    // Picture geometry, recomputed when a sequence or picture parameter set is activated.
    gridWidth:  u32
    gridHeight: u32

    tables:      PictureTables     // What this decoder gave room to, as the owner of a picture.
    using views: PictureViews      // The tables of the open picture: its own, or the ones of the owner of the picture for a row decoder.

    // What the sample adaptive offset filter keeps while it works in place.
    saoUsed:  bool
    saoLines: Array!{u16}        // Deblocked lines of each component.
    saoRuns:  Array!{SaoRun}     // Blocks of the row being filtered, for each half of the picture.

    // Coefficient and prediction scratch, reused by every transform block.
    coefficients:       [32 * 32] s16
    wideCoefficients:   [32 * 32] s32     // Takes their place when a level can exceed sixteen bits.
    coefficientRows:    [32] u32          // Significant coefficient rows, one bitset per column.
    coefficientColumns: u32               // Columns that contain at least one significant coefficient.
    residual:           [32 * 32] s32
    lumaResidual:       [32 * 32] s32        // Kept for the chroma blocks predicted from it.
    predSamples:        [64 * 67] u16        // Also holds the chroma intermediate and its filter taps.
    predBuffer:         [2, 64 * 64] s16     // Intermediate inter prediction, one per list.

    // Slice-scoped decoding state.
    splitChromaModes: [3] u8     // Modes of the remaining intra PUs at the CU root.
    qpYPred:          s32
    sliceAddrRs:      u32
    currentQp:        s32
    qpYPrev:          s32
    isCuQpDeltaCoded: bool

    cuChromaQpOffset:        [2] s32
    isCuChromaQpOffsetCoded: bool
    isExactUnit:             bool     // The coding unit carries its samples without quantization.
    cuQpDeltaVal:            s32
    ctbAddrTs:               u32      // Next coding tree block to decode, in tile scan.
    usesMissingReference:    bool     // A block of the picture refers to one the stream never sent.
    ctbAddrRs:               u32
    sliceIndex:              u32

    // First-pass lines of the large inverse DCT, for the pairs that hold an active column.
    transformIntermediate: [32 * 32] s16
}

impl Decoder
{
    mtd opDrop()
    {
        .releaseWavefrontWorkers()
        .releaseReferenceState()
    }

    // Releases every picture the decoder still holds.
    mtd reset()
    {
        .releaseReferenceState()
        for ref frame in .dpb
        {
            frame.marking      = .Unused
            frame.outputNeeded = false
        }

        .waitingSets.clear()
        .messages.restart()
        .setsUncertain = true
        .current       = null
        .activeSps     = null
        .activePps     = null
        .firstPicture  = true
        .pocMsb        = 0
        .prevPocLsb    = 0
        .prevPocMsb    = 0
    }

    // Starts from the prediction state published by the preceding frame lane.
    mtd inheritPredictionState(previous: *Decoder)
    {
        .releaseReferenceState()
        for index in previous.referenceCount
        {
            .references[index] = previous.references[index]
            Atomic.add(ref .references[index].frame!.reconstructionHolds, 1)
        }

        .referenceCount = previous.referenceCount
        .pocMsb         = previous.pocMsb
        .prevPocLsb     = previous.prevPocLsb
        .prevPocMsb     = previous.prevPocMsb
        .pocValue       = previous.pocValue
        .firstPicture   = previous.firstPicture
        .noRaslOutput   = previous.noRaslOutput
        .raslSuppressed = previous.raslSuppressed
        .messages.inherit(ref previous.messages)
    }

    // Takes over the parameter sets that the preceding picture found in band.
    mtd inheritParameterSets(previous: *const Decoder) fail
    {
        if .setsRevision == previous.setsRevision and not .setsUncertain
        {
            return
        }

        for ref sequence, id in previous.sps where sequence.valid
        {
            discard try .readParameterSet(NalSps, previous.spsBytes[id].toSlice())
        }

        for ref picture, id in previous.pps where picture.valid
        {
            discard try .readParameterSet(NalPps, previous.ppsBytes[id].toSlice())
        }

        .setsRevision  = previous.setsRevision
        .setsUncertain = false
    }

    // Leaves out the pictures decoded so far, which belong to another sequence than the next one.
    mtd forgetReferences() { .releaseReferenceState() }

    // Releases the frame storage borrowed by this lane's logical decoded-picture buffer.
    private mtd releaseReferenceState()
    {
        for index in .referenceCount
        {
            let frame = .references[index].frame
            if frame
            {
                Atomic.add(ref frame.reconstructionHolds, ~0_u32)
            }

            .references[index] = {}
        }

        .referenceCount = 0
    }

    // Adds a newly started picture to the lane's decoded-picture buffer.
    mtd holdReference(frame: *Frame, marking: FrameMarking) fail
    {
        // An access point with NoRaslOutputFlag clears the old references, clause 8.3.2.
        if frame.noRaslOutput
        {
            .releaseReferenceState()
        }

        if .referenceCount >= MaxDpbFrames
        {
            fail InvalidFormatError{"HEVC decoded picture buffer holds too many pictures"}
        }

        .references[.referenceCount] = {frame, marking}
        .referenceCount += 1
        Atomic.add(ref frame.reconstructionHolds, 1)
    }

    // Returns the sequence parameter set the active picture parameter set names.
    mtd const sequenceOf(pps: *const Pps)->maybe *const Sps
    {
        if pps.spsId >= 16 or not .sps[pps.spsId].valid
        {
            return null
        }

        return ref .sps[pps.spsId]
    }

    // Reads one sequence or picture parameter set, and activates nothing: activation happens at
    // the first slice. `isNew` is false when the set repeats the definition already in force.
    mtd readParameterSet(nalType: u32, payload: [..] const u8)->struct { id: u32, isNew: bool } fail
    {
        unescapeRbsp(ref .rbsp, payload)
        var reader: BitReader
        reader.init(.rbsp.toSlice())

        if nalType == NalSps
        {
            // The identifier sits after the profile structure, so it is read ahead of the set.
            var identifierReader: BitReader
            identifierReader.init(.rbsp.toSlice())
            discard identifierReader.read(4)
            let maxSubLayersMinus1 = identifierReader.read(3)
            discard identifierReader.bit()
            discard try readProfileTierLevel(ref identifierReader, maxSubLayersMinus1)
            let identifier = identifierReader.ue()
            if identifier >= 16
            {
                fail InvalidFormatError{"HEVC sequence parameter set identifier is out of range"}
            }

            if .sps[identifier].valid and isSameSet(ref .spsBytes[identifier], payload)
            {
                return {identifier, false}
            }

            var parsed: Sps
            try parsed.read(ref reader)
            .sps[identifier] = parsed
            .activeSps       = null
            .spsBytes[identifier].clear()
            .spsBytes[identifier].add(payload)
            .rereadPictureSets(identifier)
            .setsRevision += #wrap 1
            return {identifier, true}
        }

        let identifier = reader.ue()
        if identifier >= 64
        {
            fail InvalidFormatError{"HEVC picture parameter set identifier is out of range"}
        }

        if .pps[identifier].valid and isSameSet(ref .ppsBytes[identifier], payload)
        {
            return {identifier, false}
        }

        // A set can arrive ahead of its sequence, and is then sent again after it.
        let sequenceId = reader.ue()
        if sequenceId < 16 and not .sps[sequenceId].valid
        {
            return {identifier, false}
        }

        try .readPictureSet(identifier)
        .ppsBytes[identifier].clear()
        .ppsBytes[identifier].add(payload)
        .setsRevision += #wrap 1
        return {identifier, true}
    }

    private func isSameSet(stored: *const Array!{u8}, payload: [..] const u8)->bool
    {
        return stored.count == payload.count and Memory.compare(stored.storage(), payload.buffer, payload.count) == 0
    }

    // Reads the picture parameter set held in the scratch payload.
    private mtd readPictureSet(identifier: u32) fail
    {
        var reader: BitReader
        reader.init(.rbsp.toSlice())
        discard reader.ue()
        let sequenceId = reader.ue()
        if sequenceId >= 16 or not .sps[sequenceId].valid
        {
            fail InvalidFormatError{"HEVC picture parameter set names a sequence that was not received"}
        }

        // Conditional fields must start from their defaults. The set keeps the same address, so
        // activation also needs to rebuild the derived geometry.
        reader.init(.rbsp.toSlice())
        discard reader.ue()
        var parsed: Pps
        try parsed.read(ref reader, ref .sps[sequenceId])
        .pps[identifier] = parsed
        .activePps       = null
    }

    // Reads again the picture sets of a sequence set that changed, since their fields depend on it.
    // One the new sequence cannot use stays invalid until the stream redefines it.
    private mtd rereadPictureSets(sequenceId: u32)
    {
        for identifier in 64_u32 where .pps[identifier].valid and .pps[identifier].spsId == sequenceId
        {
            .pps[identifier].valid = false
            unescapeRbsp(ref .rbsp, .ppsBytes[identifier].toSlice())
            discard catch .readPictureSet(identifier)
        }
    }

    // Gives `count` elements to a table and returns a view of them.
    func sized!{T}(table: *Array!{T}, count: u64)->[..] T
    {
        table.resize(count)
        return table.toSlice()
    }

    // Rebuilds the scan and availability tables of a newly activated picture parameter set.
    mtd activate(sps: *const Sps, pps: *const Pps) fail
    {
        if .activeSps == sps and .activePps == pps
        {
            return
        }

        .activeSps = sps
        .activePps = pps

        let ctbSize      = sps.sizeInCtbs
        let blocksPerCtb = 1_u32 << (sps.ctbLog2Size - MinBlockLog2)
        .gridWidth  = sps.widthInCtbs * blocksPerCtb
        .gridHeight = sps.heightInCtbs * blocksPerCtb

        .ctbRsToTs    = sized(ref .tables.ctbRsToTs, cast(u64, ctbSize))
        .ctbTsToRs    = sized(ref .tables.ctbTsToRs, cast(u64, ctbSize))
        .tileId       = sized(ref .tables.tileId, cast(u64, ctbSize))
        .ctbSliceAddr = sized(ref .tables.ctbSliceAddr, cast(u64, ctbSize))
        try .buildTileScan(sps, pps)

        let blocks = cast(u64, .gridWidth) * cast(u64, .gridHeight)
        .predMode   = sized(ref .tables.predMode, blocks)
        .intraModeY = sized(ref .tables.intraModeY, blocks)
        .ctDepth    = sized(ref .tables.ctDepth, blocks)
        .skipFlag   = sized(ref .tables.skipFlag, blocks)
        .qpY        = sized(ref .tables.qpY, blocks)
        .cbfLuma    = sized(ref .tables.cbfLuma, blocks)
        .motion     = sized(ref .tables.motion, blocks)
        .edgeFlags  = sized(ref .tables.edgeFlags, blocks)
    }

    // Builds the raster-to-tile scan conversion of clause 6.5.1.
    private mtd buildTileScan(sps: *const Sps, pps: *const Pps) fail
    {
        var colWidth, rowHeight: [33] u32
        for index in pps.numTileColumns
        {
            colWidth[index] = pps.colBoundary[index + 1] - pps.colBoundary[index]
        }

        for index in pps.numTileRows
        {
            rowHeight[index] = pps.rowBoundary[index + 1] - pps.rowBoundary[index]
        }

        for addressRs in sps.sizeInCtbs
        {
            let tbX = addressRs % sps.widthInCtbs
            let tbY = addressRs / sps.widthInCtbs

            var tileX, tileY = 0_u32
            for index in pps.numTileColumns where tbX >= pps.colBoundary[index]
            {
                tileX = index
            }

            for index in pps.numTileRows where tbY >= pps.rowBoundary[index]
            {
                tileY = index
            }

            var address = 0_u32
            for index in tileX
            {
                address += rowHeight[tileY] * colWidth[index]
            }

            for index in tileY
            {
                address += sps.widthInCtbs * rowHeight[index]
            }

            address += (tbY - pps.rowBoundary[tileY]) * colWidth[tileX] + tbX - pps.colBoundary[tileX]

            if address >= sps.sizeInCtbs
            {
                fail InvalidFormatError{"HEVC tile geometry does not cover the picture exactly"}
            }

            .ctbRsToTs[addressRs] = address
            .ctbTsToRs[address]   = addressRs
        }

        var tileIndex = 0_u32
        for row in pps.numTileRows
        {
            for column in pps.numTileColumns
            {
                for y in pps.rowBoundary[row] until pps.rowBoundary[row + 1]
                {
                    for x in pps.colBoundary[column] until pps.colBoundary[column + 1]
                    {
                        .tileId[.ctbRsToTs[y * sps.widthInCtbs + x]] = cast(u16, tileIndex)
                    }
                }

                tileIndex += 1
            }
        }
    }

    // Returns the index of the four-sample block covering luma sample `(x, y)`.
    #[Swag.Inline]
    mtd const blockIndex(x, y: s32)->u64 => cast(u64, (y >> MinBlockLog2)) * cast(u64, .gridWidth) + cast(u64, (x >> MinBlockLog2))

    // Reports whether the block covering `(xNb, yNb)` may be predicted from, clause 6.4.1.
    mtd const isAvailable(xCurr, yCurr, xNb, yNb: s32)->bool
    {
        let sps = unwrap .activeSps
        if xNb < 0 or yNb < 0 or xNb >= cast(s32, sps.width) or yNb >= cast(s32, sps.height)
        {
            return false
        }

        // Most neighbours lie in the coding tree block of the current position, which is in one
        // tile and one slice. The z-order grows with each coordinate, so only one above and to the
        // right, or below and to the left, may come later. The coordinate whose blocks differ in the
        // higher bit decides, and the vertical one when both do.
        let differX = cast(u32, xCurr ^ xNb)
        let differY = cast(u32, yCurr ^ yNb)
        if not ((differX | differY) >> sps.ctbLog2Size)
        {
            if xNb <= xCurr and yNb <= yCurr
            {
                return true
            }

            let blocksX = differX >> MinBlockLog2
            let blocksY = differY >> MinBlockLog2
            return blocksY < blocksX and blocksY < (blocksX ^ blocksY) ? xNb <= xCurr : yNb <= yCurr
        }

        // The slice of a coding tree block that comes later is not known yet.
        let currentRs   = .ctbAddressRs(xCurr, yCurr)
        let neighbourRs = .ctbAddressRs(xNb, yNb)
        let currentTs   = .ctbRsToTs[currentRs]
        let neighbourTs = .ctbRsToTs[neighbourRs]
        return neighbourTs <= currentTs and
               .tileId[currentTs] == .tileId[neighbourTs] and
               .ctbSliceAddr[currentRs] == .ctbSliceAddr[neighbourRs]
    }

    // Reports whether the block covering `(xNb, yNb)` may be predicted from and is not intra,
    // which is what prediction block availability adds, clause 6.4.2.
    mtd const isAvailablePrediction(xCb, yCb: s32, nCbS: s32, xPb, yPb, nPbW, nPbH: s32, partIdx: u32, xNb, yNb: s32)->bool
    {
        let sameCb = xCb <= xNb and yCb <= yNb and xCb + nCbS > xNb and yCb + nCbS > yNb

        var available: bool
        if not sameCb
        {
            available = .isAvailable(xPb, yPb, xNb, yNb)
        }
        else
        {
            // The second partition of a two-part coding unit may not predict from the first when
            // that would make the two identical.
            let secondOfPair = (nPbW << 1) == nCbS and (nPbH << 1) == nCbS and partIdx == 1
            available = not (secondOfPair and yCb + nPbH <= yNb and xCb + nPbW > xNb)
        }

        if available and .predMode[.blockIndex(xNb, yNb)] == ModeIntra
        {
            available = false
        }

        return available
    }

    #[Swag.Inline]
    mtd const ctbAddressRs(x, y: s32)->u64
    {
        let sps = unwrap .activeSps
        return cast(u64, (cast(u32, y) >> sps.ctbLog2Size)) * cast(u64, sps.widthInCtbs) + cast(u64, (cast(u32, x) >> sps.ctbLog2Size))
    }

    // Computes the picture order count of the picture starting here, clause 8.3.1.
    mtd updatePictureOrder(nalType, temporalId, pocLsb: u32, sps: *const Sps)
    {
        // Only a random access point that starts a decode, refreshes the picture buffer,
        // or breaks the link suppresses leading pictures that need older references.
        .noRaslOutput = false
        if isIrapNal(nalType)
        {
            .noRaslOutput   = isIdrNal(nalType) or isBlaNal(nalType) or .firstPicture
            .raslSuppressed = .noRaslOutput
        }

        if isIdrNal(nalType)
        {
            .pocMsb   = 0
            .pocValue = 0
        }
        else
        {
            .computePictureOrder(nalType, pocLsb, sps)
        }

        // Leading pictures precede the IRAP in display order and cannot advance PrevTid0Pic.
        if temporalId == 0 and isReferenceNal(nalType) and not isLeadingNal(nalType)
        {
            .prevPocLsb = pocLsb
            .prevPocMsb = .pocMsb
        }
    }

    private mtd computePictureOrder(nalType, pocLsb: u32, sps: *const Sps)
    {
        let maxPocLsb = 1_u32 << sps.log2MaxPocLsb
        if isIrapNal(nalType) and .noRaslOutput
        {
            .pocMsb = 0
        }
        else
        {
            let lsb  = pocLsb
            let half = maxPocLsb / 2
            if lsb < .prevPocLsb and .prevPocLsb - lsb >= half
            {
                .pocMsb = .prevPocMsb + cast(s32, maxPocLsb)
            }
            else if lsb > .prevPocLsb and lsb - .prevPocLsb > half
            {
                .pocMsb = .prevPocMsb - cast(s32, maxPocLsb)
            }
            else
            {
                .pocMsb = .prevPocMsb
            }
        }

        .pocValue = .pocMsb + cast(s32, pocLsb)
    }

    // Finds a decoded picture by its order count.
    mtd findByPoc(poc: s32, shortTerm: bool)->maybe *Frame
    {
        for index in .referenceCount
        {
            let reference = ref .references[index]
            let frame     = unwrap reference.frame
            if frame.poc != poc
            {
                continue
            }

            if shortTerm and reference.marking != .ShortTerm
            {
                continue
            }

            return frame
        }

        return null
    }

    // Finds the picture a slice names as a long-term reference.
    mtd findLongTerm(wanted: LongTermReference)->maybe *Frame
    {
        for index in .referenceCount
        {
            let frame = unwrap .references[index].frame
            if frame != .current and wanted.names(frame)
            {
                return frame
            }
        }

        return null
    }

    // Takes a free picture out of the decoded picture buffer.
    mtd acquireFrame()->maybe *Frame
    {
        for ref frame in .dpb
        {
            if Atomic.get(ref frame.reconstructionHolds) == 0 and Atomic.get(ref frame.heldByCaller) == 0
            {
                return frame
            }
        }

        return null
    }

    // Applies the reference picture set of the current slice, clause 8.3.2.
    //
    // Every picture the set does not name stops being a reference. The set is stated relative to
    // the current picture's order count, so it has to be resolved after the count is known.
    mtd applyReferencePictureSet(header: *const SliceHeader, sps: *const Sps) fail
    {
        var stCurrBefore, stCurrAfter, stFoll: [MaxRefPics] s32
        var ltCurr, ltFoll: [MaxRefPics] LongTermReference
        var beforeCount, afterCount, follCount = 0_u32
        var ltCurrCount, ltFollCount = 0_u32

        let rps = header.activeRps(sps)
        for index in rps.negativeCount
        {
            let poc = .pocValue + rps.negativeDelta[index]
            if rps.negativeUsed[index]
            {
                stCurrBefore[beforeCount] = poc
                beforeCount += 1
            }
            else
            {
                stFoll[follCount] = poc
                follCount         += 1
            }
        }

        for index in rps.positiveCount
        {
            let poc = .pocValue + rps.positiveDelta[index]
            if rps.positiveUsed[index]
            {
                stCurrAfter[afterCount] = poc
                afterCount += 1
            }
            else
            {
                stFoll[follCount] = poc
                follCount         += 1
            }
        }

        let maxPocLsb = 1_u32 << sps.log2MaxPocLsb
        for index in header.numLongTermSps + header.numLongTermPics
        {
            var reference = LongTermReference{cast(s32, header.ltPocLsb[index]), maxPocLsb - 1}
            if header.ltMsbPresent[index]
            {
                reference.mask = Swag.U32.Max
                reference.poc  = .pocValue - cast(s32, (header.ltMsbCycle[index] * maxPocLsb)) - (.pocValue & cast(s32, (maxPocLsb - 1))) + cast(s32, header.ltPocLsb[index])
            }

            if header.ltUsedByCurr[index]
            {
                ltCurr[ltCurrCount] = reference
                ltCurrCount         += 1
            }
            else
            {
                ltFoll[ltFollCount] = reference
                ltFollCount         += 1
            }
        }

        // Mark first, so a picture named by the set keeps its marking whatever order it is in.
        var keep: [MaxDpbFrames] bool
        for index in .referenceCount
        {
            let reference = ref .references[index]
            let frame     = unwrap reference.frame
            if frame == .current
            {
                continue
            }

            // A picture never goes back from a long-term reference to a short-term one.
            var named = false
            for entry in ltCurrCount where ltCurr[entry].names(frame)
            {
                named = true
            }

            for entry in ltFollCount where ltFoll[entry].names(frame)
            {
                named = true
            }

            if named
            {
                reference.marking = .LongTerm
                keep[index]       = true
                continue
            }

            if reference.marking != .ShortTerm
            {
                continue
            }

            for entry in beforeCount where frame.poc == stCurrBefore[entry]
            {
                named = true
            }

            for entry in afterCount where frame.poc == stCurrAfter[entry]
            {
                named = true
            }

            for entry in follCount where frame.poc == stFoll[entry]
            {
                named = true
            }

            keep[index] = named
        }

        var index = 0_u32
        while index < .referenceCount
        {
            let frame = unwrap .references[index].frame
            if frame != .current and not keep[index]
            {
                Atomic.add(ref frame.reconstructionHolds, ~0_u32)
                .referenceCount    -= 1
                .references[index] = .references[.referenceCount]
                .references[.referenceCount] = {}
                keep[index]        = keep[.referenceCount]
                continue
            }

            index += 1
        }

        // Build the two current sets in the order clause 8.3.4 consumes them.
        .refList.count[0] = 0
        .refList.count[1] = 0
        try .buildLists(header, stCurrBefore[0 until beforeCount], stCurrAfter[0 until afterCount], ltCurr[0 until ltCurrCount])
    }

    // Builds the reference picture lists of clause 8.3.4.
    private mtd buildLists(header: *const SliceHeader, before, after: [..] const s32, longTerm: [..] const LongTermReference) fail
    {
        if header.sliceType == SliceTypeI
        {
            return
        }

        var temp:      [ListCount, 3 * MaxRefPics] maybe *Frame
        var tempPoc:   [ListCount, 3 * MaxRefPics] s32
        var tempLong:  [ListCount, 3 * MaxRefPics] bool
        var tempCount: [ListCount] u32

        let totalCurr = cast(u32, (before.count + after.count + longTerm.count))
        if not totalCurr
        {
            fail InvalidFormatError{"HEVC predicted slice has no reference picture available"}
        }

        let sps        = unwrap .activeSps
        let monochrome = not sps.chromaArrayType
        for list in (header.sliceType == SliceTypeB ? 2_u32 : 1_u32)
        {
            let needed = Math.max(header.numRefIdx[list], totalCurr)
            let first  = list == 0 ? before : after
            let second = list == 0 ? after : before
            while tempCount[list] < needed
            {
                for poc in first
                {
                    if tempCount[list] >= needed
                    {
                        break
                    }

                    temp[list, tempCount[list]]     = .findByPoc(poc, shortTerm: true)
                    tempPoc[list, tempCount[list]]  = poc
                    tempLong[list, tempCount[list]] = false
                    tempCount[list] += 1
                }

                for poc in second
                {
                    if tempCount[list] >= needed
                    {
                        break
                    }

                    temp[list, tempCount[list]]     = .findByPoc(poc, shortTerm: true)
                    tempPoc[list, tempCount[list]]  = poc
                    tempLong[list, tempCount[list]] = false
                    tempCount[list] += 1
                }

                for reference in longTerm
                {
                    if tempCount[list] >= needed
                    {
                        break
                    }

                    // The low bits alone can name the picture, and motion scaling needs its whole count.
                    let frame = .findLongTerm(reference)
                    temp[list, tempCount[list]]     = frame
                    tempPoc[list, tempCount[list]]  = frame?.poc orelse reference.poc
                    tempLong[list, tempCount[list]] = true
                    tempCount[list] += 1
                }
            }

            for index in header.numRefIdx[list]
            {
                let source = header.listModification[list] ? header.listEntry[list, index] : index
                if source >= tempCount[list]
                {
                    fail InvalidFormatError{"HEVC reference list modification is out of range"}
                }

                // A picture can name a reference the buffer never received and not use it, as it does
                // after a decode that starts in the middle of the stream. Only a block that
                // predicts from it is wrong: see [[Decoder.usesMissingReference]].
                let frame = temp[list, source]
                if frame
                {
                    if frame.width != sps.width or
                       frame.height != sps.height or
                       frame.bitDepth != sps.bitDepthLuma or
                       (frame.chromaWidth and frame.chromaDepth != sps.bitDepthChroma)
                    {
                        fail InvalidFormatError{"HEVC reference picture has different dimensions"}
                    }

                    if (not frame.chromaWidth) != monochrome
                    {
                        fail UnsupportedFormatError{"HEVC reference picture has different color components"}
                    }
                }

                .refList.frames[list, index]   = frame
                .refList.poc[list, index]      = tempPoc[list, source]
                .refList.longTerm[list, index] = tempLong[list, source]
            }

            .refList.count[list] = header.numRefIdx[list]
        }
    }
}
