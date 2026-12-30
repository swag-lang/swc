//! Format: IVF, the elementary container of the WebM and AV1 reference tools.
//! Supported: VP8, VP9 and AV1 pictures, undisplayed reference pictures, timestamps, seeking, and a frame cut short at the end of the file.
//! Not supported: Sound, which the format cannot carry, and pictures of other codecs.
//! Role: This file indexes the frames and feeds the decoder of the stated codec.
//
#global #[Swag.StrictSafety]
#global namespace Ivf
#global internal

using Core, Core.Errors, Pixel

private const Signature = 0x4649_4B44_u32     // `DKIF`
private const CodecVp8  = 0x3038_5056_u32     // `VP80`
private const CodecVp9  = 0x3039_5056_u32     // `VP90`
private const CodecAv1  = 0x3130_5641_u32     // `AV01`

private const HeaderSize      = 32_u64
private const FrameHeaderSize = 12_u64
private const MaxFrameSize    = 256 * 1024 * 1024_u64

// Largest magnitude of a timestamp. The sums and differences of two of them stay in range.
private const MaxTimestamp = 1_s64 << 61

#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    video:    PictureStream
    rate:     FrameRate     // Frames a second when the timestamps count frames.
    timeBase: f64           // Seconds of one timestamp unit.
    origin:   s64           // Timestamp of the first displayed picture.
    end:      s64           // Where the last displayed picture ends.
}

impl Decoder
{
    // Indexes every frame. A last frame that the file cuts short is left out.
    private mtd indexFrames(source: *ByteSource, first: u64, kind: PictureKind, index: *PacketIndex) fail
    {
        var position = first
        while position + FrameHeaderSize <= source.size()
        {
            try source.seek(position)
            let size = cast(u64, try source.readLittleEndian!{u32}())
            let time = try source.readLittleEndian!{s64}()
            position += FrameHeaderSize
            if size > source.size() - position
            {
                break
            }

            if size > MaxFrameSize
            {
                fail UnsupportedFormatError{"IVF frame exceeds the size limit"}
            }

            if time < -MaxTimestamp or time > MaxTimestamp
            {
                fail InvalidFormatError{"IVF timestamp is out of range"}
            }

            // An encoder that drops a picture can write an empty frame.
            if not size
            {
                continue
            }

            let data = try source.peek(size)
            try index.add(kind, data[until size], SampleEntry{offset: position, size: size, presentationTime: time})
            position += size
        }

        index.finish()
        if index.frames.isEmpty()
        {
            fail InvalidFormatError{"IVF stream has no displayed picture"}
        }
    }
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"IVF - VP8, VP9 and AV1 video", ".ivf"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
        where ends me
        where me apart from source
        where ends source.window
        where source.window apart from me
        where waits
    {
        if source.size() < HeaderSize or (try source.readLittleEndian!{u32}()) != Signature
        {
            fail InvalidFormatError{"stream has no IVF header"}
        }

        discard try source.readLittleEndian!{u16}()
        let headerSize  = cast(u64, try source.readLittleEndian!{u16}())
        let codec       = try source.readLittleEndian!{u32}()
        let width       = cast(s32, try source.readLittleEndian!{u16}())
        let height      = cast(s32, try source.readLittleEndian!{u16}())
        let numerator   = try source.readLittleEndian!{u32}()
        let denominator = try source.readLittleEndian!{u32}()
        if headerSize < HeaderSize or not width or not height or not numerator or not denominator
        {
            fail InvalidFormatError{"IVF header is malformed"}
        }

        var kind: PictureKind
        var name: string
        switch codec
        {
        case CodecVp8:
            kind = PictureKind.Vp8
            name = "VP8"

        case CodecVp9:
            kind = PictureKind.Vp9
            name = "VP9"

        case CodecAv1:
            kind = PictureKind.Av1
            name = "AV1"

        default:
            fail UnsupportedFormatError{"video decoder does not support the codec of this IVF stream"}
        }

        var index: PacketIndex
        try .indexFrames(source, headerSize, kind, ref index)
        try .video.open(kind, [], index.frames.toSlice(), [], width, height, index.undisplayed.toSlice())
        let frames = ref index.frames

        .timeBase = cast(f64, denominator) / cast(f64, numerator)
        .origin   = frames[0].presentationTime
        let last = frames.back().presentationTime
        let step = frames.count > 1 ? Math.max((last - .origin) / cast(s64, frames.count - 1), 1) : 1
        .end = last - .origin + step

        // The timestamps count units of the time base, and most writers count one a frame.
        .rate = try FrameRate.create(numerator, denominator)
        if step > 1
        {
            let divisor = cast(u64, denominator) * cast(u64, step)
            .rate = divisor <= Swag.U32.Max ? try FrameRate.create(numerator, cast(u32, divisor)) : .rate
        }

        return {
            width: width,
            height: height,
            codecName: name,
            frameRate: .rate,
            frameCount: .video.frameCount()}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .video.frameCount()
        {
            fail BadParameterError{"IVF frame index exceeds the frame count"}
        }

        .video.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .video.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .video.syncRankAt(index)
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => bytes.count >= 4 and Slice.equals(bytes[until 4], "DKIF")
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .video.decodeNextPlanes(source, target)
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .video.decodeNextDeep(source, target)
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64
    {
        let ticks = index < .video.frameCount() ? .video.presentationTimeAtRank(index) - .origin : .end
        return cast(f64, ticks) * .timeBase
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        var low  = 0_u64
        var high = .video.frameCount()
        if seconds >= cast(f64, .end) * .timeBase
        {
            return high
        }

        while low < high
        {
            let middle = low + (high - low) / 2
            if .ITimedDecoder.frameTimestamp(middle) <= seconds
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : 0
    }
}
