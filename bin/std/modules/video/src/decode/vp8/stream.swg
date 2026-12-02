#global internal
#global namespace Vp8

using Core, Core.Errors, Pixel

// Indexed VP8 pictures in presentation order. Sequential decoding keeps its references.
// A seek reuses them when it stays within the decoded group and otherwise starts at a key.
#[Swag.NoCopy]
struct Stream
{
    decoder:        Pixel.Vp8.Decoder
    samples:        Array!{SampleEntry}
    prefix:         Array!{u8}
    payload:        Array!{u8}
    next:           u64
    decodedThrough: u64 = Swag.U64.Max
    width:          s32
    height:         s32
}

impl Stream
{
    mtd open(frames: Array!{SampleEntry}, prefix: const [..] u8, width, height: s32) fail
    {
        .width  = width
        .height = height
        .prefix.clear()
        .prefix.add(prefix)
        try .replaceFrames(#move frames)
    }

    mtd replaceFrames(frames: Array!{SampleEntry}) fail
    {
        if frames.isEmpty()
        {
            fail InvalidFormatError{"Matroska VP8 track has no pictures"}
        }

        try checkOrder(frames.toSlice(), frames.front().presentationTime)
        .samples        = #move frames
        .next           = 0
        .decodedThrough = Swag.U64.Max
    }

    mtd appendFrames(frames: const [..] SampleEntry) fail
    {
        try checkOrder(frames, .samples.back().presentationTime)
        .samples.add(frames)
    }

    private func checkOrder(frames: const [..] SampleEntry, startingTime: s64) fail
    {
        var previous = startingTime
        for frame in frames
        {
            if frame.presentationTime < previous
            {
                fail InvalidFormatError{"Matroska VP8 pictures are out of presentation order"}
            }

            previous = frame.presentationTime
        }
    }

    mtd const presentationTimeAtRank(rank: u64)->s64
        => rank < .samples.count ? .samples[rank].presentationTime : 0

    mtd const syncRankAt(rank: u64)->u64
    {
        var at = rank
        while at < .samples.count and not .samples[at].isSync
        {
            at += 1
        }

        return Math.min(at, .samples.count)
    }

    mtd seekTo(rank: u64)
    {
        .next = rank
    }

    private mtd decodePicture(source: *ByteSource)->YuvPlanarView fail
    {
        if .next >= .samples.count
        {
            fail InvalidFormatError{"VP8 stream has no picture at the requested position"}
        }

        var first = .next
        if .decodedThrough == Swag.U64.Max or .next != .decodedThrough + 1
        {
            while first and not .samples[first].isSync
            {
                first -= 1
            }

            if not .samples[first].isSync
            {
                fail InvalidFormatError{"VP8 seek has no preceding key picture"}
            }

            if .decodedThrough != Swag.U64.Max and .decodedThrough >= first and .decodedThrough < .next
            {
                first = .decodedThrough + 1
            }
        }

        defer #fail .decodedThrough = Swag.U64.Max
        for index in first until .next
        {
            discard try .readPicture(source, .samples[index])
        }

        let picture = try .readPicture(source, .samples[.next])
        .decodedThrough = .next
        .next += 1
        return picture
    }

    private mtd readPicture(source: *ByteSource, sample: SampleEntry)->YuvPlanarView fail
    {
        let options = DecodeOptions{}
        if .prefix.count > options.maxInputBytes or sample.size > options.maxInputBytes - .prefix.count
        {
            fail UnsupportedFormatError{"VP8 packet exceeds the encoded input limit"}
        }

        var data: const [..] u8
        if .prefix.isEmpty()
        {
            try source.seek(sample.offset)
            let bytes = try source.peek(sample.size)
            data = bytes[until sample.size]
        }
        else
        {
            try readStoredFrame(source, sample, .prefix.toSlice(), &.payload)
            data = .payload.toSlice()
        }

        return try .decoder.decodeFrame(data, .width, .height)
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
