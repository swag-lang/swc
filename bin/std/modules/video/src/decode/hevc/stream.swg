//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to twelve bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, extended precision, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns an indexed track: display order, seeking, and decoding on demand.
//
#global namespace Hevc
#global internal

using Core, Core.Errors, Pixel

// Reads the parameter sets a container carries beside the stream, ISO/IEC 14496-15.
func readConfigurationArrays(decoder: *Decoder, config: [..] const u8, parameterSetsOnly = false)->u32 fail
{
    if config.count < 23
    {
        fail InvalidFormatError{"H.265 decoder configuration is truncated"}
    }

    if config[0] != 1
    {
        fail UnsupportedFormatError{"H.265 decoder configuration uses an unknown version"}
    }

    let arrays = cast(u32, config[22])

    var offset = 23_u64
    for arrays
    {
        if offset + 3 > config.count
        {
            fail InvalidFormatError{"H.265 decoder configuration is truncated"}
        }

        let count = (cast(u32, config[offset + 1]) << 8) | cast(u32, config[offset + 2])
        offset += 3

        for count
        {
            if offset + 2 > config.count
            {
                fail InvalidFormatError{"H.265 decoder configuration is truncated"}
            }

            let length = (cast(u64, config[offset]) << 8) | cast(u64, config[offset + 1])
            offset += 2
            if offset + length > config.count
            {
                fail InvalidFormatError{"H.265 decoder configuration is truncated"}
            }

            if parameterSetsOnly and length and ((config[offset] >> 1) & 0x3F) < NalVps
            {
                fail InvalidFormatError{"H.265 decoder configuration contains picture data"}
            }

            discard try decoder.readNalUnit(config[offset until offset + length])
            offset += length
        }
    }

    return cast(u32, (config[21] & 3)) + 1
}

// How far a stream may reorder before the reader gives up on it.
//
// The format allows sixteen pictures in the buffer, and a picture waiting for display holds one;
// past that the stream is not reordering, it is malformed.
private const MaxReorderDepth       = 17_u64
private const HevcMaxFrameThreads   = 8_u32
private const HevcNoDisplayRank     = Swag.U32.Max
private const HevcCraRestart        = 2_u8
private const HevcBytesPerLanePixel = 6_u64

// Stands for the `pic_struct` of a picture that is not a field.
const WholePicture = 0xFF_u8

// A frame as its two fields make it, or a picture of its own.
private struct FieldPair
{
    rank:          u32     // Display rank of its first picture.
    isField:       bool
    isBottomFirst: bool
    isAlone:       bool     // The other field is missing.
}

// Drives an indexed H.265 stream independently of its container.
//
// The container hands over the access units of one track in decoding order with the presentation
// time of each; this resolves display order from those times, decodes on demand, and holds the
// pictures a reordered stream produces early.
#[Swag.NoCopy]
struct HevcStream
{
    decoders:     [HevcMaxFrameThreads] Decoder
    lanes:        FrameLanes!{Frame, HevcMaxFrameThreads}
    payloads:     [HevcMaxFrameThreads] Array!{u8}
    config:       Array!{u8}
    lengthSize:   u32 = 4
    frames:       Array!{SampleEntry}     // Samples in decode order.
    rankOfSample: Array!{u32}             // Display rank of each decode-order sample.
    sampleAtRank: Array!{u32}             // Decode-order sample of each display rank.
    syncFlags:    Array!{u8}
    lostStarts:   Array!{u32}           // Samples that follow a lost random access point, whose references are not here.
    pending:      Array!{RankedPicture!{Frame}}     // Reconstructed pictures waiting for their display turn.
    pairs:        Array!{FieldPair}     // Every frame shown, when some pictures are fields.
    nextPair:     u64                   // The one the next decode call returns.
    field:        PlanarFrame

    nextDecode:          u64     // Next sample to decode.
    nextRank:            u64     // Display rank the next decode call returns.
    skipBefore:          u64
    prefix:              Array!{u8}             // Bytes the container took off the front of every stored frame.
    sampleSets:          Array!{Array!{u8}}     // Parameter sets that samples of a container ask for by number.
    dropped:             Array!{u64}            // Display ranks of pictures the standard says not to show.
    emptyRanks:          Array!{u64}            // Ranks of samples that turned out to carry no picture.
    failure:             Swag.Error             // What stopped the decode. The pictures queued before it are still right.
    hasStalled:          bool                   // Nothing is decoded any more until the queued pictures are taken.
    needsRestart:        bool                   // The decoded pictures went with a failure, and the next position starts afresh.
    decodeLimit:         u64 = Swag.U64.Max
    skippedNonReference: u64
    readsAnnexB:         bool
    annexSets:           Array!{AnnexPictureSet}     // Every definition of a stream that has several, in stream order.
    laneSetEpoch:        [HevcMaxFrameThreads] u64
    width:               s32
    height:              s32
    sampleAspectWidth:   u32 = 1
    sampleAspectHeight:  u32 = 1
}

impl HevcStream
{
    // Configures the decoder from the stream parameter sets and installs the samples.
    mtd open(config: [..] const u8, frames: #move Array!{SampleEntry}, readsAnnexB = false, craRestarts: [..] const u32 = [], lostStarts: [..] const u32 = []) fail
    {
        if not config.count
        {
            fail InvalidFormatError{"H.265 track has no decoder configuration"}
        }

        .config.clear()
        .config.add(config)
        .readsAnnexB = readsAnnexB
        for lane in HevcMaxFrameThreads
        {
            try .configure(ref .decoders[lane])
            .laneSetEpoch[lane] = 0
        }

        let pixels    = cast(u64, .width) * cast(u64, .height)
        var laneBytes = pixels * HevcBytesPerLanePixel
        for ref sequence in .decoders[0].sps where sequence.valid and sequence.chromaArrayType and sequence.subHeightC == 1
        {
            // Compared with 4:2:0, the padded 16-bit surfaces have one additional
            // byte per luma sample in 4:2:2 and three in 4:4:4.
            laneBytes += pixels * (sequence.subWidthC == 1 ? 3 : 1)
            break
        }

        .lanes.count = frameLaneCount(pixels, laneBytes, HevcMaxFrameThreads)

        // Several lanes overlap pictures that predict from each other, which needs every picture
        // to publish its rows as they become final.
        // A lone worker filters row by row as well, while the rows are still in its caches.
        for lane in .lanes.count
        {
            .decoders[lane].publishRowProgress = .lanes.count > 1 or Swag.workerCount() <= 1
        }

        try .installFrames(#move frames)
        for sample in craRestarts
        {
            .syncFlags[sample] = HevcCraRestart
        }

        .lostStarts.clear()
        .lostStarts.add(lostStarts)
    }

    // Replaces the container window while keeping the configured decoder.
    mtd replaceFrames(frames: #move Array!{SampleEntry}) fail
    {
        .lanes.wait()
        me.IPictureTrack.releasePending()
        .clearLanes()
        for lane in HevcMaxFrameThreads
        {
            .decoders[lane].reset()
            try .configure(ref .decoders[lane])
        }

        .nextDecode  = 0
        .nextRank    = 0
        .skipBefore  = 0
        .decodeLimit = Swag.U64.Max
        .dropped.clear()
        .emptyRanks.clear()
        .forgetFailure()
        try .installFrames(#move frames)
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
        .needsRestart = true
    }

    private mtd configure(decoder: *Decoder) fail
    {
        if .readsAnnexB
        {
            .lengthSize = 4
            let config = .config.toSlice()
            var offset = 0_u64
            while offset < config.count
            {
                let length = try .unitLength(config, ref offset)
                discard try decoder.readNalUnit(config[offset until offset + length])
                offset += length
            }
        }
        else
        {
            .lengthSize = try readConfigurationArrays(decoder, .config.toSlice())
        }

        // The geometry the reader reports comes from the sequence the sets describe.
        var sequence: maybe *const Sps
        for index in 16_u32 where decoder.sps[index].valid
        {
            sequence = ref decoder.sps[index]
            break
        }

        if not sequence
        {
            fail InvalidFormatError{"H.265 decoder configuration has no sequence parameter set"}
        }

        .width              = cast(s32, sequence.visibleWidth())
        .height             = cast(s32, sequence.visibleHeight())
        .sampleAspectWidth  = sequence.sampleAspectWidth
        .sampleAspectHeight = sequence.sampleAspectHeight
    }

    // Builds the display order of the installed samples from their presentation times.
    private mtd installFrames(frames: #move Array!{SampleEntry}) fail
    {
        .frames = #move frames
        let count = .frames.count

        // Real streams are nearly sorted already, off by at most the reorder depth, so inserting
        // each sample into place costs a bounded walk rather than a sort.
        var order: Array!{u32}
        order.reserve(count)
        for index in count
        {
            if .frames[index].presentationTime == NoDisplaySampleTime or
               (.readsAnnexB and .frames[index].presentationTime == AnnexBNoDisplayPoc)
            {
                continue
            }

            var position = order.count
            while position > 0 and .frames[cast(u64, order[position - 1])].presentationTime > .frames[index].presentationTime
            {
                position -= 1
                if .readsAnnexB and order.count - position > MaxReorderDepth
                {
                    // No buffer keeps so many pictures: one order count is damaged, either of
                    // this picture or of the one that waits since. It has no place in the
                    // display order, and can still be a reference.
                    let last  = cast(u64, order.back())
                    let isOld = index - last > MaxReorderDepth
                    .frames[isOld ? last : index].presentationTime = AnnexBNoDisplayPoc
                    if not isOld
                    {
                        break
                    }

                    order.removeBack()
                    position = order.count
                }
            }

            if .frames[index].presentationTime == AnnexBNoDisplayPoc
            {
                continue
            }

            if .readsAnnexB and
               position > 0 and
               .frames[cast(u64, order[position - 1])].presentationTime == .frames[index].presentationTime
            {
                fail InvalidFormatError{"H.265 Annex B pictures share the same order count"}
            }

            order.insertAt(position, cast(u32, index))
        }

        .rankOfSample.clear()
        .sampleAtRank.clear()
        .rankOfSample.resize(count)
        if order.count < count
        {
            for index in count
            {
                .rankOfSample[index] = HevcNoDisplayRank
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
        for index in count where .frames[index].isSync
        {
            .syncFlags[index] = .frames[index].startsSequence ? HevcCraRestart : 1_u8
        }

        if count
        {
            .syncFlags[0] = 1
        }
    }

    // Shows the two fields of a frame together. `structures` holds the `pic_struct` of every sample, table D.2.
    mtd pairFields(structures: [..] const u8)
    {
        const TopField              = 1_u8
        const BottomField           = 2_u8
        const TopWithPreviousBottom = 9_u8
        const BottomWithPreviousTop = 10_u8
        const TopWithNextBottom     = 11_u8
        const BottomWithNextTop     = 12_u8

        .pairs.clear()
        var hasField: bool
        for structure in structures where structure != WholePicture
        {
            hasField = true
            break
        }

        if not hasField
        {
            return
        }

        var rank = 0_u64
        while rank < .sampleAtRank.count
        {
            let first  = structures[.sampleAtRank[rank]]
            let second = rank + 1 < .sampleAtRank.count ? structures[.sampleAtRank[rank + 1]] : WholePicture
            var pair   = FieldPair{rank: cast(u32, rank), isField: first != WholePicture}
            if pair.isField
            {
                // A field that lost its message is the opposite of its neighbor.
                let isFirstBottom  = first == BottomField or first == BottomWithPreviousTop or first == BottomWithNextTop
                let isFirstTop     = first == TopField or first == TopWithPreviousBottom or first == TopWithNextBottom
                let isSecondBottom = second == BottomField or second == BottomWithPreviousTop
                let isSecondTop    = second == TopField or second == TopWithPreviousBottom
                let isSecondFirst  = second == TopWithNextBottom or second == BottomWithNextTop
                pair.isBottomFirst = isFirstBottom or (not isFirstTop and isSecondTop)
                pair.isAlone       = second == WholePicture or
                                     isSecondFirst or
                                     first == TopWithPreviousBottom or
                                     first == BottomWithPreviousTop or
                                     (pair.isBottomFirst ? isSecondBottom : isSecondTop)
            }

            .pairs.add(pair)
            rank += pair.isField and not pair.isAlone ? 2 : 1
        }

        if .pairs[0].isField
        {
            .height *= 2
        }
    }

    // Returns how many frames are shown.
    mtd const shownCount()->u64 => .pairs.isEmpty() ? .sampleAtRank.count : .pairs.count

    // Returns when each sample is shown, `interval` seconds apart, or a negative time for one that is not.
    mtd const displaySeconds(interval: f64)->Array!{f64}
    {
        var result: #returntype
        result.resize(.rankOfSample.count)
        result.fill(-1)
        for rank in .shownCount()
        {
            let first = .pictureRank(rank)
            result[.sampleAtRank[first]] = rank * interval
            if not .pairs.isEmpty() and .pairs[rank].isField and not .pairs[rank].isAlone
            {
                result[.sampleAtRank[first + 1]] = (rank + 0.5) * interval
            }
        }

        return result
    }

    // Returns the display rank of the first picture of a shown frame.
    private mtd const pictureRank(rank: u64)->u64 => .pairs.isEmpty() ? rank : .pairs[rank].rank

    // Extends a running stream with samples the container has since indexed.
    mtd appendFrames(frames: [..] const SampleEntry) fail
    {
        if not frames.count
        {
            return
        }

        var merged: Array!{SampleEntry}
        merged.reserve(.frames.count + frames.count)
        for entry in .frames
        {
            merged.add(deref entry)
        }

        for entry in frames
        {
            merged.add(deref entry)
        }

        try .installFrames(#move merged)
    }

    mtd opDrop()
    {
        .lanes.wait()
        me.IPictureTrack.releasePending()
        .clearLanes()
        .lanes.shutdown()
    }

    mtd const isSyncRank(rank: u64)->bool => .syncFlags[cast(u64, .sampleAtRank[rank])] != 0

    // Releases every pending picture whose display rank precedes `rank`.
    mtd releasePendingBelow(rank: u64)
    {
        var index = 0_u64
        while index < .pending.count
        {
            if .pending[index].rank < rank
            {
                .release(unwrap .pending[index].frame)
                .pending.removeAtOrdered(index)
                continue
            }

            index += 1
        }
    }

    // A caller asking for one picture needs its references but has no later pictures to prefetch.
    mtd limitDecodeToNextPicture()
    {
        .decodeLimit = cast(u64, .sampleAtRank[.nextRank]) + 1
    }

    // Reports one picture as shown, so the decoded picture buffer can take its storage back.
    //
    // The container states display order, so the buffer's own output process of clause C.5.2
    // never runs here. A picture therefore stops being needed for output exactly when this stream
    // is done with it, and until it does the buffer counts it as occupied.
    private mtd release(frame: *Frame)
    {
        frame.outputNeeded = false
        Atomic.exchange(ref frame.heldByCaller, 0)
    }

    // Decodes until the picture of the current display rank is available.
    private mtd nextDisplayFrame(source: *ByteSource)->*Frame fail
    {
        for
        {
            // A rank whose picture turned out not to be shown moves on to the next one.
            while takeRank(ref .dropped, .nextRank)
            {
                .nextRank += 1
            }

            for index in .pending.count where .pending[index].rank == .nextRank
            {
                let frame = unwrap .pending[index].frame
                .pending.removeAtOrdered(index)
                .nextRank    += 1
                .decodeLimit = Swag.U64.Max
                return frame
            }

            if .lanes.queued == 0 and .nextDecode >= .decodeLimit and .decodeLimit != Swag.U64.Max
            {
                .decodeLimit = Swag.U64.Max
            }

            .fillFrameThreads(source)
            if takeRank(ref .emptyRanks, .nextRank)
            {
                .nextRank    += 1
                .decodeLimit = Swag.U64.Max
                fail LostPictureError{"H.265 access unit carries no picture"}
            }

            defer #fail .abandonDecode()
            let decoded = try .decodeStoredSample(source)
            let frame   = unwrap decoded.frame
            if decoded.rank == HevcNoDisplayRank
            {
                .release(frame)
                continue
            }

            if not frame.outputNeeded
            {
                // A picture the standard says not to show still takes a place in the numbering the
                // container states, and that place is answered by the next picture that is shown.
                .dropped.add(decoded.rank)
                .release(frame)
                continue
            }

            if decoded.rank < .skipBefore
            {
                .release(frame)
                continue
            }

            .pending.add(decoded)
            if .pending.count > MaxReorderDepth
            {
                fail InvalidFormatError{"H.265 stream reorders more pictures than the buffer holds"}
            }
        }
    }

    // Positions the stream so the next decoded picture has display rank `rank`.
    private mtd seekToPicture(rank: u64)
    {
        if rank == .nextRank and not .needsRestart
        {
            return
        }

        .lanes.wait()
        let sample = cast(u64, .sampleAtRank[rank])
        var sync   = sample

        // A leading picture sorts before its own access point. Start at an
        // earlier point so a seek preserves every intervening display rank.
        while sync > 0 and (.syncFlags[sync] == 0 or .rankOfSample[sync] > rank)
        {
            sync -= 1
        }

        var alreadyPending = false
        for entry in .pending where entry.rank == rank
        {
            alreadyPending = true
            break
        }

        // Advancing within the current decode window keeps every reference picture already
        // reconstructed. Restart only for a backward seek, or when the requested picture needs
        // a clean decode point beyond the samples currently queued.
        if .needsRestart or rank < .nextRank or (not alreadyPending and sync > .nextDecode)
        {
            .emptyRanks.clear()
            .forgetFailure()
            me.IPictureTrack.releasePending()
            .clearLanes()
            for lane in HevcMaxFrameThreads
            {
                .decoders[lane].reset()
                discard catch .configure(ref .decoders[lane])
                .laneSetEpoch[lane] = 0
            }

            // Leading pictures left out after one access point are shown when decoding starts earlier.
            .dropped.clear()
            .nextDecode = sync
        }
        else
        {
            .releasePendingBelow(rank)
        }

        .skipBefore  = rank
        .decodeLimit = sample + 1
        .nextRank    = rank
    }

    // Decodes one frame of a stream that has fields into `target`.
    private mtd decodePair(source: *ByteSource, target: *PlanarFrame) fail
    {
        let pair = .pairs[.nextPair]
        .seekToPicture(pair.rank)
        if not pair.isField
        {
            try .decodePicture(source, target)
            .nextPair += 1
            return
        }

        for index in pair.isAlone ? 1_u64 : 2
        {
            try .decodePicture(source, ref .field)
            if .nextRank != pair.rank + index + 1
            {
                fail LostPictureError{"H.265 frame lacks one of its fields"}
            }

            if not index
            {
                target.resize(.field.width, .field.height * 2, .field.chromaShift, .field.fullHeightChroma)
                target.studioRange = .field.studioRange
                target.matrix      = .field.matrix
            }
            else if target.width != .field.width or
                    target.height != .field.height * 2 or
                    target.chromaB.count != .field.chromaB.count * 2
            {
                fail InvalidFormatError{"H.265 frame has two fields of different dimensions"}
            }

            let row = pair.isBottomFirst == (index == 0) ? 1_u64 : 0
            .field.weaveInto(target, row)
            if pair.isAlone
            {
                .field.weaveInto(target, 1 - row)
            }
        }

        .nextPair += 1
    }

    private mtd decodePicture(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .nextDisplayFrame(source)
        frame.writePlanar(target)
        .release(frame)
    }

    // Releases the queued pictures and frees their lanes.
    private mtd clearLanes()
    {
        while .lanes.queued
        {
            let {frame} = .lanes.dropOldest()
            if frame
            {
                .release(frame)
            }
        }

        .lanes.reset()
    }

    // Brings the parameter sets of a free lane to those in force at `sample`. The lane may have
    // skipped the pictures that carried them, after a seek or while other lanes decoded.
    private mtd installAnnexSets(source: *ByteSource, sample: u64, lane: u32) fail
    {
        let epoch = AnnexPictureSet.countAt(.annexSets.toSlice(), sample)
        let known = Math.min(.laneSetEpoch[lane], epoch)
        for entry in AnnexPictureSet.latestByKey(.annexSets.toSlice()[known until epoch])
        {
            try source.seek(entry.offset)
            let bytes = try source.peek(entry.size)
            let kind  = cast(u32, bytes[0]) >> 1
            discard try .decoders[lane].readParameterSet(kind, bytes[2 until entry.size])
        }

        .laneSetEpoch[lane] = epoch
    }

    private mtd startFrame(source: *ByteSource)->bool fail
    {
        let sample = .nextDecode
        let entry  = .frames[sample]
        if entry.needsBeforeSync and
           .lanes.latest != NoFrameLane and
           .decoders[.lanes.latest].raslSuppressed
        {
            // The indexed stream retains internal RASL ranks for continuous decode.
            // Starting the decoder at the CRA lacks their references, and those
            // pictures precede the requested display rank.
            if .rankOfSample[sample] >= .skipBefore
            {
                fail InvalidFormatError{"H.265 seek cannot reach the requested leading picture"}
            }

            .nextDecode += 1
            return true
        }

        let lane = .lanes.reserve()
        if lane == NoFrameLane
        {
            return false
        }

        defer #fail .lanes.free(lane)

        let decoder = ref .decoders[lane]
        if .lanes.latest != NoFrameLane and lane != .lanes.latest
        {
            decoder.inheritPredictionState(ref .decoders[.lanes.latest])
            if not .readsAnnexB
            {
                try decoder.inheritParameterSets(ref .decoders[.lanes.latest])
            }
        }

        if .syncFlags[sample] == HevcCraRestart
        {
            decoder.firstPicture = true
        }

        if Slice.contains(.lostStarts.toSlice(), cast(u32, sample))
        {
            decoder.forgetReferences()
        }

        let payload = ref .payloads[lane]
        if .readsAnnexB
        {
            if .annexSets.count
            {
                try .installAnnexSets(source, sample, lane)
            }

            try source.seek(entry.offset)
            let bytes = try source.peek(entry.size)
            try packAnnexAccessUnit(bytes[until entry.size], payload)
        }
        else
        {
            try readStoredFrame(source, entry, .prefix.toSlice(), payload)
            if entry.parameterSets
            {
                payload.insertAt(0, .sampleSets[entry.parameterSets - 1].toSlice())
            }
        }

        .nextDecode += 1
        let codedUnits = try .codedUnitCount(payload.toSlice())
        let rank       = cast(u64, .rankOfSample[sample])
        if not codedUnits
        {
            // Other pictures do not miss it. Its parameter sets stay in force.
            try .readAuxiliaryUnits(decoder, payload.toSlice())
            .lanes.free(lane)
            if rank != HevcNoDisplayRank and rank >= .nextRank
            {
                .emptyRanks.add(rank)
            }

            return true
        }

        // Most containers do not mark the leading pictures of an access point. Their references were
        // not decoded when the decode started there, and only their like predict from them.
        if decoder.raslSuppressed and (try .isRaslAccessUnit(payload.toSlice()))
        {
            try .readAuxiliaryUnits(decoder, payload.toSlice())
            .lanes.free(lane)
            if rank != HevcNoDisplayRank
            {
                .dropped.add(rank)
            }

            return true
        }

        if rank < .skipBefore and not try .isReferenceAccessUnit(payload.toSlice())
        {
            try .readAuxiliaryUnits(decoder, payload.toSlice())
            .lanes.free(lane)
            .skippedNonReference += 1
            return true
        }

        if codedUnits == 1
        {
            if not try .prepareAccessUnit(decoder, payload.toSlice())
            {
                fail InvalidFormatError{"H.265 access unit carries no picture"}
            }
        }
        else
        {
            let frame = try .decodeAccessUnit(decoder, payload.toSlice())
            if not frame
            {
                fail InvalidFormatError{"H.265 access unit carries no picture"}
            }

            Atomic.exchange(ref frame.heldByCaller, 1)

            // Already decoded here: the lane only carries the picture to its turn.
            .lanes.tasks[lane].submit(func|frame|()->maybe *Frame => frame)
        }

        .lanes.push(lane, rank)
        if codedUnits == 1
        {
            .lanes.tasks[lane].submit(func|decoder|()->maybe *Frame fail
            {
                // A lane that shuts down before reaching this picture leaves it undecoded.
                if Swag.isCancelled()
                {
                    return null
                }

                defer #fail decoder.failPreparedPicture()
                let frame = try decoder.decodePreparedPicture()
                if frame
                {
                    Atomic.exchange(ref frame.heldByCaller, 1)
                }

                return frame
            }, executor: ref .lanes.executors[lane])
        }

        return true
    }

    // Keeps every lane busy. A failure waits until the pictures before it are taken.
    private mtd fillFrameThreads(source: *ByteSource)
    {
        .lanes.start()

        // A file-backed reader can append packets after this window has been exhausted.
        while .lanes.queued < .lanes.count and
              .nextDecode < Math.min(.frames.count, .decodeLimit) and
              not .hasStalled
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
    private mtd decodeStoredSample(source: *ByteSource)->RankedPicture!{Frame} fail
    {
        if not .lanes.queued
        {
            try .failure.raise()
            fail InvalidFormatError{"H.265 stream ends before the requested picture"}
        }

        let decoded = try .lanes.takeOldest()
        if not decoded.frame
        {
            fail InvalidFormatError{"H.265 access unit carries no picture"}
        }

        .fillFrameThreads(source)
        return decoded
    }

    private mtd codedUnitCount(data: [..] const u8)->u32 fail
    {
        var count  = 0_u32
        var offset = 0_u64
        while offset + cast(u64, .lengthSize) <= data.count
        {
            let length = try .unitLength(data, ref offset)
            if length < 2
            {
                fail InvalidFormatError{"H.265 access unit holds a truncated network abstraction layer unit"}
            }

            let nalType = cast(u32, (data[offset] >> 1)) & 0x3F
            if isVideoCodingNal(nalType) and isBaseLayerNal(data[offset], data[offset + 1])
            {
                count += 1
            }

            offset += length
        }

        try .validateAccessUnitEnd(data, offset)
        return count
    }

    // Reports whether the picture of an access unit follows an access point and predicts from
    // pictures before it.
    private mtd isRaslAccessUnit(data: [..] const u8)->bool fail
    {
        var offset = 0_u64
        while offset + cast(u64, .lengthSize) <= data.count
        {
            let length = try .unitLength(data, ref offset)
            if length < 2
            {
                fail InvalidFormatError{"H.265 access unit holds a truncated network abstraction layer unit"}
            }

            let nalType = cast(u32, (data[offset] >> 1)) & 0x3F
            if isVideoCodingNal(nalType) and isBaseLayerNal(data[offset], data[offset + 1])
            {
                return isRaslNal(nalType)
            }

            offset += length
        }

        return false
    }

    // Reports whether an access unit can be referenced by a later picture.
    mtd isReferenceAccessUnit(data: [..] const u8)->bool fail
    {
        var hasPicture   = false
        var hasReference = false
        var offset       = 0_u64
        while offset + cast(u64, .lengthSize) <= data.count
        {
            let length = try .unitLength(data, ref offset)
            if length < 2
            {
                fail InvalidFormatError{"H.265 access unit holds a truncated network abstraction layer unit"}
            }

            let nalType = cast(u32, (data[offset] >> 1)) & 0x3F
            if isVideoCodingNal(nalType) and isBaseLayerNal(data[offset], data[offset + 1])
            {
                hasPicture = true
                if isReferenceNal(nalType)
                {
                    hasReference = true
                }
            }

            offset += length
        }

        try .validateAccessUnitEnd(data, offset)
        if not hasPicture
        {
            fail InvalidFormatError{"H.265 access unit carries no picture"}
        }

        return hasReference
    }

    // Keeps in-band parameter sets from a discarded non-reference picture.
    private mtd readAuxiliaryUnits(decoder: *Decoder, data: [..] const u8) fail
    {
        var offset = 0_u64
        while offset + cast(u64, .lengthSize) <= data.count
        {
            let length  = try .unitLength(data, ref offset)
            let nalType = cast(u32, (data[offset] >> 1)) & 0x3F
            if not isVideoCodingNal(nalType)
            {
                discard try decoder.readNalUnit(data[offset until offset + length])
            }

            offset += length
        }

        try .validateAccessUnitEnd(data, offset)
    }

    private mtd prepareAccessUnit(decoder: *Decoder, data: [..] const u8)->bool fail
    {
        var picture = false
        var offset  = 0_u64
        while offset + cast(u64, .lengthSize) <= data.count
        {
            let length = try .unitLength(data, ref offset)
            if try decoder.prepareNalUnit(data[offset until offset + length])
            {
                picture = true
            }

            offset += length
        }

        try .validateAccessUnitEnd(data, offset)
        return picture
    }

    // Takes a display rank off a list, saying whether it was on it.
    private func takeRank(ranks: *Array!{u64}, rank: u64)->bool
    {
        for index in ranks.count where ranks[index] == rank
        {
            ranks.removeAt(index)
            return true
        }

        return false
    }

    // Decodes one length-prefixed access unit through the multi-slice fallback.
    private mtd decodeAccessUnit(decoder: *Decoder, data: [..] const u8)->maybe *Frame fail
    {
        var offset = 0_u64
        while offset + cast(u64, .lengthSize) <= data.count
        {
            let length = try .unitLength(data, ref offset)
            discard try decoder.readNalUnit(data[offset until offset + length])
            offset += length
        }

        try .validateAccessUnitEnd(data, offset)
        return try decoder.finishPicture()
    }

    // Rejects a dangling length prefix after the final complete NAL unit.
    private mtd validateAccessUnitEnd(data: [..] const u8, offset: u64) fail
    {
        if offset != data.count
        {
            fail InvalidFormatError{"H.265 access unit ends with a truncated network abstraction layer length"}
        }
    }

    private mtd unitLength(data: [..] const u8, offset: *u64)->u64 fail
    {
        var length = 0_u64
        for index in .lengthSize
        {
            length = (length << 8) | cast(u64, data[deref offset + cast(u64, index)])
        }

        deref offset += cast(u64, .lengthSize)
        if not length or deref offset + length > data.count
        {
            fail InvalidFormatError{"H.265 access unit holds a truncated network abstraction layer unit"}
        }

        return length
    }
}

internal impl IPictureTrack for HevcStream
{
    mtd impl replace(frames, _: [..] const SampleEntry) fail
    {
        var owned: Array!{SampleEntry}
        owned.add(frames)
        try .replaceFrames(#move owned)
    }

    mtd impl append(frames, _: [..] const SampleEntry) fail => try .appendFrames(frames)

    mtd const impl frameCount()->u64 => .pairs.isEmpty() ? .frames.count : .pairs.count

    mtd const impl sampleIndexAtRank(rank: u64)->u32 => .sampleAtRank[.pictureRank(rank)]

    // Returns the container presentation timestamp of one display-order picture.
    mtd const impl presentationTimeAtRank(rank: u64)->s64
    {
        Swag.assert(rank < .shownCount())
        return .frames[cast(u64, .sampleAtRank[.pictureRank(rank)])].presentationTime
    }

    // Returns the first display rank at or after `rank` whose sample starts a clean decode.
    mtd const impl syncRankAt(rank: u64)->u64
    {
        var scan = rank
        while scan < .shownCount()
        {
            if .isSyncRank(.pictureRank(scan))
            {
                return scan
            }

            scan += 1
        }

        return .shownCount()
    }

    // Positions the stream so the next decoded frame has display rank `rank`.
    mtd impl seekTo(rank: u64)
    {
        if .pairs.isEmpty()
        {
            .seekToPicture(rank)
            return
        }

        .nextPair = rank
    }

    // Releases every picture waiting for display.
    mtd impl releasePending()
    {
        for entry in .pending
        {
            .release(unwrap entry.frame)
        }

        .pending.clear()
    }
}

internal impl IPictureDecoder for HevcStream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height, .sampleAspectWidth, .sampleAspectHeight}

    // Decodes the picture with the current display rank and hands over its planes unconverted.
    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        if .pairs.isEmpty()
        {
            try .decodePicture(source, target)
        }
        else
        {
            try .decodePair(source, target)
        }
    }

    mtd impl decodeNext(source: *ByteSource, target: *Image) fail { try decodeThroughPlanes(me, source, target) }
}
