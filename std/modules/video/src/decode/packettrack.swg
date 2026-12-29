//! Format: Format-neutral packet index of a codec that shows its pictures in decode order.
//! Supported: Stored packets that show no picture, display ranks, clean decode points, and the packets one picture needs.
//! Not supported: This file does not decode a concrete picture format, nor reorder pictures for display.
//! Role: This file owns the packet table and decode position VP8, VP9, AV1, ProRes and DNxHD tracks share.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors, Pixel

// H.273 matrix coefficients code of a track that declares none.
const UnspecifiedMatrix = 2_u16

// Returns the matrix of a declared H.273 code, or the usual one for the picture size.
//
// Only planes that all have full resolution can hold RGB.
func declaredMatrix(code: u16, width, height: s32, fullPlanes: bool)->YuvMatrix
{
    switch code
    {
    case 0:     return fullPlanes ? .Identity : .Bt601
    case 1:     return .Bt709
    case 5, 6:  return .Bt601
    case 9, 10: return .Bt2020
    default:    return width >= 1280 or height > 576 ? .Bt709 : .Bt601
    }
}

// How a container places one stored packet before decoding it.
struct PacketSummary
{
    showsPicture:  bool
    startsWithKey: bool
}

// Builds the two packet lists of a `PacketTrack` from packets in decode order.
//
// The packets themselves tell whether they are keys and whether they show a picture.
struct PacketIndex
{
    frames:      Array!{SampleEntry}
    undisplayed: Array!{SampleEntry}
    waiting:     u32      // Undisplayed packets that no displayed one follows yet.
    hasKey:      bool     // One of them is a key.
}

impl PacketIndex
{
    // Appends the packet `data` of a VP8, VP9 or AV1 stream, which `sample` places.
    mtd add(kind: PictureKind, data: [..] const u8, sample: SampleEntry) fail
        where ends .frames
        where ends .undisplayed
    {
        var summary: PacketSummary
        switch kind
        {
        case .Vp9: summary = Vp9.summarizePacket(data)
        case .Av1: summary = Av1.summarizePacket(data)
        default:   summary = {showsPicture: (data[0] & 0x10) != 0, startsWithKey: (data[0] & 1) == 0}
        }

        try .place(summary, sample)
    }

    // Appends the packet that `sample` places and `summary` describes.
    mtd place(summary: PacketSummary, sample: SampleEntry) fail
        where ends .frames
        where ends .undisplayed
    {
        const MaxPackets = 1 << 22_u64
        if .frames.count + .undisplayed.count == MaxPackets
        {
            fail UnsupportedFormatError{"picture packet index exceeds the decoder limits"}
        }

        var entry = sample
        entry.isSync = summary.startsWithKey
        if not summary.showsPicture
        {
            .undisplayed.add(entry)
            .waiting += 1
            .hasKey  = .hasKey or summary.startsWithKey
            return
        }

        entry.undisplayedBefore    = .waiting
        entry.undisplayedKeyBefore = .hasKey
        .frames.add(entry)
        .waiting = 0
        .hasKey  = false
    }

    // Leaves out the last group of a stream that goes on, once finished. Fails when nothing is left.
    mtd keepWholeGroups() fail
        where ends .frames
        where ends .undisplayed
    {
        try keepWholeGroups(ref .frames)
        var count = 0_u64
        for ref frame in .frames
        {
            count += frame.undisplayedBefore
        }

        .undisplayed.resize(count)
    }

    // Leaves out the packets after the last displayed picture, whose content nothing shows.
    mtd finish()
        where ends .undisplayed
    {
        .undisplayed.resize(.undisplayed.count - .waiting)
        .waiting = 0
        .hasKey  = false
    }
}

// Stored packets in decode order and the displayed ranks that select them.
//
// These formats show their pictures in the order they decode them, but may store packets that only
// refresh references. Such a packet keeps its place in the decode order and has no display rank.
// Decoding reuses the packets already submitted when the next picture follows them within its
// group, and otherwise starts at the preceding key packet.
#[Swag.NoCopy]
struct PacketTrack
{
    samples:        Array!{SampleEntry}
    displayed:      Array!{u64}
    prefix:         Array!{u8}
    payload:        Array!{u8}
    next:           u64
    decodedThrough: u64 = Swag.U64.Max
    isIntraOnly:    bool     // Every picture decodes alone, whatever the container marked.
    triesFirst:     bool     // The first packet can start a decode without being a key.
}

impl PacketTrack
{
    mtd open(frames: [..] const SampleEntry, prefix: [..] const u8, undisplayed: [..] const SampleEntry) fail
        where ends .displayed
        where ends .samples
        where ends .prefix
    {
        .prefix.clear()
        .prefix.add(prefix)
        try .replaceFrames(frames, undisplayed)
    }

    // Installs displayed packets, with the undisplayed ones each of them counts before itself.
    mtd replaceFrames(frames, undisplayed: [..] const SampleEntry) fail
        where ends .displayed
        where ends .samples
    {
        if not frames.count
        {
            fail InvalidFormatError{"picture track has no displayed pictures"}
        }

        try checkIndex(frames, undisplayed.count, frames[0].presentationTime)
        .samples.clear()
        .displayed.clear()
        .appendIndex(frames, undisplayed)
        .next = 0
        .forgetHistory()
    }

    mtd appendFrames(frames, undisplayed: [..] const SampleEntry) fail
        where ends .displayed
        where ends .samples
    {
        try checkIndex(frames, undisplayed.count, .samples[.displayed.back()].presentationTime)
        .appendIndex(frames, undisplayed)
    }

    private func checkIndex(frames: [..] const SampleEntry, undisplayedCount: u64, startingTime: s64) fail
    {
        var previous  = startingTime
        var remaining = undisplayedCount
        for frame in frames
        {
            if frame.presentationTime < previous
            {
                fail InvalidFormatError{"pictures shown in decode order have decreasing presentation times"}
            }

            let count = cast(u64, frame.undisplayedBefore)
            if count > remaining
            {
                fail InvalidFormatError{"picture packet index omits an undisplayed picture"}
            }

            previous  = frame.presentationTime
            remaining -= count
        }

        if remaining
        {
            fail InvalidFormatError{"picture packet index has an unattached reference picture"}
        }
    }

    private mtd appendIndex(frames, undisplayed: [..] const SampleEntry)
    {
        var preceding = 0_u64
        for frame in frames
        {
            let end = preceding + cast(u64, frame.undisplayedBefore)
            .samples.add(undisplayed[preceding until end])
            .displayed.add(.samples.count)
            .samples.add(frame)
            preceding = end
        }
    }

    // Requires the next decode to start at a key packet.
    mtd forgetHistory()
    {
        .decodedThrough = Swag.U64.Max
    }

    // Returns the packets to submit for the next displayed picture. `wanted` shows it, and
    // `restarts` tells that `first` is a key packet and not the successor of the last submission.
    mtd const nextPackets()->struct { first, wanted: u64, restarts: bool } fail
    {
        if .next >= .displayed.count
        {
            fail InvalidFormatError{"picture track has no picture at the requested position"}
        }

        let wanted    = .displayed[.next]
        let continues = .decodedThrough != Swag.U64.Max and .decodedThrough < wanted
        if continues and .decodedThrough + 1 == wanted
        {
            return {first: wanted, wanted: wanted, restarts: false}
        }

        var first = wanted
        while first and not .samples[first].isSync
        {
            first -= 1
        }

        if not .samples[first].isSync and not .triesFirst
        {
            fail InvalidFormatError{"picture seek has no preceding key picture"}
        }

        if continues and .decodedThrough >= first
        {
            return {first: .decodedThrough + 1, wanted: wanted, restarts: false}
        }

        return {first: first, wanted: wanted, restarts: true}
    }

    // Records that every packet through the next displayed picture has been submitted.
    mtd advance()
    {
        .decodedThrough = .displayed[.next]
        .next += 1
    }

    // Returns one stored packet, borrowed until the next read of the track or its source.
    mtd readPacket(source: *ByteSource, index: u64)->[..] const u8 fail
        where result from me or source
        where ends source.window
        where ends .payload
        where source.window apart from me
        where .payload apart from source
    {
        let sample  = .samples[index]
        let options = DecodeOptions{}
        if .prefix.count > options.maxInputBytes or sample.size > options.maxInputBytes - .prefix.count
        {
            fail UnsupportedFormatError{"picture packet exceeds the encoded input limit"}
        }

        if .prefix.isEmpty() and not sample.isDeflated
        {
            try source.seek(sample.offset)
            let bytes = try source.peek(sample.size)
            return bytes[until sample.size]
        }

        try readStoredFrame(source, sample, .prefix.toSlice(), ref .payload)
        return .payload.toSlice()
    }
}

internal impl IPictureTrack for PacketTrack
{
    mtd impl replace(frames, undisplayed: [..] const SampleEntry) fail
        where ends .displayed
        where ends .samples
            => try .replaceFrames(frames, undisplayed)

    mtd impl append(frames, undisplayed: [..] const SampleEntry) fail
        where ends .displayed
        where ends .samples
            => try .appendFrames(frames, undisplayed)

    mtd const impl frameCount()->u64 => .displayed.count

    mtd const impl sampleIndexAtRank(rank: u64)->u32 => cast(u32, .displayed[rank])

    mtd const impl presentationTimeAtRank(rank: u64)->s64
        => rank < .displayed.count ? .samples[.displayed[rank]].presentationTime : 0

    // Returns the first display rank at or after `rank` whose group starts a clean decode.
    mtd const impl syncRankAt(rank: u64)->u64
    {
        var at = rank
        while at < .displayed.count and
              not .isIntraOnly and
              not .samples[.displayed[at]].startsDecodableGroup()
        {
            at += 1
        }

        return Math.min(at, .displayed.count)
    }

    mtd impl seekTo(rank: u64)
    {
        .next = rank
    }
}
