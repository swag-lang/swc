#global namespace RealVideo
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors, Pixel

// One reference waits while the following B pictures are emitted.
private const HeldPictures = 2_u64

// Drives an indexed RealVideo 4 track independently of its container.
//
// The container corrects legacy timestamps from the RV40 clock before handing over samples.
// Reference pictures arrive before their dependent B pictures and wait for their display turn.
#[Swag.NoCopy]
struct Stream
{
    decoder:        Decoder
    config:         Array!{u8}
    frames:         Array!{SampleEntry}     // Samples in decoding order.
    sampleAtRank:   Array!{u32}             // Sample of each display rank, by container time.
    payload:        Array!{u8}
    prefix:         Array!{u8}     // Bytes the container took off the front of every stored frame.
    queue:          PictureQueue!{HeldPictures}
    nextRank:       u64      // Display rank the next call returns.
    nextDecode:     u64      // Decoding-order sample the decoder is about to read.
    startTime:      s64      // Pictures before this sync point need references outside the window.
    maxEmittedTime: s64      // Latest presentation time already returned to the caller.
    hasEmittedTime: bool     // A later append must not move an already returned rank.
    started:        bool
    damage:         Swag.Error     // What stopped the reading. A restart clears it.
    width:          s32
    height:         s32
}

impl Stream
{
    // Configures the decoder from a container's setup headers and installs the samples.
    mtd open(config: [..] const u8, frames: #move Array!{SampleEntry}) fail
        where ends .sampleAtRank
        where ends .config
        where ends .frames
    {
        if not config.count
        {
            fail InvalidFormatError{"RealVideo track has no decoder configuration"}
        }

        .config.clear()
        .config.add(config)
        let size = try configurationSize(.config.toSlice())
        .width  = size.width
        .height = size.height
        try .decoder.configure(.width, .height)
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
        rankByTime(ref .sampleAtRank, .frames.toSlice())
    }

    // Installs a window and starts over from its first picture.
    mtd installFrames(frames: #move Array!{SampleEntry})
        where ends .sampleAtRank
        where ends .frames
    {
        .frames = #move frames
        .rebuildOrder()
        .nextRank       = 0
        .nextDecode     = 0
        .started        = false
        .queue.count    = 0
        .maxEmittedTime = 0
        .hasEmittedTime = false
        .decoder.reset()
    }

    // Replaces the container window while keeping the configured decoder.
    mtd replaceFrames(frames: #move Array!{SampleEntry}) fail
        where ends .sampleAtRank
        where ends .frames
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

        // Rebuilding display order is safe only while every new picture sorts after all ranks
        // already returned. A late legacy-clock timestamp would renumber a picture the caller
        // has already consumed, while nextRank still points past that old rank.
        if .hasEmittedTime
        {
            for entry in frames where entry.presentationTime < .maxEmittedTime
            {
                fail InvalidFormatError{"RealVideo append would reorder an already emitted picture"}
            }
        }

        .frames.add(frames)
        .rebuildOrder()
    }

    mtd const isSyncRank(rank: u64)->bool
    {
        let sample = cast(u64, .sampleAtRank[rank])
        return sample < .frames.count and .frames[sample].isSync
    }

    // Returns the last display rank at or before `rank` whose sample starts a clean decode,
    // which is where decoding the picture of `rank` has to begin.
    mtd const decodeStartRank(rank: u64)->u64
    {
        if not .sampleAtRank.count
        {
            return 0
        }

        var scan = Math.min(rank, .sampleAtRank.count - 1)
        while scan > 0 and not .isSyncRank(scan)
        {
            scan -= 1
        }

        return scan
    }

    // Fills the queue, and records in `damage` a sample that does not decode.
    //
    // The reference held then is still right when it is shown before the damaged picture.
    mtd fill(source: *ByteSource)
        where ends me
        where ends source.window
        where me apart from source
        where source.window apart from me
    {
        if .damage.isEmpty()
        {
            catch .readAhead(source) into .damage
        }

        if .damage.isEmpty() or not .queue.count or .queue.firstRank >= .sampleAtRank.count
        {
            return
        }

        let failed = .frames[.nextDecode - 1].presentationTime
        if failed <= .IPictureTrack.presentationTimeAtRank(.queue.firstRank)
        {
            .queue.count = 0
        }
    }

    // Reads samples until enough pictures are held to know which of them comes first.
    private mtd readAhead(source: *ByteSource) fail
    {
        while .queue.count < 2 and .nextDecode < .frames.count
        {
            let entry = .frames[.nextDecode]
            .nextDecode += 1

            // An open group can store earlier B pictures immediately after its I picture.
            // Seeking starts at that I picture; those B pictures belong to the previous group.
            if entry.presentationTime < .startTime
            {
                continue
            }

            try readStoredFrame(source, entry, .prefix.toSlice(), ref .payload)

            try .decoder.decode(.payload.toSlice(), .queue.free())
            .queue.push(entry.presentationTime)
        }
    }
}

internal impl IPictureTrack for Stream
{
    mtd impl replace(frames, _: [..] const SampleEntry) fail
        where ends .sampleAtRank
        where ends .frames
    {
        var owned: Array!{SampleEntry}
        owned.add(frames)
        try .replaceFrames(#move owned)
    }

    mtd impl append(frames, _: [..] const SampleEntry) fail
        where ends .sampleAtRank
        where ends .frames
    {
        try .appendFrames(frames)
    }

    mtd const impl frameCount()->u64 => .sampleAtRank.count

    mtd const impl sampleIndexAtRank(rank: u64)->u32 => .sampleAtRank[rank]

    mtd const impl presentationTimeAtRank(rank: u64)->s64
    {
        if rank >= .sampleAtRank.count
        {
            return 0
        }

        return .frames[cast(u64, .sampleAtRank[rank])].presentationTime
    }

    // Returns the first display rank at or after `rank` whose sample starts a clean decode.
    // Returns the stream length when no sync sample remains past `rank`.
    mtd const impl syncRankAt(rank: u64)->u64
    {
        var scan = rank
        while scan < .sampleAtRank.count and not .isSyncRank(scan)
        {
            scan += 1
        }

        return Math.min(scan, .sampleAtRank.count)
    }

    // Positions the stream so the next decoded picture has display rank `rank`.
    mtd impl seekTo(rank: u64)
    {
        if rank == .nextRank
        {
            return
        }

        .nextRank = rank
        .started  = false
    }

    mtd impl releasePending()
        where ends .queue.pictures
    {
        .queue.count = 0
        .started     = false
        for ref picture in .queue.pictures
        {
            deref picture = {}
        }
    }
}

internal impl IPictureDecoder for Stream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height}

    // Decodes forward until the picture of the current rank is reconstructed.
    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
        where ends me
        where ends source.window
        where ends target
        where source.window apart from me
        where me apart from source
    {
        if .nextRank >= .sampleAtRank.count
        {
            fail InvalidFormatError{"RealVideo stream has no picture at the requested position"}
        }

        // A picture that is not a clean decode point needs everything back to the last one.
        if not .started or .queue.firstRank > .nextRank
        {
            .decoder.reset()
            .damage.reset()
            .queue.restart(.decodeStartRank(.nextRank))
            .nextDecode = cast(u64, .sampleAtRank[.queue.firstRank])
            .startTime  = .frames[.nextDecode].presentationTime
        }

        for
        {
            // A sample that fails may have changed the reference pictures first, and has no
            // picture to keep the display ranks of the ones after it.
            .started = false
            .fill(source)
            if not .queue.count
            {
                try .damage.raise()
                fail InvalidFormatError{"RealVideo stream ends before the picture asked for"}
            }

            .started = .damage.isEmpty()
            let at = .queue.earliest()
            if .queue.firstRank == .nextRank
            {
                let emittedTime = .queue.times[at]
                .queue.remove(at, target)
                if .hasEmittedTime
                {
                    .maxEmittedTime = Math.max(.maxEmittedTime, emittedTime)
                }
                else
                {
                    .maxEmittedTime = emittedTime
                }

                .hasEmittedTime = true
                .nextRank       += 1
                return
            }

            // A picture shown before the one asked for is decoded for what it anchors, not for
            // itself.
            .queue.remove(at)
            try .damage.raise()
        }
    }

    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
        where ends me
        where ends source.window
        where ends target
        where lends target
        where target apart from me
        where source.window apart from me
        where me apart from source
    {
        try decodeThroughPlanes(me, source, target)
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
