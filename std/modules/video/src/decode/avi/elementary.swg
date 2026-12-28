//! Format: Coded pictures inside an Audio Video Interleave file whose codec states where they start.
//! Supported: H.264/AVC, H.265/HEVC, MPEG-1, MPEG-2, VP8, VP9, AV1 and VC-1 pictures, pictures shown out of the order they are stored in, and slots without a picture.
//! Not supported: H.264 and H.265 units that state their length in place of a start code.
//! Role: This file reads the chunks of the picture stream as one elementary stream or as packets, and gives each picture its slot on screen.
//
#global namespace Avi
#global internal

using Core, Core.Errors

private const AvcFourCcs: [7] u32 = [
    fourCc('H'_u32, '2'_u32, '6'_u32, '4'_u32),
    fourCc('X'_u32, '2'_u32, '6'_u32, '4'_u32),
    fourCc('A'_u32, 'V'_u32, 'C'_u32, '1'_u32),
    fourCc('D'_u32, 'A'_u32, 'V'_u32, 'C'_u32),
    fourCc('V'_u32, 'S'_u32, 'S'_u32, 'H'_u32),
    fourCc('S'_u32, 'M'_u32, 'V'_u32, '2'_u32),
    fourCc('Q'_u32, '2'_u32, '6'_u32, '4'_u32)]

private const HevcFourCcs: [5] u32 = [
    fourCc('H'_u32, 'E'_u32, 'V'_u32, 'C'_u32),
    fourCc('H'_u32, '2'_u32, '6'_u32, '5'_u32),
    fourCc('X'_u32, '2'_u32, '6'_u32, '5'_u32),
    fourCc('H'_u32, 'V'_u32, 'C'_u32, '1'_u32),
    fourCc('H'_u32, 'E'_u32, 'V'_u32, '1'_u32)]

// The two last ones are the stream types of MPEG-1 and MPEG-2 after four bytes of zeros.
private const Mpeg2FourCcs: [7] u32 = [
    fourCc('M'_u32, 'P'_u32, 'G'_u32, '1'_u32),
    fourCc('M'_u32, 'P'_u32, 'G'_u32, '2'_u32),
    fourCc('M'_u32, 'P'_u32, 'E'_u32, 'G'_u32),
    fourCc('P'_u32, 'I'_u32, 'M'_u32, '1'_u32),
    fourCc('V'_u32, 'C'_u32, 'R'_u32, '2'_u32),
    0x1000_0001,
    0x1000_0002]

// The pictures of a stream whose codec marks its units with start codes, or tells keys and shown
// pictures from its packets.
//
// A chunk normally holds one picture. The codecs with start codes do not rely on it: their chunks are
// read one after the other as the stream the encoder made, and the pictures are found by their content.
#[Swag.NoCopy]
struct ElementaryTrack
{
    kind:   PictureKind             // `Avc`, `Hevc`, `Mpeg2`, `Vp8`, `Vp9`, `Av1` or `Vc1`.
    layout: MpegPs.StreamLayout     // Where the bytes of the stream lie in the file.
    source: ByteSource              // The stream, on its own.
    setup:  Array!{u8}              // What the bitmap header holds for the VC-1 decoder.
    video:  PictureStream
    slots:  u64     // Slots of the declared rate, with or without a picture.
}

impl ElementaryTrack
{
    // Returns the kind of picture stream that four characters name, if it is one read here.
    func kindOf(code: u32)->struct { isKnown: bool, kind: PictureKind }
    {
        let upper = Video.upperFourCc(code)
        if Slice.contains(AvcFourCcs, upper)
        {
            return {true, PictureKind.Avc}
        }

        if Slice.contains(HevcFourCcs, upper)
        {
            return {true, PictureKind.Hevc}
        }

        if Video.isVc1FourCc(upper)
        {
            return {true, PictureKind.Vc1}
        }

        switch upper
        {
        case fourCc('V'_u32, 'P'_u32, '8'_u32, '0'_u32): return {true, PictureKind.Vp8}
        case fourCc('V'_u32, 'P'_u32, '9'_u32, '0'_u32): return {true, PictureKind.Vp9}
        case fourCc('A'_u32, 'V'_u32, '0'_u32, '1'_u32): return {true, PictureKind.Av1}
        }

        return {Slice.contains(Mpeg2FourCcs, upper), PictureKind.Mpeg2}
    }

    // Finds the pictures in the chunks `frames` lists, one for each slot.
    //
    // This track must stay where it is from then on.
    mtd open(source: *ByteSource, frames: [..] const FrameEntry, width, height: s32) fail
        where ends .layout.extents
        where ends .layout.marks
    {
        switch .kind
        {
        case .Vp8, .Vp9, .Av1:
            try .indexPackets(source, frames, width, height)

        case .Vc1:
            try .indexVc1(source, frames, width, height)

        case .Avc:
            var parser: MpegTs.AvcParser
            try .index(source, frames, ref parser)

        case .Hevc:
            var parser: MpegTs.HevcParser
            try .index(source, frames, ref parser)

        default:
            var parser: MpegTs.Mpeg2Parser
            try .index(source, frames, ref parser)
        }
    }

    private mtd indexPackets(source: *ByteSource, frames: [..] const FrameEntry, width, height: s32) fail
    {
        var index: PacketIndex
        var position = 0_u64
        for entry, slot in frames where entry.size
        {
            let size = cast(u64, entry.size)
            if entry.offset > source.size() or size > source.size() - entry.offset
            {
                fail InvalidFormatError{"AVI frame payload is truncated"}
            }

            try source.seek(entry.offset)
            let data = try source.peek(size)
            try index.add(.kind, data[until size], SampleEntry{offset: position, size: size, presentationTime: cast(s64, slot)})
            .layout.append({offset: entry.offset, size: size})
            position += size
        }

        index.finish()
        if index.frames.isEmpty()
        {
            fail InvalidFormatError{"AVI video stream has no displayed picture"}
        }

        .slots  = frames.count
        .source = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try .video.open(.kind, [], index.frames.toSlice(), [], width, height, index.undisplayed.toSlice())
    }

    private mtd indexVc1(source: *ByteSource, frames: [..] const FrameEntry, width, height: s32) fail
    {
        var decoder: Vc1.PictureDecoder
        decoder.containerWidth  = width
        decoder.containerHeight = height
        var samples:     Array!{SampleEntry}
        var isReference: Array!{bool}
        var position = 0_u64

        // The simple and main profiles have no start codes.
        let isMarked = .setup.isEmpty() or Mpeg2.nextStartCode(.setup.toSlice(), 0) != .setup.count
        for entry, slot in frames where entry.size
        {
            let size = cast(u64, entry.size)
            if entry.offset > source.size() or size > source.size() - entry.offset
            {
                fail InvalidFormatError{"AVI frame payload is truncated"}
            }

            // Some writers only keep the headers of the advanced profile in the first picture.
            try source.seek(entry.offset)
            let window  = (try source.peek(Math.min(size, Vc1.MaxSetupSize)))[until Math.min(size, Vc1.MaxSetupSize)]
            let headers = isMarked ? Vc1.setupSize(window) : 0
            if samples.isEmpty()
            {
                .setup.add(window[until headers])
                try decoder.configure(.setup.toSlice())
            }

            let summary = try Vc1.summarize(ref decoder.sequence, Vc1.skipFrameCode(window[headers until window.count]))
            samples.add({offset: position, size: size, presentationTime: cast(s64, slot), isSync: summary.isSync})
            isReference.add(summary.isReference)
            .layout.append({offset: entry.offset, size: size})
            position += size
        }

        if samples.isEmpty()
        {
            fail InvalidFormatError{"AVI video stream has no displayed picture"}
        }

        Vc1.reorderTimes(ref samples, isReference.toSlice())
        .slots  = frames.count
        .source = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try .video.open(.Vc1, .setup.toSlice(), samples.toSlice(), [], width, height)
    }

    private mtd index(source: *ByteSource, frames: [..] const FrameEntry, parser: MpegTs.IPictureParser) fail
    {
        var index: MpegTs.PictureIndex
        index.parser = parser
        for entry, slot in frames
        {
            if not entry.size
            {
                continue
            }

            let size = cast(u64, entry.size)
            if entry.offset > source.size() or size > source.size() - entry.offset
            {
                fail InvalidFormatError{"AVI frame payload is truncated"}
            }

            index.addTime({0, cast(s64, slot)})
            .layout.append({offset: entry.offset, size: size})
            try index.acceptStored(source, entry.offset, size)
        }

        try index.interrupt(false)
        if not index.finish()
        {
            fail UnsupportedFormatError{"AVI video stream holds no picture that can be decoded on its own after a start code"}
        }

        index.placeInSlots()
        .slots  = frames.count
        .source = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try index.openStream(ref .video)
    }

    // Returns the slot in which picture `rank` appears, or the end of the last one.
    mtd const slotOf(rank: u64)->u64 => rank < .video.frameCount() ? cast(u64, .video.presentationTimeAtRank(rank)) : .slots
}
