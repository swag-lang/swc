#global internal
#global namespace Vp8

using Core, Core.Errors, Pixel

// Indexed VP8 packets in decode order and the displayed ranks that select them.
// A seek reuses them when it stays within the decoded group and otherwise starts at a key.
#[Swag.NoCopy]
struct Stream
{
    decoder:        Pixel.Vp8.Decoder
    samples:        Array!{SampleEntry}
    displayed:      Array!{u64}
    prefix:         Array!{u8}
    payload:        Array!{u8}
    next:           u64
    decodedThrough: u64 = Swag.U64.Max
    width:          s32
    height:         s32
}

impl Stream
{
    mtd open(frames: #move Array!{SampleEntry}, prefix: [..] const u8, width, height: s32, undisplayed: [..] const SampleEntry) fail
    {
        .width  = width
        .height = height
        .prefix.clear()
        .prefix.add(prefix)
        try .replaceFrames(#move frames, undisplayed)
    }

    mtd replaceFrames(frames: Array!{SampleEntry}, undisplayed: [..] const SampleEntry) fail
    {
        if frames.isEmpty()
        {
            fail InvalidFormatError{"Matroska VP8 track has no displayed pictures"}
        }

        let pictures = frames.toSlice()
        try checkIndex(pictures, undisplayed.count, frames.front().presentationTime)
        .samples.clear()
        .displayed.clear()
        .appendIndex(pictures, undisplayed)
        .next = 0
        .decodedThrough = Swag.U64.Max
    }

    mtd appendFrames(frames, undisplayed: [..] const SampleEntry) fail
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
                fail InvalidFormatError{"Matroska VP8 pictures are out of presentation order"}
            }

            let count = cast(u64, frame.undisplayedBefore)
            if count > remaining
            {
                fail InvalidFormatError{"Matroska VP8 packet index omits an undisplayed picture"}
            }

            previous  = frame.presentationTime
            remaining -= count
        }

        if remaining
        {
            fail InvalidFormatError{"Matroska VP8 packet index has an unattached reference picture"}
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

    mtd const presentationTimeAtRank(rank: u64)->s64
        => rank < .displayed.count ? .samples[.displayed[rank]].presentationTime : 0

    mtd const syncRankAt(rank: u64)->u64
    {
        var at = rank
        while at < .displayed.count and not .samples[.displayed[at]].startsDecodableGroup()
        {
            at += 1
        }

        return Math.min(at, .displayed.count)
    }

    mtd seekTo(rank: u64)
    {
        .next = rank
    }

    private mtd decodePicture(source: *ByteSource)->YuvPlanarView fail
    {
        if .next >= .displayed.count
        {
            fail InvalidFormatError{"VP8 stream has no picture at the requested position"}
        }

        let wanted = .displayed[.next]
        var first  = wanted
        if .decodedThrough == Swag.U64.Max or wanted != .decodedThrough + 1
        {
            while first and not .samples[first].isSync
            {
                first -= 1
            }

            if not .samples[first].isSync
            {
                fail InvalidFormatError{"VP8 seek has no preceding key picture"}
            }

            if .decodedThrough != Swag.U64.Max and
               .decodedThrough >= first and
               .decodedThrough < wanted
            {
                first = .decodedThrough + 1
            }
        }

        defer #fail .decodedThrough = Swag.U64.Max
        for index in first until wanted
        {
            let data = try .readPacket(source, .samples[index])
            try .decoder.advanceFrame(data, .width, .height)
        }

        let data    = try .readPacket(source, .samples[wanted])
        let picture = try .decoder.decodeFrame(data, .width, .height)
        .decodedThrough = wanted
        .next += 1
        return picture
    }

    private mtd readPacket(source: *ByteSource, sample: SampleEntry)->[..] const u8 fail
    {
        let options = DecodeOptions{}
        if .prefix.count > options.maxInputBytes or sample.size > options.maxInputBytes - .prefix.count
        {
            fail UnsupportedFormatError{"VP8 packet exceeds the encoded input limit"}
        }

        var data: [..] const u8
        if .prefix.isEmpty()
        {
            try source.seek(sample.offset)
            let bytes = try source.peek(sample.size)
            data = bytes[until sample.size]
        }
        else
        {
            try readStoredFrame(source, sample, .prefix.toSlice(), ref .payload)
            data = .payload.toSlice()
        }

        return data
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        let view = try .decodePicture(source)
        view.convertToRgb(target)
    }

    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let view = try .decodePicture(source)
        target.resize(view.width, view.height)
        target.matrix      = view.matrix
        target.studioRange = view.studioRange

        for row in cast(u64, view.height)
        {
            let width = cast(u64, view.width)
            Memory.copy(target.luma.storage() + row * width, view.luma + row * view.lumaStride, width)
        }

        for row in cast(u64, view.chromaHeight())
        {
            let width = cast(u64, view.chromaWidth())
            Memory.copy(target.chromaB.storage() + row * width, view.chromaB + row * view.chromaStride, width)
            Memory.copy(target.chromaR.storage() + row * width, view.chromaR + row * view.chromaStride, width)
        }
    }
}
