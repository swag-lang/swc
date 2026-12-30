//! Format: Format-neutral track of pictures of which one at most waits for others to be shown.
//! Supported: Display order, seeking, and decoding on demand, for pictures with container times or in the slots of an AVI file.
//! Not supported: This file does not decode a picture format.
//! Role: This file owns an indexed track of MPEG-4 Part 2 or VC-1 pictures.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors, Pixel

// How many pictures can be held back while their order is settled.
//
// A stream refers forward once and no further: every bidirectional picture follows the one it
// refers to, so one picture held back is enough to know which comes first. One sample can carry
// two of them, and the answer is emitted after the fill, so four slots cover the widest moment.
private const HeldPictures = 4_u64

// What the pictures of a [[ReorderedStream]] have in common.
struct PictureLayout
{
    using geometry: PictureGeometry
    lowDelay:       bool     // Pictures are shown in the order they are decoded.
}

// Drives an indexed track independently of its container. `T` decodes the pictures.
//
// Low-delay pictures are ready in decode order. When a stream can reference future pictures,
// `T` gives their display order even if the container only supplies slot numbers.
#[Swag.NoCopy]
struct ReorderedStream!{T}
{
    decoder:        T
    frames:         Array!{SampleEntry}     // Samples in decoding order.
    sampleAtRank:   Array!{u32}             // Sample of each display rank, by container time.
    payload:        Array!{u8}
    prefix:         Array!{u8}     // Bytes the container took off the front of every stored frame.
    queue:          PictureQueue!{HeldPictures}
    nextRank:       u64     // Display rank the next call returns.
    nextDecode:     u64     // Decoding-order sample the decoder is about to read.
    started:        bool
    damage:         Swag.Error     // What stopped the reading. A restart clears it.
    crossesSync:    bool           // The picture asked for is stored after a sync picture shown later.
    lowDelay:       bool
    slotTimestamps: bool
    firstRepeatEnd: u64     // End of the initial AVI slots that hold its first picture.
    lastTime:       s64     // Stream time of the last picture the queue gave up.
    hasLastTime:    bool
    pictureStep:    s64     // Shortest time between two pictures given up in a row, or zero.
    width:          s32
    height:         s32
}

impl ReorderedStream
{
    // Configures the decoder from a container's setup headers and installs the samples.
    mtd open(config: [..] const u8, frames: #move Array!{SampleEntry}, slotTimestamps = false) fail
        where ends .decoder
        where ends .frames
        where ends .sampleAtRank
    {
        try .decoder.configure(config)
        let layout = .decoder.layout()
        .width          = layout.width
        .height         = layout.height
        .lowDelay       = layout.lowDelay
        .slotTimestamps = slotTimestamps
        .installFrames(#move frames)
    }

    // Builds the display order of the window the container holds.
    //
    // A container that indexes progressively hands more samples over as it reads, and every
    // sample it adds is later than the ones already there, so the order of those does not move.
    // Rebuilding it must therefore not disturb a decode already in flight.
    mtd rebuildOrder()
        where ends .sampleAtRank
    {
        .sampleAtRank.clear()
        if .slotTimestamps
        {
            return
        }

        if not .lowDelay
        {
            rankByTime(ref .sampleAtRank, .frames.toSlice())
            return
        }

        for index in .frames.count
        {
            .sampleAtRank.add(cast(u32, index))
        }
    }

    // Installs a window and starts over from its first picture.
    mtd installFrames(frames: #move Array!{SampleEntry})
        where ends .frames
        where ends .sampleAtRank
    {
        .frames         = #move frames
        .firstRepeatEnd = 1
        if .slotTimestamps and not .lowDelay
        {
            while .firstRepeatEnd < .frames.count and .frames[.firstRepeatEnd].repeatPrevious
            {
                .firstRepeatEnd += 1
            }
        }

        .rebuildOrder()
        .nextRank    = 0
        .nextDecode  = 0
        .started     = false
        .queue.count = 0
        .decoder.reset()
    }

    // Replaces the container window while keeping the configured decoder.
    mtd replaceFrames(frames: #move Array!{SampleEntry}) fail
        where ends .frames
        where ends .sampleAtRank
    {
        .installFrames(#move frames)
    }

    // Extends the window with samples the reader has since indexed.
    //
    // Nothing about the decode in flight changes: the added samples are later than every one the
    // decoder has read, so the anchors it holds stay the anchors they were.
    mtd appendFrames(frames: [..] const SampleEntry) fail
        where ends .frames
        where ends .sampleAtRank
    {
        if not frames.count
        {
            return
        }

        .frames.add(frames)
        .rebuildOrder()
    }

    private mtd const sampleIndex(rank: u64)->u64 => .slotTimestamps ? rank : cast(u64, .sampleAtRank[rank])

    mtd const isSyncRank(rank: u64)->bool
    {
        let sample = .sampleIndex(rank)
        return sample < .frames.count and .frames[sample].isSync
    }

    // Returns the last display rank at or before `rank` whose sample starts a clean decode,
    // which is where decoding the picture of `rank` has to begin.
    mtd const decodeStartRank(rank: u64)->u64
    {
        if not .frames.count
        {
            return 0
        }

        var scan = Math.min(rank, .frames.count - 1)
        while scan > 0 and not .isSyncRank(scan)
        {
            scan -= 1
        }

        return scan
    }

    // Fills the queue, and records in `damage` a sample that does not decode.
    //
    // The first picture held then is still right when it is shown before the damaged one.
    mtd fill(source: *ByteSource)
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
    {
        if .damage.isEmpty()
        {
            catch .readAhead(source) into .damage
            if not .damage.isEmpty() and not .showsBeforeDamage()
            {
                .queue.count = 0
            }
        }
    }

    private mtd const showsBeforeDamage()->bool
    {
        // The damaged picture came behind the last one held, so at worst it is shown between them.
        if .queue.count != 1
        {
            return true
        }

        if .slotTimestamps
        {
            // Slots do not give the order. A plane that starts a new group of bidirectional ones
            // follows the anchor that waits. Another one does when nothing fits before that anchor.
            if .decoder.readsAnchor or not .queue.firstRank
            {
                return true
            }

            return .hasLastTime and .pictureStep > 0 and .queue.times[0] - .lastTime <= .pictureStep
        }

        return .nextDecode and
               .queue.firstRank < .frames.count and
               .frames[.nextDecode - 1].presentationTime > .IPictureTrack.presentationTimeAtRank(.queue.firstRank)
    }

    // Gives up the held picture `at`, and learns how closely the pictures follow each other.
    private mtd givePicture(at: u64, target: maybe *PlanarFrame = null)
    {
        let time = .queue.times[at]
        if .hasLastTime and time > .lastTime and (not .pictureStep or time - .lastTime < .pictureStep)
        {
            .pictureStep = time - .lastTime
        }

        .lastTime    = time
        .hasLastTime = true
        .queue.remove(at, target)
    }

    // Reads samples until enough pictures are held to know which of them comes first.
    private mtd readAhead(source: *ByteSource) fail
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
    {
        let lookahead = .lowDelay ? 1_u64 : 2_u64
        while .queue.count < lookahead and .nextDecode < .frames.count
        {
            let entry = .frames[.nextDecode]

            // Empty AVI slots after the first anchor hold it while the encoder buffers its
            // next picture. In a low-delay stream an empty slot holds the latest anchor.
            if entry.repeatPrevious and (.lowDelay or .nextDecode < .firstRepeatEnd)
            {
                if not .decoder.anchors
                {
                    break
                }

                .enqueuePicture()
                .nextDecode += 1
                continue
            }

            .decoder.beginSample()
            let sample = try .readSample(source, entry)
            .nextDecode += 1
            #[Swag.Trusted("The sample is in the payload of this stream or in the bytes of the source, and the decoder holds neither")]
            {
                while try .decoder.nextPicture(sample.bytes)
                {
                    if .queue.count >= HeldPictures
                    {
                        break
                    }

                    .enqueuePicture()
                }
            }

            if sample.borrowed
            {
                try source.skip(entry.size)
            }
        }
    }

    private mtd readSample(source: *ByteSource, entry: SampleEntry)->struct {bytes: [..] const u8, borrowed: bool} fail
        where result from .payload or source
        where ends .payload
        where ends source.window
        where source.window apart from me
        where .payload apart from source
    {
        // AVI stores the complete sample. A memory source can lend it while the decoder reads it.
        if .slotTimestamps and not .prefix.count and not source.path().count
        {
            try source.seek(entry.offset)
            let bytes = (try source.peek(entry.size))[until entry.size]
            return {bytes, true}
        }

        try readStoredFrame(source, entry, .prefix.toSlice(), ref .payload)
        return {.payload.toSlice(), false}
    }

    private mtd enqueuePicture()
    {
        .decoder.reference().writePlanar(.queue.free())
        .queue.push(.lowDelay ? cast(s64, .queue.firstRank + .queue.count) : .decoder.pictureTime)
    }

    private mtd startAtRank(source: *ByteSource)
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
    {
        var start = .decodeStartRank(.nextRank)
        .crossesSync = false
        for
        {
            .decoder.reset()
            .damage.reset()
            .queue.restart(start)
            .hasLastTime = false
            .nextDecode  = .sampleIndex(start)
            if not .slotTimestamps or .lowDelay or not start
            {
                break
            }

            // AVI numbers packed and reordered samples as slots. An I-picture in such a slot
            // can be displayed after B-pictures that depend on the preceding GOP. When starting
            // here those pictures are skipped, so advance the first available display rank.
            .fill(source)
            .queue.firstRank += .decoder.leadingB
            if .queue.firstRank <= .nextRank
            {
                break
            }

            // The requested picture needs the preceding GOP's final anchor as well as this I.
            start        = .decodeStartRank(start - 1)
            .crossesSync = true
        }

        .started = true
    }

    // Reports what stopped the reading. A picture that lost its preceding GOP is not missed by the
    // sync picture it is stored after, so the next ones still decode.
    private mtd const raiseDamage() fail
    {
        if .crossesSync and .damage.value() is InvalidFormatError
        {
            fail LostPictureError{"Video picture predicts from a damaged one"}
        }

        try .damage.raise()
    }

    // Decodes forward until the picture of the current rank is reconstructed.
    private mtd nextDisplaySlot(source: *ByteSource)->u64 fail
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
    {
        if .nextRank >= .frames.count
        {
            fail InvalidFormatError{"Video stream has no picture at the requested position"}
        }

        // A picture that is not a clean decode point needs everything back to the last one.
        if not .started or .queue.firstRank > .nextRank
        {
            .startAtRank(source)
        }

        for
        {
            // A failed sample may have changed the reference pictures before reporting an error.
            .started = false
            .fill(source)
            if not .queue.count
            {
                try .raiseDamage()
                fail InvalidFormatError{"Video stream ends before the picture asked for"}
            }

            .started = .damage.isEmpty()
            let at = .queue.earliest()
            if .queue.firstRank == .nextRank
            {
                return at
            }

            // A picture shown before the one asked for is decoded for what it anchors, not for
            // itself.
            .givePicture(at)
            try .raiseDamage()
        }
    }

    // Reads only the independent picture named by a container sync slot.
    mtd decodeSyncPicture(source: *ByteSource, rank: u64, target: *Image)->bool fail
        where ends me
        where ends source.window
        where ends target
        where source.window apart from me
        where me apart from source
        where lends target
        where target apart from me
    {
        .started     = false
        .queue.count = 0
        .decoder.reset()
        let entry  = .frames[.sampleIndex(rank)]
        let sample = try .readSample(source, entry)
        .decoder.beginSample()
        var decoded: bool
        #[Swag.Trusted("The sample is in the payload of this stream or in the bytes of the source, and the decoder holds neither")]
        {
            decoded = try .decoder.nextPicture(sample.bytes)
        }

        if sample.borrowed
        {
            try source.skip(entry.size)
        }

        if not decoded
        {
            return false
        }

        .decoder.reference().writePlanar(ref .queue.pictures[0])
        .queue.pictures[0].view().convertToRgb(target)
        return true
    }
}

internal impl IPictureTrack for ReorderedStream
{
    mtd impl replace(frames, _: [..] const SampleEntry) fail
        where ends .frames
        where ends .sampleAtRank
    {
        var owned: Array!{SampleEntry}
        owned.add(frames)
        try .replaceFrames(#move owned)
    }

    mtd impl append(frames, _: [..] const SampleEntry) fail
        where ends .frames
        where ends .sampleAtRank
            => try .appendFrames(frames)

    mtd const impl frameCount()->u64 => .frames.count

    mtd const impl sampleIndexAtRank(rank: u64)->u32 => cast(u32, .sampleIndex(rank))

    mtd const impl presentationTimeAtRank(rank: u64)->s64
    {
        if rank >= .frames.count
        {
            return 0
        }

        return .frames[.sampleIndex(rank)].presentationTime
    }

    // Returns the first display rank at or after `rank` whose sample starts a clean decode.
    // Returns the stream length when no sync sample remains past `rank`.
    mtd const impl syncRankAt(rank: u64)->u64
    {
        var scan = rank
        while scan < .frames.count and not .isSyncRank(scan)
        {
            scan += 1
        }

        return Math.min(scan, .frames.count)
    }

    // Positions the stream so the next decoded picture has display rank `rank`.
    mtd impl seekTo(rank: u64)
    {
        if rank == .nextRank
        {
            return
        }

        // An AVI skip inside the active GOP can continue from its ready pictures and anchors.
        // A new GOP may offer a shorter decode, and backward skips always need new anchors.
        if .started and (not .slotTimestamps or rank < .nextRank or .decodeStartRank(rank) > .queue.firstRank)
        {
            .started = false
        }

        .nextRank = rank
    }
}

internal impl IPictureDecoder for ReorderedStream
{
    mtd const impl geometry()->PictureGeometry => .decoder.layout().geometry

    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
        where ends me
        where ends source.window
        where ends target
        where source.window apart from me
        where me apart from source
    {
        let at = try .nextDisplaySlot(source)
        .givePicture(at, target)
        .nextRank += 1
    }

    // Convert the queued planes in place so the slot keeps its storage for the next picture.
    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
        where ends me
        where ends source.window
        where ends target
        where lends target
        where target apart from me
        where source.window apart from me
        where me apart from source
    {
        let at = try .nextDisplaySlot(source)
        .queue.pictures[at].view().convertToRgb(target)
        .givePicture(at)
        .nextRank += 1
    }

    mtd impl decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail
        where ends me
        where ends source.window
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
        where source.window apart from me
        where me apart from source
    {
        try decodeWidened(me, source, target)
    }
}
