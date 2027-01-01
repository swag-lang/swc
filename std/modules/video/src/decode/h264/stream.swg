//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns NAL-unit traversal and emulation-prevention removal.
//
#global namespace H264

using Core, Core.Errors, Pixel

private const AvcMaxReorder    = 34_u64
private const AvcNoDisplayRank = Swag.U32.Max     // Of a sample that is decoded and never shown.

// What one picture in flight costs: its samples, the macroblocks and per-block grids the entropy
// decoder fills, and the reference pictures it still holds.
private const AvcBytesPerLanePixel = 7_u64

// Drives an indexed H.264 stream independently of its container.
//
// Several complete decoder contexts run pictures concurrently. The owner publishes the
// prediction setup of picture N before its CABAC data starts, immediately prepares N+1 from that
// state, then starts one frame job per context. A frame job waits only when reconstruction needs
// pixels from an earlier reference picture. Stored decode order is joined before display order is
// resolved, so the public reader contract remains deterministic.
struct AvcStream
{
    decoders:     Array!{H264.Decoder}     // One for each lane.
    lanes:        FrameLanes!{H264.Frame}
    payloads:     Array!{Array!{u8}}
    frames:       Array!{SampleEntry}      // Samples in decode order.
    rankOfSample: Array!{u32}              // Display rank of each decode-order sample.
    sampleAtRank: Array!{u32}              // Decode-order sample of each display rank.
    syncFlags:    Array!{u8}               // Whether each sample starts a clean decode.
    refreshes:    Array!{RefreshPoint}     // Gradual refreshes a seek can start from, in decode order.
    assumedSync:  bool                     // The first sample was taken to start one for want of any mark.
    positioned:   bool                     // A position was chosen rather than merely assumed.
    pending:      Array!{RankedPicture!{H264.Frame}}     // Decoded frames waiting for their display turn.

    failure:       Swag.Error      // What stopped the decode. The pictures queued before it are still right.
    hasStalled:    bool            // Nothing is decoded any more until the queued pictures are taken.
    needsRestart:  bool            // The decoded pictures went with a failure, and the next position starts afresh.
    emptyRanks:    Array!{u32}     // Ranks of samples that turned out to carry no picture.
    joinedSamples: u64             // Samples read with the current one because they hold its second field.

    reachedEnd:         bool
    skipBefore:         u64
    askedRank:          u64     // Position last asked for, which can be one that nothing is shown for.
    readsAnnexB:        bool
    annexSets:          Array!{AnnexPictureSet}     // Every definition of a stream that has several, in stream order.
    annexPacket:        Array!{u8}                  // Conversion scratch shared by the frame submitter.
    prefix:             Array!{u8}                  // Bytes the container took off the front of every stored frame.
    sampleSets:         Array!{Array!{u8}}          // Parameter sets that samples of a container ask for by number.
    decodeLimit:        u64 = Swag.U64.Max          // Exclusive decode-order ceiling during seek preroll.
    nextDecode:         u64                         // Next sample to hand a frame context.
    nextRank:           u64                         // Display rank the next decode call returns.
    firstChecked:       bool                        // The first sample was asked whether it can start a decode.
    encoderChanges:     bool                        // A later sequence may need the same question.
    encoderKnown:       bool                        // The first sample was asked which encoder wrote the stream.
    startSample:        u64                         // Sample of the first picture the decode in progress started from.
    emptyStarts:        u64                         // Samples without a picture between the sync sample and that one.
    hasNoStart:         bool                        // No sample was found to start a decode from, and any one is tried.
    lastSync:           u64                         // Latest sync sample handed to a frame context.
    width:              s32
    height:             s32
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
    initialColor:       AvcColorDescription
    output:             DisplayOutput
}

impl AvcStream
{
    // Configures every decoder context and builds the display-order tables.
    mtd open(config: [..] const u8, frames: #move Array!{SampleEntry}, containerWidth = 0_s32, containerHeight = 0_s32) fail
    {
        if not config.count
        {
            fail InvalidFormatError{"H.264 track has no decoder configuration"}
        }

        .decoders.clear()
        .decoders.resize(1)
        .decoders[0].containerWidth  = containerWidth
        .decoders[0].containerHeight = containerHeight
        try .decoders[0].configure(config)
        let sps = .decoders[0].firstSps()
        if not sps
        {
            fail InvalidFormatError{"H.264 decoder configuration has no sequence parameter set"}
        }

        .width              = sps.width()
        .height             = sps.height()
        .sampleAspectWidth  = sps.sampleAspectWidth
        .sampleAspectHeight = sps.sampleAspectHeight

        .initialColor = {}
        if sps.hasVideoSignal
        {
            .initialColor.range = sps.fullRange ? .Full : .Limited
        }

        if sps.hasColorDescription
        {
            .initialColor.hasColorDescription = true
            .initialColor.primaries = sps.colorPrimaries
            .initialColor.transfer  = sps.transferCharacteristics
            .initialColor.matrix    = sps.matrixCoefficients
        }

        let pixels = cast(u64, sps.mbWidth) * cast(u64, sps.mbHeight) * 256

        // Separate-colour pictures publish their state after all three planes decode.
        let lanes = sps.separateColourPlanes ? 1_u32 : frameLaneCount(pixels, pixels * AvcBytesPerLanePixel)

        // The first decoder told how many a picture of this size needs. All of them start afresh.
        .lanes.resize(lanes)
        .payloads.resize(lanes)
        .decoders.clear()
        .decoders.resize(lanes)
        for ref decoder in .decoders
        {
            decoder.containerWidth  = containerWidth
            decoder.containerHeight = containerHeight
            try decoder.configure(config)
        }

        try .installFrames(#move frames)
    }

    // Replaces the container window while retaining the configured decoder contexts.
    // The first sample must start a clean decode, as it does after a Matroska cue seek.
    mtd replaceFrames(frames: #move Array!{SampleEntry}) fail
    {
        .lanes.wait()
        me.IPictureTrack.releasePending()
        .clearLanes()
        for ref decoder in .decoders
        {
            decoder.restart()
        }

        .startAt(0)
        .hasNoStart  = false
        .askedRank   = 0
        .nextRank    = 0
        .skipBefore  = 0
        .decodeLimit = Swag.U64.Max
        .reachedEnd  = false
        .positioned  = false
        .refreshes.clear()
        .emptyRanks.clear()
        .forgetFailure()
        try .installFrames(#move frames)
    }

    private mtd installFrames(frames: #move Array!{SampleEntry}) fail
    {
        .frames = #move frames
        let count = .frames.count

        // Display ranks: stable order of the composition times. Real streams are already
        // nearly sorted, off by at most the reorder depth, so an insertion pass is linear.
        var order: Array!{u32}
        order.reserve(count)
        for index in count
        {
            if .frames[index].presentationTime == NoDisplaySampleTime
            {
                continue
            }

            var position = order.count
            while position > 0 and .frames[cast(u64, order[position - 1])].presentationTime > .frames[index].presentationTime
            {
                position -= 1
                if .readsAnnexB and order.count - position > AvcMaxReorder
                {
                    fail InvalidFormatError{"H.264 Annex B stream exceeds the picture reorder limit"}
                }
            }

            order.insertAt(position, cast(u32, index))
        }

        .rankOfSample.clear()
        .sampleAtRank.clear()
        .rankOfSample.resize(count)
        if order.count < count
        {
            for ref rank in .rankOfSample
            {
                deref rank = AvcNoDisplayRank
            }
        }

        .sampleAtRank.resize(order.count)
        for rank in order.count
        {
            .sampleAtRank[rank] = order[rank]
            .rankOfSample[cast(u64, order[rank])] = cast(u32, rank)
        }

        .syncFlags.clear()
        .syncFlags.resize(count)
        var marked = false
        for index in count where .frames[index].isSync
        {
            .syncFlags[index] = 1
            marked = true
        }

        // A container that marks nothing says nothing, and the first sample is then the only place
        // a decode can start. One that marks something is believed about the rest: a stream clipped
        // in the middle of a group has no clean start before its first marked sample, and assuming
        // one there decodes slices whose references were cut away with the file they came from.
        .assumedSync = count != 0 and not marked
        if .assumedSync
        {
            .syncFlags[0] = 1
        }
    }

    // Extends a running stream and merges presentation order beyond the consumed prefix.
    //
    // Container chunks are decode-order boundaries, not presentation-order boundaries: B-frames
    // from a new chunk can precede the tail of the previous one. Ranks already returned remain
    // fixed. The live decode pipeline continues when the insertion is beyond every sample already
    // handed to it; only an overlap with in-flight work requires a restart from the preceding sync.
    mtd appendFrames(frames: [..] const SampleEntry) fail
    {
        if not frames.count
        {
            return
        }

        if frames.count > Swag.U32.Max - .frames.count
        {
            fail OverflowError{"H.264 video sample table is too large"}
        }

        let first = .frames.count
        var order: Array!{u32}
        order.reserve(frames.count)
        for index in frames.count
        {
            var position = order.count
            while position > 0 and frames[cast(u64, order[position - 1])].presentationTime > frames[index].presentationTime
            {
                position -= 1
            }

            order.insertAt(position, cast(u32, index))
        }

        let mutableRank = Math.min(.nextRank, .sampleAtRank.count)
        if mutableRank and frames[cast(u64, order[0])].presentationTime < me.IPictureTrack.presentationTimeAtRank(mutableRank - 1)
        {
            fail InvalidFormatError{"H.264 container chunk overlaps pictures already presented"}
        }

        let firstNewTimestamp = frames[cast(u64, order[0])].presentationTime
        var insertionRank     = mutableRank
        while insertionRank < first and me.IPictureTrack.presentationTimeAtRank(insertionRank) <= firstNewTimestamp
        {
            insertionRank += 1
        }

        var stableRank = mutableRank
        for sample in Math.min(.nextDecode, first)
        {
            stableRank = Math.max(stableRank, cast(u64, .rankOfSample[sample]) + 1)
        }

        let restart = insertionRank < stableRank

        var merged: Array!{u32}
        merged.reserve(first + frames.count)
        if mutableRank
        {
            merged.add(.sampleAtRank.toSlice()[0 until mutableRank])
        }

        var oldRank = mutableRank
        var newRank = 0_u64
        while oldRank < first or newRank < order.count
        {
            let useOld = newRank >= order.count or (oldRank < first and me.IPictureTrack.presentationTimeAtRank(oldRank) <= frames[cast(u64, order[newRank])].presentationTime)
            if useOld
            {
                merged.add(.sampleAtRank[oldRank])
                oldRank += 1
            }
            else
            {
                merged.add(cast(u32, (first + cast(u64, order[newRank]))))
                newRank += 1
            }
        }

        if restart
        {
            .lanes.wait()
            me.IPictureTrack.releasePending()
            .clearLanes()
            for ref decoder in .decoders
            {
                decoder.restart()
            }
        }

        .hasNoStart = false
        .frames.add(frames)
        .syncFlags.resize(.frames.count)
        for localSample in frames.count
        {
            let sample = first + localSample
            if .frames[sample].isSync
            {
                .syncFlags[sample] = 1
            }
        }

        // A first sample taken to start a clean decode only because nothing said otherwise gives
        // that up as soon as the container marks one it does mark.
        if .assumedSync
        {
            for localSample in frames.count where frames[localSample].isSync
            {
                .syncFlags[0] = cast(u8, (.frames[0].isSync ? 1 : 0))
                .assumedSync  = false
                break
            }
        }

        .sampleAtRank = #move merged
        .rankOfSample.resize(.frames.count)
        for rank in mutableRank until .sampleAtRank.count
        {
            .rankOfSample[cast(u64, .sampleAtRank[rank])] = cast(u32, rank)
        }

        .reachedEnd = false
        if not restart
        {
            return
        }

        let nextSample = cast(u64, .sampleAtRank[.nextRank])
        var sync       = nextSample
        while sync > 0 and (.syncFlags[sync] == 0 or .rankOfSample[sync] > .nextRank)
        {
            sync -= 1
        }

        .startAt(sync)
        .skipBefore = .nextRank
    }

    mtd opDrop()
    {
        .lanes.wait()
        me.IPictureTrack.releasePending()
        .clearLanes()
        .lanes.shutdown()
    }

    private mtd forgetFailure()
    {
        .failure.reset()
        .hasStalled   = false
        .needsRestart = false
    }

    // Drops everything decoded when a picture could not be: its successors would predict from it.
    private mtd abandonDecode()
    {
        .lanes.wait()
        me.IPictureTrack.releasePending()
        .clearLanes()
        .forgetFailure()
        .positioned   = false
        .needsRestart = true
    }

    // Releases every pending frame whose display rank precedes `rank`.
    mtd releasePendingBelow(rank: u64)
    {
        var index = 0_u64
        while index < .pending.count
        {
            if .pending[index].rank < rank
            {
                .decoders[0].releaseFrame(unwrap .pending[index].frame)
                .pending.removeAt(index)
                continue
            }

            index += 1
        }
    }

    // Releases the queued pictures and frees their lanes.
    private mtd clearLanes()
    {
        while .lanes.queued
        {
            let {lane, frame} = .lanes.dropOldest()
            if frame
            {
                .decoders[lane].releaseFrame(frame)
            }

            .decoders[lane].discardAccessUnit()
        }

        .lanes.reset()
    }

    // Installs the parameter sets in force at `sample` on a lane that did not read the pictures
    // before it. The sets the sample itself carries are read with it.
    private mtd installAnnexSets(source: *ByteSource, sample: u64, lane: u32) fail
    {
        let count = AnnexPictureSet.countAt(.annexSets.toSlice(), sample)
        for entry in AnnexPictureSet.latestByKey(.annexSets[0 until count])
        {
            try source.seek(entry.offset)
            let bytes = try source.peek(entry.size)
            discard try .decoders[lane].readParameterSet(bytes[until entry.size])
        }
    }

    // Moves the decode to a sync sample. Nothing is queued.
    private mtd startAt(sample: u64)
    {
        .nextDecode  = sample
        .startSample = sample
        .emptyStarts = 0
    }

    // Withdraws the mark of a first sample that holds no picture, or one that predicts from
    // pictures its file does not have, when the decode can start later, and moves the stream
    // there. A file cut out of a longer one often marks its first sample whatever that is.
    private mtd yieldsFirstSync(source: *ByteSource, lane: u32, sample: [..] const u8)->bool fail
    {
        .firstChecked = true
        if not .syncFlags[0] or .decoders[lane].startsWithIntra(sample)
        {
            return false
        }

        let ready = try .refreshEnd(source, lane, 0)
        if ready
        {
            .refreshes.insertAt(0, {sample: 0, ready: cast(u32, ready)})
        }

        .syncFlags[0] = 0
        if not try .findStart(source, lane)
        {
            .hasNoStart   = true
            .syncFlags[0] = 1
            return false
        }

        .positioned = false
        me.IPictureTrack.seekTo(.askedRank)
        .lanes.free(lane)
        return true
    }

    // Reports whether a decode has a sample to start from. When no mark is left, the first samples
    // are searched for IDR pictures and recovery points.
    private mtd findStart(source: *ByteSource, lane: u32)->bool fail
    {
        const MaxSearchSamples = 2048_u64
        for flag in .syncFlags where flag
        {
            return true
        }

        if not .refreshes.isEmpty()
        {
            return true
        }

        let decoder = ref .decoders[lane]
        var bytes:   Array!{u8}
        var isFound: bool
        var empties: u64
        for index in Math.min(MaxSearchSamples, .frames.count)
        {
            try readStoredFrame(source, .frames[index], .prefix.toSlice(), ref bytes)
            if not decoder.hasPicture(bytes.toSlice())
            {
                empties += 1
                continue
            }

            // The parameter sets of the picture can come in samples of their own.
            let start = index - empties
            let point = decoder.recoveryPoint(bytes.toSlice())
            empties = 0
            if decoder.isIdr(bytes.toSlice()) or
               (point.isFound and not point.delay and decoder.startsWithIntra(bytes.toSlice()))
            {
                .syncFlags[start] = 1
                isFound = true
                continue
            }

            // One refresh is enough to start with, and finding its end reads all of it.
            if point.isFound and .refreshes.isEmpty()
            {
                let ready = try .refreshEnd(source, lane, index)
                if ready
                {
                    .refreshes.add({sample: cast(u32, index), ready: cast(u32, ready)})
                    isFound = true
                }
            }
        }

        return isFound
    }

    // Withdraws the mark of a sync sample that predicts from the pictures before it, and starts the
    // decode somewhere else. Writers mark the pictures that start a gradual refresh this way.
    private mtd replaceFalseSync(source: *ByteSource, lane: u32) fail
    {
        let sample = .startSample
        let ready  = try .refreshEnd(source, lane, sample)
        if ready > sample
        {
            var index = .refreshes.count
            while index and .refreshes[index - 1].sample > sample
            {
                index -= 1
            }

            .refreshes.insertAt(index, {sample: cast(u32, sample), ready: cast(u32, ready)})
        }

        .syncFlags[sample - .emptyStarts] = 0
        .hasNoStart = not try .findStart(source, lane)
        .positioned = false
        .lanes.free(lane)

        // The place chosen for the position went with the mark, and nothing decodes yet.
        .emptyRanks.clear()
        .startAt(0)
        me.IPictureTrack.seekTo(.askedRank)
    }

    // Returns the first rank that a decode from sample 0 shows right. Sample 0 is a sync sample from
    // the middle of a track, and can be an intra picture or the start of a gradual refresh.
    //
    // Returns the maximum value when it is neither, or when its refresh ends outside the window.
    mtd firstRankOfWindow(source: *ByteSource)->u64 fail
        where ends .refreshes
    {
        if not .frames.count
        {
            return 0
        }

        var bytes: Array!{u8}
        try readStoredFrame(source, .frames[0], .prefix.toSlice(), ref bytes)
        if .decoders[0].startsWithIntra(bytes.toSlice())
        {
            return .rankOfSample[0]
        }

        let ready = try .refreshEnd(source, 0, 0)
        if not ready
        {
            return Swag.U64.Max
        }

        .refreshes.insertAt(0, {sample: 0, ready: cast(u32, ready)})
        return .rankOfSample[ready]
    }

    // Returns the sample whose picture completes the gradual refresh that starts at `sample`, or
    // zero when none starts there or the stream ends before.
    private mtd refreshEnd(source: *ByteSource, lane: u32, sample: u64)->u64 fail
    {
        const MaxRefreshSamples = 2048_u64
        let decoder = ref .decoders[lane]
        var bytes: Array!{u8}
        var start: PictureNumber
        var delay: u32
        for index in sample until Math.min(sample + MaxRefreshSamples, .frames.count)
        {
            try readStoredFrame(source, .frames[index], .prefix.toSlice(), ref bytes)
            let number = decoder.pictureNumber(bytes.toSlice())
            if not number.isFound
            {
                return 0
            }

            if index == sample
            {
                let point = decoder.recoveryPoint(bytes.toSlice())
                if not point.isFound or not point.isExact or not point.delay or not number.isReference
                {
                    return 0
                }

                start = number
                delay = point.delay
                continue
            }

            let distance = (number.value - #wrap start.value) & (start.span - 1)
            if number.isIdr or number.span != start.span or (number.isReference and distance >= delay)
            {
                return index
            }
        }

        return 0
    }

    // Finds out from the first sample whether a 4:4:4 profile stream has the mistakes
    // [[Decoder.legacy444]] names, which only show in that profile.
    private mtd detectEncoder(source: *ByteSource) fail
    {
        .encoderKnown = true
        if not hasHigh444(.decoders[0])
        {
            .encoderChanges = .annexSets.count != 0
            return
        }

        if not .frames.count
        {
            return
        }

        var payload: Array!{u8}
        try readStoredFrame(source, .frames[0], .prefix.toSlice(), ref payload)
        let build = x264BuildOf(payload.toSlice())
        if .readsAnnexB
        {
            try packAnnexAccessUnit(payload.toSlice(), ref .annexPacket)
            Core.swap(ref payload, ref .annexPacket)
        }

        .chooseEncoder(payload.toSlice(), build)
    }

    // Does the same for the picture that starts the first sequence of that profile, in a stream that
    // starts with another one.
    private mtd detectLaterEncoder(sample: [..] const u8)
    {
        .encoderChanges = false
        .lanes.wait()
        .chooseEncoder(sample, x264BuildOf(sample))
    }

    private mtd chooseEncoder(sample: [..] const u8, build: u32)
    {
        let isLegacy = build ? build < X264First444Build : .parsesOnlyAsLegacy(sample)
        for ref decoder in .decoders
        {
            decoder.legacy444 = isLegacy
        }
    }

    // Reports whether a decoder holds a sequence set of the High 4:4:4 Predictive profile.
    private func hasHigh444(decoder: *const H264.Decoder)->bool
    {
        for ref sps in decoder.spsSet where sps.valid and sps.profile == 244
        {
            return true
        }

        return false
    }

    // Reports whether an access unit carries such a set.
    private mtd const carriesHigh444(sample: [..] const u8)->bool
    {
        let lengthSize = .decoders[0].nalLengthSize
        var offset     = 0_u64
        while offset + lengthSize + 2 <= sample.count
        {
            var size = 0_u64
            for _ in lengthSize
            {
                size   = (size << 8) | sample[offset]
                offset += 1
            }

            if size > sample.count - offset
            {
                return false
            }

            if size > 1 and (sample[offset] & 31) == 7 and sample[offset + 1] == 244
            {
                return true
            }

            offset += size
        }

        return false
    }

    // Reports whether a picture only parses with the coded flags of [[Decoder.legacy444]]. An
    // arithmetic decoder that reads a flag in the wrong context soon loses the slice.
    private mtd parsesOnlyAsLegacy(sample: [..] const u8)->bool
    {
        let decoder   = ref .decoders[0]
        var isDecoded = false
        for isLegacy in [false, true]
        {
            decoder.legacy444 = isLegacy
            let frame = catch decoder.decodeAccessUnit(sample) orelse null
            if frame
            {
                decoder.releaseFrame(frame)
                isDecoded = true
            }

            decoder.discardAccessUnit()
            decoder.restart()
            if isDecoded
            {
                return isLegacy
            }
        }

        return false
    }

    // Prepares and starts one complete frame thread.
    private mtd startFrame(source: *ByteSource)->bool fail
    {
        if not .encoderKnown
        {
            try .detectEncoder(source)
        }

        let lane = .lanes.reserve()
        if lane == NoFrameLane
        {
            return false
        }

        defer #fail .lanes.free(lane)

        let decoder = ref .decoders[lane]
        var hasSets = .lanes.latest != NoFrameLane or not .annexSets.count
        if .lanes.latest != NoFrameLane and lane != .lanes.latest
        {
            decoder.inheritPredictionState(ref .decoders[.lanes.latest])
        }

        let payload        = ref .payloads[lane]
        var skippedLeading = 0_u32
        while .nextDecode < .frames.count and .nextDecode < .decodeLimit
        {
            let entry = .frames[.nextDecode]
            if .syncFlags[.nextDecode]
            {
                .lastSync = .nextDecode
            }

            skippedLeading += entry.leftOutBefore

            // The references of these pictures were not decoded, and the position the decode was
            // started for comes after them on screen. Most containers do not mark them. At the start
            // of the stream, those that were asked for are tried.
            let isLeading = (.startSample != 0 or .rankOfSample[.nextDecode] < .skipBefore) and
                            .rankOfSample[.nextDecode] < .rankOfSample[.startSample] and
                            not .refreshAt(.startSample)
            if (entry.needsBeforeSync or isLeading) and .lastSync == .startSample
            {
                // The frame numbers of the next pictures count those of them that are references.
                try .readPayload(source, entry, payload)
                skippedLeading += decoder.holdsReference(payload.toSlice()) ? 1 : 0
                .nextDecode    += 1
                hasSets        = not .annexSets.count
                continue
            }

            if entry.startsSequence
            {
                decoder.restart()

                // The units that hold its sets can lie before pictures that were left out.
                hasSets = not .annexSets.count
            }

            if not hasSets
            {
                try .installAnnexSets(source, .nextDecode, lane)
                hasSets = true
            }

            try .readPayload(source, entry, payload)
            if not .readsAnnexB
            {
                try .joinSecondField(source, decoder, payload)
            }

            let startsHere    = entry.startsSequence or (.nextDecode == .startSample and .lanes.latest == NoFrameLane)
            let startsRefresh = startsHere and .refreshAt(.nextDecode)
            let isStart       = .nextDecode == .startSample and .lanes.latest == NoFrameLane and not .hasNoStart
            if isStart and not decoder.hasPicture(payload.toSlice())
            {
                .startSample += 1
                .emptyStarts += 1
                .lastSync    = .startSample
                discard try decoder.prepareAccessUnit(payload.toSlice())
                .addEmptyRank(.rankOfSample[.nextDecode])
                .nextDecode  += 1
                .decodeLimit = Math.max(.decodeLimit, .nextDecode + 1)
                continue
            }

            if .nextDecode == 0 and
               not .firstChecked and
               not startsRefresh and
               (try .yieldsFirstSync(source, lane, payload.toSlice()))
            {
                return try .startFrame(source)
            }

            if .nextDecode and
               isStart and
               not startsRefresh and
               not decoder.startsWithIntra(payload.toSlice())
            {
                // The caller asks again, once for each mark that turns out to be wrong.
                try .replaceFalseSync(source, lane)
                return true
            }

            if .encoderChanges and
               .syncFlags[.nextDecode] and
               (hasHigh444(decoder) or .carriesHigh444(payload.toSlice()))
            {
                .detectLaterEncoder(payload.toSlice())
            }

            let rank = cast(u64, .rankOfSample[.nextDecode])
            .nextDecode    += 1 + .joinedSamples
            .joinedSamples = 0
            if rank < .skipBefore and decoder.canSkipWhileSeeking(payload.toSlice())
            {
                continue
            }

            decoder.startsRefresh  = startsRefresh
            decoder.skippedLeading = skippedLeading
            if not try decoder.prepareAccessUnit(payload.toSlice())
            {
                // Other pictures do not miss it. Its parameter sets stay in force on this lane.
                .addEmptyRank(cast(u32, rank))
                continue
            }

            .lanes.tasks[lane].submit(func|decoder|()->maybe *H264.Frame fail
            {
                // A lane that shuts down before reaching this picture leaves it undecoded.
                if Swag.isCancelled()
                {
                    decoder.failPreparedAccessUnit()
                    return null
                }

                defer #fail decoder.failPreparedAccessUnit()
                return try decoder.decodePreparedAccessUnit()
            }, executor: ref .lanes.executors[lane])

            .lanes.push(lane, rank)
            return true
        }

        .lanes.free(lane)
        if .nextDecode >= .decodeLimit
        {
            return false
        }

        .reachedEnd = true
        return false
    }

    // Reads the access unit of a sample in the form the decoders take.
    private mtd readPayload(source: *ByteSource, entry: SampleEntry, payload: *Array!{u8}) fail
    {
        try readStoredFrame(source, entry, .prefix.toSlice(), payload)
        if entry.parameterSets
        {
            payload.insertAt(0, .sampleSets[entry.parameterSets - 1].toSlice())
        }

        if .readsAnnexB
        {
            try packAnnexAccessUnit(payload.toSlice(), ref .annexPacket)
            Core.swap(payload, ref .annexPacket)
        }
    }

    // Appends the second field of a frame when a container stored it in a sample of its own, after
    // the first one in `payload`. That sample then shows nothing itself.
    private mtd joinSecondField(source: *ByteSource, decoder: *const H264.Decoder, payload: *Array!{u8}) fail
    {
        // Samples without a picture can come between the two.
        const MaxSearchSamples = 4_u64
        .joinedSamples = 0
        let first = decoder.codedFields(payload.toSlice())
        if first.fields != StructureTop and first.fields != StructureBottom
        {
            return
        }

        var bytes, added: Array!{u8}
        for index in .nextDecode + 1 until Math.min(.nextDecode + 1 + MaxSearchSamples, .frames.count)
        {
            if .syncFlags[index] or .frames[index].startsSequence or .frames[index].parameterSets
            {
                return
            }

            try readStoredFrame(source, .frames[index], .prefix.toSlice(), ref bytes)
            added.add(bytes.toSlice())
            let next = decoder.codedFields(bytes.toSlice())
            if not next.hasPicture
            {
                continue
            }

            if next.fields != StructureFrame - first.fields or next.frameNum != first.frameNum
            {
                return
            }

            payload.add(added.toSlice())
            for joined in .nextDecode + 1 to index
            {
                .addEmptyRank(.rankOfSample[joined])
            }

            // The caller goes past the sample of the first field itself.
            .joinedSamples = index - .nextDecode
            return
        }
    }

    private mtd addEmptyRank(rank: u32)
    {
        if rank != AvcNoDisplayRank and rank >= .nextRank
        {
            .emptyRanks.add(rank)
        }
    }

    // Reports whether a gradual refresh starts at `sample`.
    private mtd const refreshAt(sample: u64)->bool
    {
        for entry in .refreshes where entry.sample == sample
        {
            return true
        }

        return false
    }

    // Reports whether a gradual refresh starts at `sample` and is complete at `rank`.
    private mtd const showsFrom(sample, rank: u64)->bool
    {
        for entry in .refreshes where entry.sample == sample and .rankOfSample[entry.ready] <= rank
        {
            return true
        }

        return false
    }

    // Returns the last sample a decode can start from to show `rank`, stored at `sample`, when it is
    // a gradual refresh after `sync`, and `sync` otherwise.
    private mtd const refreshBefore(sync, sample, rank: u64)->u64
    {
        var index = .refreshes.count
        while index
        {
            index -= 1
            let entry = .refreshes[index]
            if entry.sample <= sync
            {
                break
            }

            if entry.sample <= sample and .rankOfSample[entry.ready] <= rank
            {
                return entry.sample
            }
        }

        return sync
    }

    // Keeps every automatic frame context busy. A failure waits until the pictures before it are taken.
    private mtd fillFrameThreads(source: *ByteSource)
    {
        .lanes.start()
        while .lanes.queued < .lanes.count and not .reachedEnd and not .hasStalled
        {
            let isStarted = catch .startFrame(source) into .failure orelse false
            .hasStalled = not .failure.isEmpty()
            if not isStarted
            {
                break
            }
        }
    }

    // Takes the oldest queued picture and hands its lane the next one to decode.
    private mtd decodeStoredSample(source: *ByteSource)->RankedPicture!{H264.Frame} fail
    {
        if not .lanes.queued
        {
            try .failure.raise()
            fail InvalidFormatError{"H.264 stream ends before the requested frame"}
        }

        let decoded = try .lanes.takeOldest()
        if not decoded.frame
        {
            fail InvalidFormatError{"H.264 access unit carries no picture"}
        }

        .fillFrameThreads(source)
        return decoded
    }

    // Takes a display rank off the list of samples without a picture, saying whether it was on it.
    private mtd takeEmpty(rank: u64)->bool
    {
        for index in .emptyRanks.count where .emptyRanks[index] == rank
        {
            .emptyRanks.removeAt(index)
            return true
        }

        return false
    }

    // Decodes until the frame with the current display rank exists, and returns it.
    //
    // The caller owns the result for the length of one call and must release it.
    private mtd nextDisplayFrame(source: *ByteSource)->*H264.Frame fail
    {
        for
        {
            let wanted = .nextRank
            for index in .pending.count where .pending[index].rank == wanted
            {
                let frame = unwrap .pending[index].frame
                .pending.removeAt(index)
                .nextRank    = wanted + 1
                .decodeLimit = Swag.U64.Max
                return frame
            }

            // A mark that turns out to be wrong moves the position.
            .fillFrameThreads(source)
            if .nextRank != wanted
            {
                continue
            }

            if .takeEmpty(wanted)
            {
                .nextRank    = wanted + 1
                .decodeLimit = Swag.U64.Max
                fail LostPictureError{"H.264 access unit carries no picture"}
            }

            defer #fail .abandonDecode()
            let decoded = try .decodeStoredSample(source)
            if decoded.rank < wanted or decoded.rank == AvcNoDisplayRank
            {
                .decoders[0].releaseFrame(unwrap decoded.frame)
                continue
            }

            .pending.add(decoded)
            if .pending.count > AvcMaxReorder
            {
                fail InvalidFormatError{"H.264 stream reorders more than 34 frames"}
            }
        }
    }
}

internal impl IPictureTrack for AvcStream
{
    mtd impl replace(frames, _: [..] const SampleEntry) fail
    {
        var owned: Array!{SampleEntry}
        owned.add(frames)
        try .replaceFrames(#move owned)
    }

    mtd impl append(frames, _: [..] const SampleEntry) fail => try .appendFrames(frames)

    mtd const impl frameCount()->u64 => .sampleAtRank.count

    mtd const impl sampleIndexAtRank(rank: u64)->u32 => .sampleAtRank[rank]

    // Returns the container presentation timestamp of one display-order picture.
    mtd const impl presentationTimeAtRank(rank: u64)->s64
    {
        Swag.assert(rank < .sampleAtRank.count)
        return .frames[cast(u64, .sampleAtRank[rank])].presentationTime
    }

    // Returns the first display rank at or after `rank` that a clean decode shows first: that of a
    // sync sample, or that of the picture that completes a known gradual refresh.
    // Returns the stream length when none remains past `rank`.
    mtd const impl syncRankAt(rank: u64)->u64
    {
        var found = cast(u64, .sampleAtRank.count)
        for entry in .refreshes where .rankOfSample[entry.ready] >= rank
        {
            found = Math.min(found, cast(u64, .rankOfSample[entry.ready]))
        }

        for scan in rank until found where .syncFlags[cast(u64, .sampleAtRank[scan])] != 0
        {
            return scan
        }

        return found
    }

    // Positions the stream so the next decoded frame has display rank `rank`.
    mtd impl seekTo(rank: u64)
    {
        .askedRank = rank

        // The position a stream starts at is an assumption until it is worked out here, and a
        // stream clipped in the middle of a group does not start where it says it does.
        if rank == .nextRank and .positioned
        {
            return
        }

        .lanes.wait()
        var wanted = rank
        var sample = cast(u64, .sampleAtRank[wanted])
        var sync   = sample

        // A leading picture follows its sync sample in the stream and precedes it on screen. Its
        // references lie before that sample, so its decode starts at the one before.
        while sync > 0 and (.syncFlags[sync] == 0 or .rankOfSample[sync] > wanted)
        {
            sync -= 1
        }

        // A stream that begins in the middle of a group holds no picture standing on its own
        // before its first sync point: the pictures ahead of it were cut away with the file they
        // came from, and the earliest one this stream can answer with is that sync point itself.
        if .syncFlags[sync] == 0 and not .showsFrom(.refreshBefore(sync, sample, wanted), wanted)
        {
            let first = .syncRankAt(wanted)
            if first < .sampleAtRank.count
            {
                wanted = first
                sample = cast(u64, .sampleAtRank[wanted])
                sync   = .syncFlags[sample] ? sample : 0
            }
        }

        sync = .refreshBefore(sync, sample, wanted)
        var alreadyPending = false
        for entry in .pending where entry.rank == wanted
        {
            alreadyPending = true
            break
        }

        if .needsRestart or wanted < .nextRank or (not alreadyPending and sync > .nextDecode)
        {
            .emptyRanks.clear()
            .forgetFailure()
            .releasePending()
            .clearLanes()
            for ref decoder in .decoders
            {
                decoder.restart()
            }

            .startAt(sync)
            .reachedEnd = false
        }
        else
        {
            .releasePendingBelow(wanted)
        }

        .skipBefore  = wanted
        .decodeLimit = sample + 1
        .nextRank    = wanted
        .positioned  = true
    }

    // Releases every frame waiting for display.
    mtd impl releasePending()
    {
        for entry in .pending
        {
            .decoders[0].releaseFrame(unwrap entry.frame)
        }

        .pending.clear()
    }
}

internal impl IPictureDecoder for AvcStream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height, .sampleAspectWidth, .sampleAspectHeight}

    // Decodes the frame with the current display rank and hands over its planes unconverted.
    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .nextDisplayFrame(source)
        defer .decoders[0].releaseFrame(frame)
        if .output.begin(ref frame.color)
        {
            frame.copyDeep(ref .output.deep)
            try .output.show(target)
            return
        }

        frame.copyPlanes(target)
        target.color = .output.color
    }

    // Decodes the frame with the current display rank and converts it to RGB.
    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
    {
        let frame = try .nextDisplayFrame(source)
        defer .decoders[0].releaseFrame(frame)
        if .output.begin(ref frame.color)
        {
            frame.copyDeep(ref .output.deep)
            try .output.showImage(target)
            return
        }

        frame.toRgb(target)
    }

    mtd impl decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail
    {
        let frame = try .nextDisplayFrame(source)
        defer .decoders[0].releaseFrame(frame)
        discard .output.begin(ref frame.color)
        frame.copyDeep(target)
        .output.describe(target)
    }
}
