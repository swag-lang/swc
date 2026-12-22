//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Interlaced separate colour planes, interlaced slice groups, bit depths above 10, planes of different depths, SP and SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns NAL-unit traversal and emulation-prevention removal.
//
#global namespace H264

using Core, Core.Errors, Pixel

// FFmpeg uses the same automatic ceiling for frame-threaded video decoders.
private const AvcMaxFrameThreads = 16_u32
private const AvcNoLane          = Swag.U32.Max
private const AvcMaxReorder      = 34_u64

// What one picture in flight costs, and how much the stream may spend on them together.
//
// A frame thread owns a complete picture: its samples, the macroblocks and per-block grids the
// entropy decoder fills, and the reference pictures it still holds. That is about seven bytes
// per pixel, so sixteen threads on a 3840x2160 stream would reserve close to a gigabyte before
// decoding anything. Past a handful of threads the stream already decodes several times faster
// than any clock asks for, so the budget buys back the memory rather than the speed.
private const AvcBytesPerLanePixel = 7_u64
private const AvcLaneMemoryBudget  = 640 * 1024 * 1024_u64

// How many pixels of picture one frame thread is worth.
//
// A frame thread exists to keep a real-time consumer fed, and what a consumer needs is a rate
// of pixels: a 4K stream wants every lane the budget allows, while a 1080p one decodes several
// times faster than any clock asks for on four of them, and sixteen would only hold three times
// the memory to race further ahead of a queue that is already full. One lane per half megapixel
// gives four at 1080p and the full set at 4K.
private const AvcPixelsPerLane   = 480_000_u64
private const AvcMinFrameThreads = 2_u32

// One decoded H.264 frame waiting for its display turn.
private struct PendingFrame
{
    frame: maybe *H264.Frame
    rank:  u64
}

// Ownership state of one complete per-frame decoder context.
private enum AvcLaneState
{
    Free
    Decoding
}

// One persistent frame lane. Its decoder owns every per-picture CABAC, macroblock, residual,
// motion, reconstruction, and deblocking state until the owner takes the decoded picture.
#[Swag.NoCopy]
struct AvcFrameThread
{
    decode:   Swag.Task!{maybe *H264.Frame}     // The picture this lane decodes, or its error.
    executor: Swag.Executor     // The lane's own thread, so its decoder stays on it.
}

// One decode-order frame thread waiting to be joined by the output owner.
private struct ThreadedAvcSample
{
    lane: u32
    rank: u64
}

// One reconstructed frame paired with its display rank.
private struct DecodedAvcSample
{
    frame: *H264.Frame
    rank:  u64
}

// One parameter set that becomes effective at an indexed Annex B sample.
internal alias AvcAnnexPictureSet = AnnexPictureSet

// Drives an indexed H.264 stream independently of its container.
//
// Up to sixteen complete decoder contexts run pictures concurrently. The owner publishes the
// prediction setup of picture N before its CABAC data starts, immediately prepares N+1 from that
// state, then starts one frame job per context. A frame job waits only when reconstruction needs
// pixels from an earlier reference picture. Stored decode order is joined before display order is
// resolved, so the public reader contract remains deterministic.
struct AvcStream
{
    decoders:     [AvcMaxFrameThreads] H264.Decoder
    frameThreads: [AvcMaxFrameThreads] AvcFrameThread
    payloads:     [AvcMaxFrameThreads] Array!{u8}
    laneStates:   [AvcMaxFrameThreads] AvcLaneState
    threaded:     [AvcMaxFrameThreads] ThreadedAvcSample
    frames:       Array!{SampleEntry}     // Samples in decode order.
    rankOfSample: Array!{u32}             // Display rank of each decode-order sample.
    sampleAtRank: Array!{u32}             // Decode-order sample of each display rank.
    syncFlags:    Array!{u8}              // Whether each sample starts a clean decode.
    assumedSync:  bool                    // The first sample was taken to start one for want of any mark.
    positioned:   bool                    // A position was chosen rather than merely assumed.
    pending:      Array!{PendingFrame}

    threadedHead:       u32
    threadedTail:       u32
    threadedCount:      u32
    threadedHighWater:  u32
    laneCount:          u32 = 1
    lastSetupLane:      u32 = AvcNoLane
    threadsStarted:     bool
    reachedEnd:         bool
    skipBefore:         u64
    readsAnnexB:        bool
    annexSets:          Array!{AvcAnnexPictureSet}     // Every definition of a stream that has several, in stream order.
    annexPacket:        Array!{u8}                     // Conversion scratch shared by the frame submitter.
    prefix:             Array!{u8}                     // Bytes the container took off the front of every stored frame.
    decodeLimit:        u64 = Swag.U64.Max             // Exclusive decode-order ceiling during seek preroll.
    nextDecode:         u64                            // Next sample to hand a frame context.
    nextRank:           u64                            // Display rank the next decode call returns.
    firstChecked:       bool                           // The first sample was asked whether it can start a decode.
    encoderChanges:     bool                           // A later sequence may need the same question.
    encoderKnown:       bool                           // The first sample was asked which encoder wrote the stream.
    startSample:        u64                            // Sync sample the decode in progress started from.
    lastSync:           u64                            // Latest sync sample handed to a frame context.
    width:              s32
    height:             s32
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
    initialColor:       AvcColorDescription
}

impl AvcStream
{
    // Configures every decoder context and builds the display-order tables.
    mtd open(config: [..] const u8, frames: #move Array!{SampleEntry}) fail
    {
        if not config.count
        {
            fail InvalidFormatError{"H.264 track has no decoder configuration"}
        }

        for ref decoder in .decoders
        {
            try decoder.configure(config)
        }

        // A frame thread is its own thread, outside the job pool, and the thread that asked for
        // a picture only waits for one. A lane that waits for rows of its reference uses no
        // processor either, so two lanes more than the job workers keep every processor busy
        // on a stream whose B pictures wait for the P picture after them.
        let processors  = frameThreadProcessors()
        let wantedLanes = processors > 1 ? processors + 2 : 1_u32
        .laneCount = Math.min(wantedLanes, AvcMaxFrameThreads)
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
        let wanted = cast(u32, Math.min((pixels + AvcPixelsPerLane - 1) / AvcPixelsPerLane, cast(u64, AvcMaxFrameThreads)))
        .laneCount = Math.min(.laneCount, Math.max(wanted, AvcMinFrameThreads))

        let laneBytes = pixels * AvcBytesPerLanePixel
        if laneBytes
        {
            .laneCount = Math.max(1_u32, Math.min(.laneCount, cast(u32, Math.max(AvcLaneMemoryBudget / laneBytes, 1_u64))))
        }

        // Separate-colour pictures publish their state after all three planes decode.
        if sps.separateColourPlanes
        {
            .laneCount = 1
        }

        try .installFrames(#move frames)
    }

    // Replaces the container window while retaining the configured decoder contexts.
    // The first sample must start a clean decode, as it does after a Matroska cue seek.
    mtd replaceFrames(frames: #move Array!{SampleEntry}) fail
    {
        .stopFrameThreads()
        .releasePending()
        .clearFrameThreads()
        for ref decoder in .decoders
        {
            decoder.restart()
        }

        .nextDecode  = 0
        .startSample = 0
        .nextRank    = 0
        .skipBefore  = 0
        .decodeLimit = Swag.U64.Max
        .reachedEnd  = false
        .positioned  = false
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
            var position = order.count
            while position > 0 and .frames[cast(u64, order[position - 1])].presentationTime > .frames[index].presentationTime
            {
                position -= 1
                if .readsAnnexB and index - position > AvcMaxReorder
                {
                    fail InvalidFormatError{"H.264 Annex B stream exceeds the picture reorder limit"}
                }
            }

            order.insertAt(position, cast(u32, index))
        }

        .rankOfSample.clear()
        .sampleAtRank.clear()
        .rankOfSample.resize(count)
        .sampleAtRank.resize(count)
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
        if mutableRank and frames[cast(u64, order[0])].presentationTime < .presentationTimeAtRank(mutableRank - 1)
        {
            fail InvalidFormatError{"H.264 container chunk overlaps pictures already presented"}
        }

        let firstNewTimestamp = frames[cast(u64, order[0])].presentationTime
        var insertionRank     = mutableRank
        while insertionRank < first and .presentationTimeAtRank(insertionRank) <= firstNewTimestamp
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
            let useOld = newRank >= order.count or (oldRank < first and .presentationTimeAtRank(oldRank) <= frames[cast(u64, order[newRank])].presentationTime)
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
            .stopFrameThreads()
            .releasePending()
            .clearFrameThreads()
            for ref decoder in .decoders
            {
                decoder.restart()
            }
        }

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
        while sync > 0 and .syncFlags[sync] == 0
        {
            sync -= 1
        }

        .nextDecode  = sync
        .startSample = sync
        .skipBefore  = .nextRank
    }

    mtd opDrop()
    {
        .stopFrameThreads()
        .releasePending()
        .clearFrameThreads()
        .shutdownFrameThreads()
    }

    // Returns the first display rank at or after `rank` whose sample starts a clean decode.
    // Returns the stream length when no sync sample remains past `rank`.
    mtd const syncRankAt(rank: u64)->u64
    {
        var scan = rank
        while scan < .frames.count
        {
            if .syncFlags[cast(u64, .sampleAtRank[scan])] != 0
            {
                return scan
            }

            scan += 1
        }

        return .frames.count
    }

    // Returns the container presentation timestamp of one display-order picture.
    mtd const presentationTimeAtRank(rank: u64)->s64
    {
        Swag.assert(rank < .sampleAtRank.count)
        return .frames[cast(u64, .sampleAtRank[rank])].presentationTime
    }

    // Positions the stream so the next decoded frame has display rank `rank`.
    mtd seekTo(rank: u64)
    {
        // The position a stream starts at is an assumption until it is worked out here, and a
        // stream clipped in the middle of a group does not start where it says it does.
        if rank == .nextRank and .positioned
        {
            return
        }

        .stopFrameThreads()
        var wanted = rank
        var sample = cast(u64, .sampleAtRank[wanted])
        var sync   = sample

        // A leading picture follows its sync sample in the stream and precedes it on screen. Its
        // references lie before that sample, so its decode starts at the one before.
        let isLeading = .frames[sample].needsBeforeSync
        while sync > 0 and (.syncFlags[sync] == 0 or (isLeading and .rankOfSample[sync] > wanted))
        {
            sync -= 1
        }

        // A stream that begins in the middle of a group holds no picture standing on its own
        // before its first sync point: the pictures ahead of it were cut away with the file they
        // came from, and the earliest one this stream can answer with is that sync point itself.
        if .syncFlags[sync] == 0
        {
            let first = .syncRankAt(wanted)
            if first < .frames.count
            {
                wanted = first
                sample = cast(u64, .sampleAtRank[wanted])
                sync   = sample
            }
        }

        var alreadyPending = false
        for entry in .pending where entry.rank == wanted
        {
            alreadyPending = true
            break
        }

        if wanted < .nextRank or (not alreadyPending and sync > .nextDecode)
        {
            .releasePending()
            .clearFrameThreads()
            for ref decoder in .decoders
            {
                decoder.restart()
            }

            .nextDecode  = sync
            .startSample = sync
            .reachedEnd  = false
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

    // Waits for every queued frame context in dependency order.
    mtd stopFrameThreads()
    {
        var index = .threadedHead
        for .threadedCount
        {
            let lane = .threaded[index].lane
            .frameThreads[lane].decode.wait()
            index = (index + 1) % AvcMaxFrameThreads
        }
    }

    // Creates dedicated persistent frame owners. They stay outside the shared job pool so their
    // reconstruction and deblocking passes can use every job worker without nested-job starvation.
    //
    // They also run below normal priority. Frame threading deliberately decodes far ahead of
    // whatever consumes the pictures, so a lane is almost always working on something that is
    // not needed yet; at these resolutions there are enough of them to keep a consumer that
    // has to present on a clock off the processor, and a decoder that races ahead while the
    // picture on screen stutters has won nothing.
    private mtd ensureFrameThreads()
    {
        if .threadsStarted
        {
            return
        }

        for lane in .laneCount
        {
            .frameThreads[lane].executor.start(.Background)
        }

        .threadsStarted = true
    }

    // Stops the persistent frame owners. A picture still waiting for its lane is skipped.
    private mtd shutdownFrameThreads()
    {
        for lane in .laneCount
        {
            .frameThreads[lane].decode.cancel()
        }

        for lane in .laneCount
        {
            .frameThreads[lane].executor.close()
        }

        .threadsStarted = false
    }

    // Releases queued results and returns every decoder context to the free set.
    mtd clearFrameThreads()
    {
        var index = .threadedHead
        for .threadedCount
        {
            let lane        = .threaded[index].lane
            let frameThread = ref .frameThreads[lane]
            if frameThread.decode.isDone()
            {
                let frame = catch frameThread.decode.take() orelse null
                if frame
                {
                    .decoders[lane].releaseFrame(frame)
                }
            }

            .decoders[lane].discardAccessUnit()
            .laneStates[lane] = .Free
            index = (index + 1) % AvcMaxFrameThreads
        }

        .threadedHead  = 0
        .threadedTail  = 0
        .threadedCount = 0
        .lastSetupLane = AvcNoLane
    }

    // Reserves a context without destroying the newest published prediction state.
    private mtd reserveLane()->u32
    {
        for lane in .laneCount
        {
            if .laneCount > 1 and lane == .lastSetupLane
            {
                continue
            }

            if .laneStates[lane] == .Free
            {
                .laneStates[lane] = .Decoding
                return lane
            }
        }

        return AvcNoLane
    }

    // Installs the parameter sets in force at `sample` on a lane that did not read the pictures
    // before it. The sets the sample itself carries are read with it.
    private mtd installAnnexSets(source: *ByteSource, sample: u64, lane: u32) fail
    {
        var first = 0_u64
        var end   = .annexSets.count
        while first < end
        {
            let middle = first + (end - first) / 2
            if .annexSets[middle].sample <= sample
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        // Only the last definition of each set counts. A picture set reads the sequence set it
        // refers to, whose key is lower.
        var latest: Array!{AvcAnnexPictureSet}
        var seen:   Array!{bool}
        while first
        {
            first -= 1
            let entry = .annexSets[first]
            if seen.count <= entry.key
            {
                seen.resize(cast(u64, entry.key) + 1)
            }

            if not seen[entry.key]
            {
                seen[entry.key] = true
                var position = latest.count
                while position and latest[position - 1].key > entry.key
                {
                    position -= 1
                }

                latest.insertAt(position, entry)
            }
        }

        for entry in latest
        {
            try source.seek(entry.offset)
            let bytes = try source.peek(entry.size)
            discard try .decoders[lane].readParameterSet(bytes[until entry.size])
        }
    }

    // Withdraws the mark of a first sample that holds no picture, or one that predicts from
    // pictures its file does not have, when a later sample can start the decode, and moves the stream there. A file cut out of a longer one
    // often marks its first sample whatever that is.
    private mtd yieldsFirstSync(lane: u32, sample: [..] const u8)->bool
    {
        .firstChecked = true
        if not .syncFlags[0] or .decoders[lane].startsWithIntra(sample)
        {
            return false
        }

        var hasOther = false
        for index in 1_u64 until .syncFlags.count where .syncFlags[index]
        {
            hasOther = true
            break
        }

        if not hasOther
        {
            return false
        }

        .syncFlags[0] = 0
        .positioned   = false
        .seekTo(.nextRank)
        .laneStates[lane] = .Free
        return true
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
        .stopFrameThreads()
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
            for lengthSize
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

        let lane = .reserveLane()
        if lane == AvcNoLane
        {
            return false
        }

        defer #fail .laneStates[lane] = .Free

        let decoder = ref .decoders[lane]
        var hasSets = .lastSetupLane != AvcNoLane or not .annexSets.count
        if .lastSetupLane != AvcNoLane and lane != .lastSetupLane
        {
            decoder.inheritPredictionState(ref .decoders[.lastSetupLane])
        }

        let payload = ref .payloads[lane]
        while .nextDecode < .frames.count and .nextDecode < .decodeLimit
        {
            let entry = .frames[.nextDecode]
            if .syncFlags[.nextDecode]
            {
                .lastSync = .nextDecode
            }

            // The references of these pictures were not decoded, and the position the decode was
            // started for comes after them on screen.
            if entry.needsBeforeSync and .lastSync == .startSample
            {
                .nextDecode += 1
                hasSets     = not .annexSets.count
                continue
            }

            if entry.startsSequence
            {
                decoder.restart()
            }

            if not hasSets
            {
                try .installAnnexSets(source, .nextDecode, lane)
                hasSets = true
            }

            try readStoredFrame(source, entry, .prefix.toSlice(), payload)
            if .readsAnnexB
            {
                try packAnnexAccessUnit(payload.toSlice(), ref .annexPacket)
                Core.swap(payload, ref .annexPacket)
            }

            if .nextDecode == 0 and not .firstChecked and .yieldsFirstSync(lane, payload.toSlice())
            {
                return try .startFrame(source)
            }

            if .encoderChanges and
               .syncFlags[.nextDecode] and
               (hasHigh444(decoder) or .carriesHigh444(payload.toSlice()))
            {
                .detectLaterEncoder(payload.toSlice())
            }

            let rank = cast(u64, .rankOfSample[.nextDecode])
            .nextDecode += 1
            if rank < .skipBefore and decoder.canSkipWhileSeeking(payload.toSlice())
            {
                continue
            }

            if not try decoder.prepareAccessUnit(payload.toSlice())
            {
                fail InvalidFormatError{"H.264 access unit carries no picture"}
            }

            let frameThread = ref .frameThreads[lane]
            frameThread.decode.submit(func|decoder|()->maybe *H264.Frame fail
            {
                // A lane that shuts down before reaching this picture leaves it undecoded.
                if Swag.isCancelled()
                {
                    decoder.failPreparedAccessUnit()
                    return null
                }

                defer #fail decoder.failPreparedAccessUnit()
                return try decoder.decodePreparedAccessUnit()
            }, executor: ref frameThread.executor)

            .threaded[.threadedTail] = {lane, rank}
            .threadedTail  = (.threadedTail + 1) % AvcMaxFrameThreads
            .threadedCount += 1
            if .threadedCount > .threadedHighWater
            {
                .threadedHighWater = .threadedCount
            }

            .lastSetupLane = lane
            return true
        }

        .laneStates[lane] = .Free
        if .nextDecode >= .decodeLimit
        {
            return false
        }

        .reachedEnd = true
        return false
    }

    // Keeps every automatic frame context busy.
    private mtd fillFrameThreads(source: *ByteSource) fail
    {
        .ensureFrameThreads()
        while .threadedCount < .laneCount and not .reachedEnd
        {
            if not try .startFrame(source)
            {
                break
            }
        }
    }

    // Joins the oldest frame thread and immediately reuses its context for future setup.
    mtd decodeStoredSample(source: *ByteSource)->DecodedAvcSample fail
    {
        try .fillFrameThreads(source)
        if .threadedCount == 0
        {
            fail InvalidFormatError{"H.264 stream ends before the requested frame"}
        }

        let threaded = .threaded[.threadedHead]
        .threadedHead  = (.threadedHead + 1) % AvcMaxFrameThreads
        .threadedCount -= 1

        // The lane is free again whatever became of its picture.
        .laneStates[threaded.lane] = .Free
        let frame = try .frameThreads[threaded.lane].decode.take()
        if not frame
        {
            fail InvalidFormatError{"H.264 access unit carries no picture"}
        }

        try .fillFrameThreads(source)
        return DecodedAvcSample{frame, threaded.rank}
    }

    // Decodes until the frame with the current display rank exists, and returns it.
    //
    // The caller owns the result for the length of one call and must release it.
    private mtd nextDisplayFrame(source: *ByteSource)->*H264.Frame fail
    {
        while true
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

            if .threadedCount == 0 and .reachedEnd
            {
                fail InvalidFormatError{"H.264 stream ends before the requested frame"}
            }

            let decoded = try .decodeStoredSample(source)
            if decoded.rank < wanted
            {
                .decoders[0].releaseFrame(decoded.frame)
                continue
            }

            .pending.add(PendingFrame{decoded.frame, decoded.rank})
            if .pending.count > AvcMaxReorder
            {
                fail InvalidFormatError{"H.264 stream reorders more than 34 frames"}
            }
        }
    }

    // Decodes the frame with the current display rank and converts it to RGB.
    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        let frame = try .nextDisplayFrame(source)
        frame.toRgb(target)
        .decoders[0].releaseFrame(frame)
    }

    // Decodes the frame with the current display rank and hands over its planes unconverted.
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .nextDisplayFrame(source)
        frame.copyPlanes(target)
        .decoders[0].releaseFrame(frame)
    }

    // Releases every frame waiting for display.
    mtd releasePending()
    {
        for entry in .pending
        {
            .decoders[0].releaseFrame(unwrap entry.frame)
        }

        .pending.clear()
    }
}
