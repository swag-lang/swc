//! Format: H.264/AVC Annex B elementary byte stream.
//! Supported: Frames, field pairs and lone fields, multiple slices, picture reordering, and seeks to IDR pictures and recovery points.
//! Supported: Streams cut out of a longer one, whose pictures before the first of those are left out, and those a gradual refresh has not completed.
//! Supported: Several parameter sets and their redefinition, new picture dimensions included, and MMCO 5 picture order resets.
//! Supported: Slices with a damaged header, which are left out.
//! Not supported: Container timestamps, and gradual refresh of interlaced pictures and separate colour planes.
//! Role: This file indexes byte ranges and feeds the decoded-picture stream.
//
#global namespace H264
#global internal

using Core, Core.Errors, Pixel

// The decoder caps every slice-header reference list and marking-operation list.
private const MaxAnnexSliceHeader = 16 * 1024_u64

// Compares the elements that identify the primary coded picture, section 7.4.1.2.4.
// Separate colour-plane slices of the picture share this identity.
func samePicture(a, b: SliceHeader, aIsReference, bIsReference: bool)->bool
{
    return a.frameNum == b.frameNum and
           a.structure == b.structure and
           a.ppsId == b.ppsId and
           aIsReference == bIsReference and
           a.pocLsb == b.pocLsb and
           a.deltaPocBottom == b.deltaPocBottom and
           a.deltaPoc0 == b.deltaPoc0 and
           a.deltaPoc1 == b.deltaPoc1 and
           a.isIdr == b.isIdr and
           a.idrPicId == b.idrPicId
}

// Tells whether `second` is the other field of the frame that `first` starts.
//
// It has the other parity and the same frame number, which counts from zero again after a first
// field that resets the order.
func completesFrame(first, second: SliceHeader, firstResets: bool)->bool
{
    return second.structure == StructureFrame - first.structure and second.frameNum == (firstResets ? 0 : first.frameNum)
}

// One byte offset per frame, whose two fields are access units of their own, and just enough codec state to compute display order.
#[Swag.NoCopy]
private struct AnnexIndex
{
    frames:      Array!{SampleEntry}
    probe:       Decoder
    sets:        Array!{AnnexPictureSet}     // Every definition of a parameter set, in stream order.
    sequence:    AnnexPictureSet             // The sets the first picture uses.
    pictureSet:  AnnexPictureSet
    frameRate:   FrameRate
    firstHeader: SliceHeader
    start:       u64
    group:       s64
    order:       s64
    hasPicture:  bool
    hasDropped:  bool     // Pictures were left out before the first one that can start a decode.
    isReference: bool
    startsIdr:   bool
    awaitsField: bool     // The current frame has only one field so far.
    fieldResets: bool     // That field restarts the picture order and the frame numbers.
    leadStart:   u64      // Where the units found after that field begin, or zero.

    gap:     AnnexBGap      // Damaged slices since the current picture.
    lostIdr: bool           // One of them starts a sequence.
    problem: Swag.Error     // What is wrong with the first of all.

    recovery:      RecoveryPoint            // The one that precedes the next picture.
    startsSync:    bool                     // The current picture and what is shown after it need nothing before it.
    syncOrder:     s64                      // Order of the last such picture.
    hasSecondSync: bool                     // The index has such a picture after its first one.
    isOpenGroup:   bool                     // That picture is no IDR: pictures shown before it can follow it.
    leftOut:       u32                      // Leading reference pictures left out since the last one of the index.
    refreshes:     Array!{RefreshPoint}     // The gradual refreshes, the last of which can still be in progress.
    isRefreshing:  bool
    captions:      Subtitle.CaptionData     // Closed captions of the pictures.
    refreshStart:  u32     // Frame number of the picture that started that one.
    refreshDelay:  u32
}

// What `AnnexPictureSet.key` holds for the sequence and picture sets of each identifier.
private const SequenceSetKey = 1_u32
private const PictureSetKey  = 33_u32

impl AnnexIndex
{
    mtd read(source: *ByteSource) fail
    {
        var scanner: AnnexBScanner
        try scanner.open(source)

        var unit: AnnexBNal
        while try scanner.next(source, ref unit)
        {
            if unit.payload - .start > MaxAnnexAccessUnit or unit.size > MaxAnnexAccessUnit
            {
                fail UnsupportedFormatError{"H.264 Annex B access unit exceeds the size limit"}
            }

            try source.seek(unit.payload)
            let nal     = try source.readByte()
            let kind    = nal & 31
            let isSlice = kind == 1 or kind == 2 or kind == 5
            if nal & 0x80 and not isSlice
            {
                fail InvalidFormatError{"H.264 NAL unit has a set forbidden bit"}
            }

            // These units lead the next picture even if it carries no access unit delimiter.
            if .hasPicture and (kind == 6 or kind == 7 or kind == 8 or kind == 9)
            {
                if not .awaitsField
                {
                    try .finishPicture(unit.start)
                }
                else if not .leadStart
                {
                    .leadStart = unit.start
                }
            }

            switch kind
            {
            case 1, 2, 5: try .readSliceOrGap(source, unit, nal)
            case 6:       try .readMessages(source, unit)
            case 7, 8:    try .readParameterSet(source, unit)

            // Residual partitions follow their slice, and extensions their base picture.
            case 3, 4, 9, 10, 11, 12, 13, 14, 15, 19, 20, 21: break
            case 0:  fail InvalidFormatError{"H.264 Annex B stream carries a reserved NAL header"}
            default: fail UnsupportedFormatError{"H.264 Annex B stream carries an unsupported NAL type"}
            }
        }

        if .hasPicture
        {
            try .finishPicture(source.size())
        }

        if not .frames.count
        {
            try .problem.raise()
            if .hasDropped
            {
                fail UnsupportedFormatError{"H.264 Annex B stream has no IDR picture or recovery point to start from"}
            }

            fail InvalidFormatError{"H.264 Annex B stream has no coded picture"}
        }

        try .settleRefreshes()
    }

    private mtd readMessages(source: *ByteSource, unit: AnnexBNal) fail
    {
        let size = Math.min(unit.size - 1, MaxAnnexSliceHeader)
        if not size
        {
            return
        }

        let bytes = try source.peek(size)
        unescapeRbsp(ref .probe.rbsp, bytes[until size])
        .captions.picture = cast(u32, .frames.count)
        .captions.addMessages(.probe.rbsp.toSlice())
        let point = RecoveryPoint.find(.probe.rbsp.toSlice())
        if point.isFound
        {
            .recovery = point
        }
    }

    // Reports whether a decode can start at the picture of `slice`, which has `recovery` before it.
    private mtd const canStart(slice: *const Slice, recovery: RecoveryPoint, isReference: bool)->bool
    {
        if slice.header.isIdr
        {
            return true
        }

        if not recovery.isFound
        {
            return false
        }

        return slice.header.type == SliceTypeI and not recovery.delay or .startsRefresh(recovery, isReference)
    }

    // Reports whether a gradual refresh starts at a picture that is no IDR one.
    //
    // It takes a reference picture, whose refreshed blocks others predict from, and some time. The
    // message in front of any other picture belongs to one that was lost.
    private mtd const startsRefresh(recovery: RecoveryPoint, isReference: bool)->bool
    {
        let sps = unwrap .probe.sps
        return recovery.isFound and
               recovery.delay != 0 and
               isReference and
               sps.frameMbsOnly and
               not sps.separateColourPlanes
    }

    // Follows the gradual refreshes up to the picture of `slice`, the next one of the index.
    private mtd followRefresh(slice: *const Slice, recovery: RecoveryPoint, isReference, resetsOrder: bool)
    {
        let sample = cast(u32, .frames.count)
        if .isRefreshing
        {
            let span     = 1_u32 << .probe.sps!.log2MaxFrameNum
            let distance = (slice.header.frameNum - #wrap .refreshStart) & (span - 1)
            if slice.header.isIdr or resetsOrder or (isReference and distance >= .refreshDelay)
            {
                .isRefreshing = false
                .refreshes[.refreshes.count - 1].ready = sample
            }
        }

        // A refresh that only comes close to the original is no use to a seek, which has better
        // places to start from.
        let isGradual = not slice.header.isIdr and not .startsSync and .startsRefresh(recovery, isReference)
        if isGradual and not .isRefreshing and (recovery.isExact or not sample)
        {
            .refreshes.add({sample: sample, ready: sample})
            .isRefreshing = true
            .refreshStart = slice.header.frameNum
            .refreshDelay = recovery.delay
        }
    }

    // Forgets the refresh the stream ends in, and hides the pictures of the one it starts with.
    private mtd settleRefreshes() fail
    {
        if .isRefreshing
        {
            discard .refreshes.popBack()
        }

        if .frames[0].isSync
        {
            return
        }

        if not .refreshes.count or .refreshes[0].sample
        {
            fail UnsupportedFormatError{"H.264 Annex B stream ends before its first refresh is complete"}
        }

        .frames[0].isSync = true
        let first = .frames[.refreshes[0].ready].presentationTime
        for ref frame in .frames where frame.presentationTime < first
        {
            frame.presentationTime = NoDisplaySampleTime
        }
    }

    // Records a definition with the first picture that decodes after it.
    private mtd readParameterSet(source: *ByteSource, unit: AnnexBNal) fail
    {
        if unit.size > Swag.U16.Max
        {
            fail UnsupportedFormatError{"H.264 Annex B parameter set exceeds the configuration size limit"}
        }

        try source.seek(unit.payload)
        let nal    = (try source.peek(unit.size))[until unit.size]
        let stored = try .probe.readParameterSet(nal, readVuiTiming: true)
        if not stored.isNew
        {
            return
        }

        // A set between the two fields of a frame lies inside the sample of that frame, and is
        // only missing from what a decoder reads when it starts after it.
        let isSequence = (nal[0] & 31) == 7
        let sample     = .frames.count + (.hasPicture ? 1 : 0)
        .sets.add({
            offset: unit.payload,
            sample: cast(u32, sample),
            size: cast(u16, unit.size),
            key: cast(u16, (isSequence ? SequenceSetKey : PictureSetKey) + stored.id)})
    }

    // Reports whether the picture set that the slice in `probe.rbsp` names has been read.
    private mtd const knowsPictureSet()->bool
    {
        var bits: BitReader
        bits.init(.probe.rbsp.toSlice())
        discard bits.ue()
        discard bits.ue()
        let id = bits.ue()
        return not bits.overran and id < .probe.ppsSet.count and .probe.ppsSet[id].valid
    }

    // Reads a slice, and leaves it out when its header is damaged.
    private mtd readSliceOrGap(source: *ByteSource, unit: AnnexBNal, nal: u8) fail
    {
        var problem: Swag.Error
        catch .readSlice(source, unit, nal) into problem
        if not (problem.value() is InvalidFormatError)
        {
            try problem.raise()
            return
        }

        if .problem.isEmpty()
        {
            .problem = problem
        }

        .recovery = {}

        // The slice may be the second field of a frame, which does not decode without it.
        if .awaitsField
        {
            return
        }

        .lostIdr = .lostIdr or (nal & 31) == 5
        .gap.add(unit)
        if not .hasPicture
        {
            .hasDropped = true
            .passGap()
        }
    }

    // Goes on after the damaged slices, which belong to no picture of the index.
    private mtd passGap()
    {
        .start = .gap.end
        .gap   = {}
        if .lostIdr
        {
            // The pictures after a lost IDR one count from it, and follow all those before it.
            .lostIdr = false
            .group   += 1
            .probe.resetOrderAfterMarking(0)
        }
    }

    private mtd readSlice(source: *ByteSource, unit: AnnexBNal, nal: u8) fail
    {
        if nal & 0x80
        {
            fail InvalidFormatError{"H.264 NAL unit has a set forbidden bit"}
        }

        let refIdc      = cast(u32, nal) >> 5
        let isIdr       = (nal & 31) == 5
        let isReference = refIdc != 0
        if isIdr and not isReference
        {
            fail InvalidFormatError{"H.264 IDR picture has a non-reference NAL header"}
        }

        let size  = Math.min(unit.size - 1, MaxAnnexSliceHeader)
        let bytes = try source.peek(size)
        unescapeRbsp(ref .probe.rbsp, bytes[until size])

        // A stream cut out of a longer one can start before its first parameter sets.
        if not .frames.count and not .hasPicture and not .knowsPictureSet()
        {
            .hasDropped = true
            .start      = unit.payload + unit.size
            return
        }

        .probe.markingParsed = false
        .probe.mmcoOps.clear()
        var slice: Slice
        if not (try slice.parseHeader(ref .probe, refIdc, isIdr))
        {
            return
        }

        if .hasPicture and samePicture(.firstHeader, slice.header, .isReference, isReference)
        {
            // The second field may predict from the first one.
            let isInFirstField = .awaitsField or slice.header.structure == StructureFrame
            if .startsSync and not .startsIdr and isInFirstField and slice.header.type != SliceTypeI
            {
                .startsSync = false
                let sps = unwrap .probe.sps
                if not .frames.count and sps.frameMbsOnly and not sps.separateColourPlanes
                {
                    .refreshes.add({sample: 0, ready: 0})
                }
            }

            // This picture is not whole anyway.
            if not .gap.isEmpty()
            {
                .gap.add(unit)
            }

            return
        }

        let isSecondField = .hasPicture and .awaitsField and completesFrame(.firstHeader, slice.header, .fieldResets)
        if .hasPicture and not isSecondField
        {
            try .finishPicture(.leadStart ? .leadStart : unit.start)
        }

        let recovery = .recovery
        .recovery = {}
        if not .frames.count and not isSecondField and not .canStart(ref slice, recovery, isReference)
        {
            .hasDropped = true
            .start      = unit.payload + unit.size
            return
        }

        if .frames.count and slice.header.noPriorOutput
        {
            fail UnsupportedFormatError{"H.264 Annex B stream suppresses earlier pictures at an IDR"}
        }

        let resetsOrder = .probe.resetsOrder()

        if not .frames.count and not .hasPicture
        {
            .sequence   = AnnexPictureSet.definition(.sets.toSlice(), SequenceSetKey + slice.pps!.spsId)
            .pictureSet = AnnexPictureSet.definition(.sets.toSlice(), PictureSetKey + slice.header.ppsId)
            .frameRate  = .probe.sps!.frameRate
        }

        if (isSecondField ? resetsOrder : isIdr or resetsOrder) and .frames.count
        {
            .group += 1
        }

        .probe.isRefPicture = isReference
        var poc = 0_s32
        if resetsOrder
        {
            .probe.resetOrderAfterMarking(slice.header.deltaPocBottom)
        }
        else
        {
            poc = .probe.computePoc(ref slice.header)
        }

        if not isSecondField
        {
            .startsSync = isIdr or (recovery.isFound and not recovery.delay and slice.header.type == SliceTypeI)
            .followRefresh(ref slice, recovery, isReference, resetsOrder)
        }

        // Each picture order group covers the complete signed POC range.
        let order = .group * (1_s64 << 32) + cast(s64, poc)
        if not isSecondField
        {
            .order     = order
            .startsIdr = isIdr
        }

        // A frame displays from the earlier of its two fields.
        .order       = Math.min(.order, order)
        .firstHeader = slice.header
        .isReference = isReference
        .hasPicture  = true
        .awaitsField = slice.header.structure != StructureFrame and not isSecondField
        .fieldResets = resetsOrder
        .leadStart   = 0
    }

    private mtd finishPicture(end: u64) fail
    {
        if .gap.isEmpty()
        {
            try .storePicture(end)
            return
        }

        try .storePicture(.gap.start)
        .passGap()
    }

    private mtd storePicture(end: u64) fail
    {
        let size = end - .start
        if size > MaxAnnexAccessUnit
        {
            fail UnsupportedFormatError{"H.264 Annex B access unit exceeds the size limit"}
        }

        var isLeading = false
        if .startsSync
        {
            .syncOrder   = .order
            .isOpenGroup = not .startsIdr
        }
        else if .isOpenGroup and .order < .syncOrder
        {
            // The references of the first ones went with whatever preceded the stream.
            if not .hasSecondSync
            {
                .leftOut += .isReference ? 1 : 0
                .leaveOut(end)
                return
            }

            isLeading = true
        }

        if .frames.count == MaxAnnexFrames
        {
            fail UnsupportedFormatError{"H.264 Annex B stream exceeds 1048576 pictures"}
        }

        .hasSecondSync = .hasSecondSync or (.startsSync and .frames.count != 0)
        .frames.add({offset: .start, size: size, presentationTime: .order, isSync: .startsSync, needsBeforeSync: isLeading, leftOutBefore: .startsSync ? 0 : .leftOut})
        .leftOut    = 0
        .start      = end
        .hasPicture = false
    }

    // Leaves the current picture out of the index.
    private mtd leaveOut(end: u64)
    {
        // A set between its two fields was recorded for the picture after it.
        var index = .sets.count
        while index and .sets[index - 1].sample > .frames.count
        {
            index -= 1
            .sets[index].sample = cast(u32, .frames.count)
        }

        .captions.keepPictures(.frames.count)
        .start      = end
        .hasPicture = false
    }

    // Builds the configuration record of the first picture.
    mtd configuration(source: *ByteSource)->Array!{u8} fail
    {
        var bytes:     Array!{u8}
        let delimiter: [3] u8 = [0, 0, 1]
        for set in [.sequence, .pictureSet]
        {
            bytes.add(delimiter)
            try source.seek(set.offset)
            bytes.add((try source.peek(set.size))[until set.size])
        }

        var initial = try AnnexBAccessUnit.parse(bytes.toSlice())
        return #move initial.decoderConfig
    }
}

#[Swag.NoCopy, Swag.ReflectPublic]
struct AnnexBReader
{
    stream:    AvcStream
    captions:  Array!{Subtitle.Track}
    skipsText: bool
}

impl IDecoder for AnnexBReader
{
    mtd impl format()->StreamFormat => {"H.264 Annex B elementary stream", ".h264;.264"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var index: AnnexIndex
        try index.read(source)
        let config = try index.configuration(source)
        let rate   = index.frameRate.isValid() ? index.frameRate : (try FrameRate.create(25, 1))

        // The configuration carries one set of each kind, which is all that most streams have.
        .stream.readsAnnexB = true
        if index.sets.count > 2
        {
            .stream.annexSets = #move index.sets
        }

        .stream.refreshes = #move index.refreshes

        let sampleCount = index.frames.count
        try .stream.open(config.toSlice(), #move index.frames)
        if not .skipsText
        {
            let shown    = .stream.IPictureTrack.frameCount()
            let interval = 1 / rate.framesPerSecond()
            var times: Array!{f64}
            times.resize(sampleCount)
            times.fill(-1)
            for rank in shown
            {
                times[.stream.IPictureTrack.sampleIndexAtRank(rank)] = rank * interval
            }

            .captions = index.captions.decode(times.toSlice(), shown * interval)
        }

        let display = pictureDisplaySize(.stream.width, .stream.height, .stream.sampleAspectWidth, .stream.sampleAspectHeight)
        return {
            width: .stream.width,
            height: .stream.height,
            displayWidth: display.width,
            displayHeight: display.height,
            codecName: "H.264 / AVC",
            frameRate: rate,
            frameCount: .stream.IPictureTrack.frameCount()}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .stream.IPictureTrack.frameCount()
        {
            fail BadParameterError{"H.264 Annex B frame index exceeds the frame count"}
        }

        .stream.IPictureTrack.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .stream.IPictureDecoder.decodeNext(source, target)

    // The pictures a gradual refresh hides at the start are no frames, so the first frame needs none.
    mtd impl syncFrameAt(index: u64)->u64 => index ? .stream.IPictureTrack.syncRankAt(index) : 0
}

impl IPlanarDecoder for AnnexBReader
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .stream.IPictureDecoder.decodeNextPlanes(source, target)
}

impl IDeepDecoder for AnnexBReader
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .stream.IPictureDecoder.decodeNextDeep(source, target)
}

impl ISubtitleDecoder for AnnexBReader
{
    mtd const impl subtitleTrackCount()->u32 => cast(u32, .captions.count)

    mtd const impl subtitleTrack(index: u32)->maybe *const Subtitle.Track => index < .captions.count ? ref .captions[index] : null
}

impl IPictureOnlyDecoder for AnnexBReader
{
    mtd impl skipOtherTracks() { .skipsText = true; }
}
