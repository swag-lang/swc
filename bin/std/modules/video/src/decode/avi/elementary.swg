//! Format: Start-code-delimited pictures inside an Audio Video Interleave file.
//! Supported: H.264/AVC, H.265/HEVC, MPEG-1 and MPEG-2 pictures, pictures shown out of the order they are stored in, and slots without a picture.
//! Not supported: H.264 and H.265 units that state their length in place of a start code.
//! Role: This file reads the chunks of the picture stream as one elementary stream, and gives each picture its slot on screen.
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

// The pictures of a stream whose codec marks its units with start codes.
//
// A chunk normally holds one picture. Nothing here relies on it: the chunks are read one after
// the other as the stream the encoder made, and the pictures are found by their content.
#[Swag.NoCopy]
struct ElementaryTrack
{
    kind:   PictureKind             // `Avc`, `Hevc` or `Mpeg2`.
    layout: MpegPs.StreamLayout     // Where the bytes of the stream lie in the file.
    source: ByteSource              // The stream, on its own.
    video:  PictureStream
    slots:  u64     // Slots of the declared rate, with or without a picture.
}

impl ElementaryTrack
{
    // Returns the kind of picture stream that four characters name, if it is one read here.
    func kindOf(code: u32)->{ isKnown: bool, kind: PictureKind }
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

        return {Slice.contains(Mpeg2FourCcs, upper), PictureKind.Mpeg2}
    }

    // Finds the pictures in the chunks `frames` lists, one for each slot.
    //
    // This track must stay where it is from then on.
    mtd open(source: *ByteSource, frames: [..] const FrameEntry) fail
    {
        switch .kind
        {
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
            try source.seek(entry.offset)
            var left = size
            while left
            {
                let bytes = try source.peek(1)
                let count = Math.min(left, bytes.count)
                try index.accept(bytes[until count])
                try source.skip(count)
                left -= count
            }
        }

        try index.interrupt(false)
        if index.frames.isEmpty()
        {
            fail UnsupportedFormatError{"AVI video stream holds no picture that can be decoded on its own after a start code"}
        }

        index.placeInSlots()
        .slots  = frames.count
        .source = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try parser.openStream(ref .video, #move index.frames)
    }

    // Returns the slot in which picture `rank` appears, or the end of the last one.
    mtd const slotOf(rank: u64)->u64 => rank < .video.frameCount() ? cast(u64, .video.presentationTimeAtRank(rank)) : .slots
}
