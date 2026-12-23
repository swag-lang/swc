//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Indexed tracks whose samples each hold one frame, in any container, with reordered pictures and open groups.
//! Not supported: Samples that hold a single field, and tracks that begin on a predicted picture.
//! Role: This file owns an indexed track: display order, seeking, and decoding on demand.
//
#global namespace Mpeg2
#global internal

using Core, Core.Errors, Pixel

// Drives an indexed MPEG-1 or MPEG-2 track independently of its container.
//
// A demuxer lists the access units in decoding order with their presentation times. A picture is
// decoded when its display rank is asked for, together with whatever it depends on; a reference
// decoded early stays in its frame until its own turn.
#[Swag.NoCopy]
struct Mpeg2Stream
{
    decoder:            Decoder
    frames:             Array!{SampleEntry}     // Samples in decoding order.
    sampleAtRank:       Array!{u32}             // Sample of each display rank, by presentation time.
    hiddenRanks:        u64                     // Samples that `sampleAtRank` starts with and the container never shows.
    payload:            Array!{u8}
    packed:             PlanarFrame     // The planes a packed picture is converted from.
    prefix:             Array!{u8}      // Bytes the container took off the front of every stored frame.
    nextRank:           u64             // Display rank the next call returns.
    origin:             u64             // Sample the decode in flight began with.
    nextDecode:         u64             // Decoding-order sample the decoder is about to read.
    started:            bool
    shown:              PictureArea     // The part of the coded pictures that is handed over.
    width:              s32             // The size of this part.
    height:             s32
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
}

impl Mpeg2Stream
{
    // Configures the decoder from the sequence headers of the track and installs its samples.
    mtd open(config: [..] const u8, frames: #move Array!{SampleEntry}) fail
    {
        try .decoder.configure(config)
        .shown  = {width: .decoder.sequence.width, height: .decoder.sequence.height}
        .width  = cast(s32, .shown.width)
        .height = cast(s32, .shown.height)

        let aspect = .decoder.sequence.sampleAspect()
        .sampleAspectWidth  = aspect.width
        .sampleAspectHeight = aspect.height
        try .replaceFrames(#move frames)
    }

    // Hands over the part `area` alone, for a container that states it. One that does not lie on whole samples
    // of the coded pictures is left out.
    mtd show(area: PictureArea)
    {
        let sequence = ref .decoder.sequence
        let isInside = area.width <= sequence.width and
                       area.height <= sequence.height and
                       area.x <= sequence.width - area.width and
                       area.y <= sequence.height - area.height
        if not isInside or not area.width or not area.height or ((area.x | area.y) & 1)
        {
            return
        }

        .shown  = area
        .width  = cast(s32, area.width)
        .height = cast(s32, area.height)

        let aspect = sequence.sampleAspect(area.width, area.height)
        .sampleAspectWidth  = aspect.width
        .sampleAspectHeight = aspect.height
    }

    // Replaces the container window while keeping the configured decoder.
    mtd replaceFrames(frames: #move Array!{SampleEntry}) fail
    {
        .frames = #move frames
        .sampleAtRank.clear()
        .rankFrames()
        .nextRank = 0
        .started  = false
    }

    // Extends the window with samples the reader has since indexed. A decode in flight goes on.
    mtd appendFrames(frames: [..] const SampleEntry) fail
    {
        .frames.add(frames)
        .rankFrames()
    }

    private mtd rankFrames()
    {
        rankByTime(ref .sampleAtRank, .frames.toSlice())
        .hiddenRanks = 0
        while .hiddenRanks < .frames.count and .frames[.sampleAtRank[.hiddenRanks]].presentationTime == NoDisplaySampleTime
        {
            .hiddenRanks += 1
        }
    }

    private mtd const shownFrames()->u64 => .frames.count - .hiddenRanks

    private mtd const sampleOf(rank: u64)->u32 => .sampleAtRank[.hiddenRanks + rank]

    private mtd const timeAt(rank: u64)->s64 => .frames[.sampleOf(rank)].presentationTime

    // Returns the sample decoding has to begin with to reach `sample`.
    //
    // A picture shown before the intra picture it follows in the stream also predicts from the
    // group before, so its decode begins one group earlier.
    private mtd const decodeStart(sample: u64)->u64
    {
        let sync = .syncSampleBefore(sample)
        if sync and .frames[sample].presentationTime < .frames[sync].presentationTime
        {
            return .syncSampleBefore(sync - 1)
        }

        return sync
    }

    private mtd const syncSampleBefore(sample: u64)->u64
    {
        var scan = sample
        while scan and not .frames[scan].isSync
        {
            scan -= 1
        }

        return scan
    }

    // Decodes forward until the picture of the current rank is in a frame.
    private mtd nextFrame(source: *ByteSource)->*const Frame fail
    {
        if .nextRank >= .shownFrames()
        {
            fail InvalidFormatError{"MPEG-2 stream has no picture at the requested position"}
        }

        let sample = cast(u64, .sampleOf(.nextRank))
        if .started
        {
            if let ready = .decoder.find(sample)
            {
                return ready
            }
        }

        // Decoding goes on from where it stands unless a later group gives a shorter way.
        let start = .decodeStart(sample)
        if not .started or start < .origin or sample < .nextDecode or start > .nextDecode
        {
            .decoder.reset()
            .origin     = start
            .nextDecode = start
        }

        // A sample that fails may have changed the reference frames first.
        .started = false
        while .nextDecode <= sample
        {
            try readStoredFrame(source, .frames[.nextDecode], .prefix.toSlice(), ref .payload)

            // No other picture predicts from a bidirectional one, and those that open the group
            // lack a reference when the decode began there.
            var problem: Swag.Error
            catch .decoder.decode(ref .payload, .nextDecode, skipsBidirectional: .nextDecode != sample) into problem
            if not problem.value()
            {
                .nextDecode += 1
                continue
            }

            // The second field of an intra frame can predict from the frame before, which only
            // its macroblocks tell. The decode then has to begin one group earlier.
            if .nextDecode != .origin or not .origin or not .decoder.lacksOlderFrame()
            {
                fail problem.value()
            }

            .origin     = .syncSampleBefore(.origin - 1)
            .nextDecode = .origin
            .decoder.reset()
        }

        .started = true
        return unwrap .decoder.find(sample)
    }
}

internal impl IPictureTrack for Mpeg2Stream
{
    mtd impl replace(frames, _: [..] const SampleEntry) fail
    {
        var owned: Array!{SampleEntry}
        owned.add(frames)
        try .replaceFrames(#move owned)
    }

    mtd impl append(frames, _: [..] const SampleEntry) fail => try .appendFrames(frames)

    mtd const impl frameCount()->u64 => .shownFrames()

    mtd const impl sampleIndexAtRank(rank: u64)->u32 => .sampleOf(rank)

    mtd const impl presentationTimeAtRank(rank: u64)->s64 => rank < .shownFrames() ? .timeAt(rank) : 0

    // Returns the first display rank at or after `rank` whose sample starts a clean decode, or
    // the stream length when there is none.
    mtd const impl syncRankAt(rank: u64)->u64
    {
        var scan = rank
        while scan < .shownFrames() and not .frames[.sampleOf(scan)].isSync
        {
            scan += 1
        }

        return Math.min(scan, .shownFrames())
    }

    // Positions the stream so the next decoded picture has display rank `rank`.
    mtd impl seekTo(rank: u64) { .nextRank = rank }
}

internal impl IPictureDecoder for Mpeg2Stream
{
    mtd const impl geometry()->PictureGeometry => {.width, .height, .sampleAspectWidth, .sampleAspectHeight}

    // Decodes the picture with the current display rank and hands over its planes unconverted.
    mtd impl decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let frame = try .nextFrame(source)
        frame.writePlanar(ref .decoder.sequence, .shown, target)
        .nextRank += 1
    }

    // Decodes the picture with the current display rank and converts it to packed colour.
    mtd impl decodeNext(source: *ByteSource, target: *Image) fail
    {
        let frame = try .nextFrame(source)
        frame.writePlanar(ref .decoder.sequence, .shown, ref .packed)
        .packed.view().convertToRgb(target)
        .nextRank += 1
    }
}
