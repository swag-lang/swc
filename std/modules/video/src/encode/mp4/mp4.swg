//! Format: ISO Base Media File Format (MP4/M4V/MOV) encoder component.
//! Supported: Motion JPEG video with 64-bit media data and classic sample tables.
//! Not supported: H.264 encoding, audio tracks, fragmented/encrypted media, edit lists, and metadata beyond the emitted core boxes.
//! Role: This file owns box emission, sample tables, timestamps, and top-level encoding.
//
#global namespace Mp4
#global #[Swag.StrictSafety]

using Core, Core.Errors, Pixel, Audio.Mp4

const MovieHeaderId            = fourCc('m'_u32, 'v'_u32, 'h'_u32, 'd'_u32)
const VideoMediaHeaderId       = fourCc('v'_u32, 'm'_u32, 'h'_u32, 'd'_u32)
const DataInfoId               = fourCc('d'_u32, 'i'_u32, 'n'_u32, 'f'_u32)
const DataReferenceId          = fourCc('d'_u32, 'r'_u32, 'e'_u32, 'f'_u32)
const DataEntryUrlId           = fourCc('u'_u32, 'r'_u32, 'l'_u32, ' '_u32)
const IsomBrandId              = fourCc('i'_u32, 's'_u32, 'o'_u32, 'm'_u32)
const Iso2BrandId              = fourCc('i'_u32, 's'_u32, 'o'_u32, '2'_u32)
const Mp41BrandId              = fourCc('m'_u32, 'p'_u32, '4'_u32, '1'_u32)
const EncodePixelAspectRatioId = fourCc('p'_u32, 'a'_u32, 's'_u32, 'p'_u32)

private const MaxFrameSide = 65_535_s32
internal const UndLanguage = 0x55C4_u16

// One sample recorded while its payload is streamed into `mdat`.
private struct EncodedFrame
{
    offset: u64
    size:   u32
}

// Appends one byte.
internal func writeU8(sink: *ByteSink, value: u8) fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream => try sink.writeByte(value)

// Appends a big-endian 16-bit integer.
internal func writeU16(sink: *ByteSink, value: u16) fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream => try sink.writeBigEndian(value)

// Appends a big-endian 32-bit integer.
internal func writeU32(sink: *ByteSink, value: u32) fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream => try sink.writeBigEndian(value)

// Appends a big-endian 64-bit integer.
internal func writeU64(sink: *ByteSink, value: u64) fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream => try sink.writeBigEndian(value)

// Rewrites a big-endian 32-bit integer.
internal func patchU32(sink: *ByteSink, offset: u64, value: u32) fail
    where ends sink.buffer
    where ends sink.stream
{
    var bytes: [#sizeof(u32)] u8
    Math.writeBigEndian(bytes, 0, value)
    try sink.patch(offset, bytes)
}

// Rewrites a big-endian 64-bit integer.
internal func patchU64(sink: *ByteSink, offset: u64, value: u64) fail
    where ends sink.buffer
    where ends sink.stream
{
    var bytes: [#sizeof(u64)] u8
    Math.writeBigEndian(bytes, 0, value)
    try sink.patch(offset, bytes)
}

// Starts a compact box and returns its stream offset.
#[Swag.Propagate]
internal func beginBox(sink: *ByteSink, kind: u32)->u64 fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream
{
    let start = sink.position()
    writeU32(sink, 0)
    writeU32(sink, kind)
    return start
}

// Finishes a compact box by patching its size.
internal func endBox(sink: *ByteSink, start: u64) fail
    where ends sink.buffer
    where ends sink.stream
{
    let size = sink.position() - start
    if size > Swag.U32.Max
    {
        fail UnsupportedFormatError{"MP4 metadata box exceeds the four gigabytes its compact size can describe"}
    }

    try patchU32(sink, start, cast(u32, size))
}

// Writes the version and 24-bit flags of a full box.
#[Swag.Propagate]
internal func writeFullBox(sink: *ByteSink, version: u8, flags: u32) fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream
{
    writeU8(sink, version)
    writeU8(sink, cast(u8, ((flags >> 16) & 0xFF)))
    writeU8(sink, cast(u8, ((flags >> 8) & 0xFF)))
    writeU8(sink, cast(u8, (flags & 0xFF)))
}

// Writes the identity transform used by movie and track headers.
internal func writeIdentityMatrix(sink: *ByteSink) fail
    where ends sink.buffer
    where ends sink.pending
    where ends sink.stream
{
    const Matrix: [9] u32 = [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000]
    for value in Matrix
    {
        try writeU32(sink, value)
    }
}

// Writes MP4 files whose samples are independently encoded JPEG images.
//
// Frames are appended directly to one extended-size `mdat` box. The encoder retains only their
// offsets and sizes, then writes the movie and sample tables after the last frame and patches the
// media-data size. [[Mp4.EncodeOptions]] selects the JPEG quality and chroma sampling.
struct Encoder
{
    internal
    {
        info:          StreamInfo
        options:       EncodeOptions
        frames:        Array!{EncodedFrame}
        mediaData:     u64
        mediaDataSize: u64
    }
}

impl IEncoder for Encoder
{
    mtd impl format()->StreamFormat => {"MP4 - ISO Base Media File Format", ".mp4;.m4v;.mov"}

    mtd impl begin(sink: *ByteSink, info: StreamInfo, options: maybe any) fail
        where ends me
        where me apart from sink, options
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me, options
    {
        if info.width > MaxFrameSide or info.height > MaxFrameSide
        {
            fail UnsupportedFormatError{"MP4 frame dimensions exceed what the visual sample entry can describe"}
        }

        .info.width     = info.width
        .info.height    = info.height
        .info.frameRate = info.frameRate
        if options.buffer != null
        {
            Swag.assert(Swag.kindOf(options) == EncodeOptions)
            .options = assume cast(EncodeOptions, options)
        }

        if (.options.pixelAspectWidth == 0) != (.options.pixelAspectHeight == 0)
        {
            fail BadParameterError{"MP4 pixel aspect ratio needs both numerator and denominator"}
        }

        if .options.chroma != .Yuv444 and .options.chroma != .Yuv422 and .options.chroma != .Yuv420
        {
            fail BadParameterError{"MP4 Motion JPEG chroma sampling accepts 4:4:4, 4:2:2, and 4:2:0"}
        }

        try .writeFileType(sink)
        .mediaData = sink.position()
        try writeU32(sink, 1)
        try writeU32(sink, MediaDataId)
        .mediaDataSize = sink.position()
        try writeU64(sink, 0)
    }

    mtd impl addFrame(sink: *ByteSink, image: Image) fail
        where ends me
        where me apart from sink, image
        where lends me
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me, image
        where lends sink
        where waits
    {
        if .frames.count >= Swag.U32.Max
        {
            fail UnsupportedFormatError{"MP4 stream exceeds the frame count its sample tables can describe"}
        }

        let frameOptions = Jpg.EncodeOptions{quality: .options.quality, chroma: .options.chroma}
        var encoded      = try image.encode(JpegName, frameOptions)
        encoded.makeLinear()
        let payload = unwrap encoded.toSlice()
        if payload.count > Swag.U32.Max
        {
            fail UnsupportedFormatError{"MP4 JPEG sample exceeds the four gigabytes its sample table can describe"}
        }

        .frames.add(EncodedFrame{sink.position(), cast(u32, payload.count)})
        try sink.write(payload)
    }

    #[Swag.Propagate]
    mtd impl end(sink: *ByteSink) fail
        where ends me
        where me apart from sink
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me
    {
        if .frames.isEmpty()
        {
            fail BadParameterError{"MP4 stream needs at least one frame"}
        }

        patchU64(sink, .mediaDataSize, sink.position() - .mediaData)
        .writeMovie(sink)
    }
}

private impl Encoder
{
    mtd const duration()->u64 fail
    {
        let delta = cast(u64, .info.frameRate.denominator())
        if .frames.count > Swag.U64.Max / delta
        {
            fail UnsupportedFormatError{"MP4 stream duration exceeds the 64-bit media timeline"}
        }

        return .frames.count * delta
    }

    #[Swag.Propagate]
    mtd const writeFileType(sink: *ByteSink) fail
    {
        let box = beginBox(sink, FileTypeId)
        writeU32(sink, IsomBrandId)
        writeU32(sink, 0x0000_0200)
        writeU32(sink, IsomBrandId)
        writeU32(sink, Iso2BrandId)
        writeU32(sink, Mp41BrandId)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeMovie(sink: *ByteSink) fail
    {
        let box = beginBox(sink, MovieId)
        .writeMovieHeader(sink)
        .writeTrack(sink)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeMovieHeader(sink: *ByteSink) fail
    {
        let box = beginBox(sink, MovieHeaderId)
        writeFullBox(sink, 1, 0)
        writeU64(sink, 0)
        writeU64(sink, 0)
        writeU32(sink, .info.frameRate.numerator())
        writeU64(sink, .duration())
        writeU32(sink, 0x0001_0000)
        writeU16(sink, 0x0100)
        writeU16(sink, 0)
        writeU32(sink, 0)
        writeU32(sink, 0)
        writeIdentityMatrix(sink)
        for _ in 6
        {
            writeU32(sink, 0)
        }

        writeU32(sink, 2)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeTrack(sink: *ByteSink) fail
    {
        let box = beginBox(sink, TrackId)
        .writeTrackHeader(sink)
        .writeMedia(sink)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeTrackHeader(sink: *ByteSink) fail
    {
        let box = beginBox(sink, TrackHeaderId)
        writeFullBox(sink, 1, 7)
        writeU64(sink, 0)
        writeU64(sink, 0)
        writeU32(sink, 1)
        writeU32(sink, 0)
        writeU64(sink, .duration())
        writeU32(sink, 0)
        writeU32(sink, 0)
        writeU16(sink, 0)
        writeU16(sink, 0)
        writeU16(sink, 0)
        writeU16(sink, 0)
        writeIdentityMatrix(sink)
        writeU32(sink, cast(u32, .info.width) << 16)
        writeU32(sink, cast(u32, .info.height) << 16)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeMedia(sink: *ByteSink) fail
    {
        let box = beginBox(sink, MediaId)
        .writeMediaHeader(sink)
        .writeHandler(sink)
        .writeMediaInfo(sink)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeMediaHeader(sink: *ByteSink) fail
    {
        let box = beginBox(sink, MediaHeaderId)
        writeFullBox(sink, 1, 0)
        writeU64(sink, 0)
        writeU64(sink, 0)
        writeU32(sink, .info.frameRate.numerator())
        writeU64(sink, .duration())
        writeU16(sink, UndLanguage)
        writeU16(sink, 0)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeHandler(sink: *ByteSink) fail
    {
        let box = beginBox(sink, HandlerId)
        writeFullBox(sink, 0, 0)
        writeU32(sink, 0)
        writeU32(sink, VideoHandlerId)
        writeU32(sink, 0)
        writeU32(sink, 0)
        writeU32(sink, 0)
        sink.writeText("Swag Motion JPEG\x00")
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeMediaInfo(sink: *ByteSink) fail
    {
        let box = beginBox(sink, MediaInfoId)
        .writeVideoMediaHeader(sink)
        .writeDataInfo(sink)
        .writeSampleTable(sink)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeVideoMediaHeader(sink: *ByteSink) fail
    {
        let box = beginBox(sink, VideoMediaHeaderId)
        writeFullBox(sink, 0, 1)
        writeU16(sink, 0)
        writeU16(sink, 0)
        writeU16(sink, 0)
        writeU16(sink, 0)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeDataInfo(sink: *ByteSink) fail
    {
        let dinf = beginBox(sink, DataInfoId)
        let dref = beginBox(sink, DataReferenceId)
        writeFullBox(sink, 0, 0)
        writeU32(sink, 1)
        let url = beginBox(sink, DataEntryUrlId)
        writeFullBox(sink, 0, 1)
        endBox(sink, url)
        endBox(sink, dref)
        endBox(sink, dinf)
    }

    #[Swag.Propagate]
    mtd const writeSampleTable(sink: *ByteSink) fail
    {
        let box = beginBox(sink, SampleTableId)
        .writeSampleDescription(sink)
        .writeTimeToSample(sink)
        .writeSampleToChunk(sink)
        .writeSampleSizes(sink)
        .writeChunkOffsets(sink)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeSampleDescription(sink: *ByteSink) fail
    {
        let stsd = beginBox(sink, SampleDescriptionId)
        writeFullBox(sink, 0, 0)
        writeU32(sink, 1)

        let entry = beginBox(sink, Mpeg4VisualId)
        writeU32(sink, 0)
        writeU16(sink, 0)
        writeU16(sink, 1)
        writeU16(sink, 0)
        writeU16(sink, 0)
        writeU32(sink, 0)
        writeU32(sink, 0)
        writeU32(sink, 0)
        writeU16(sink, cast(u16, .info.width))
        writeU16(sink, cast(u16, .info.height))
        writeU32(sink, 72 << 16)
        writeU32(sink, 72 << 16)
        writeU32(sink, 0)
        writeU16(sink, 1)

        const Compressor = "Swag Motion JPEG"
        writeU8(sink, cast(u8, Compressor.count))
        sink.writeText(Compressor)
        for _ in 31 - Compressor.count
        {
            writeU8(sink, 0)
        }

        writeU16(sink, 24)
        writeU16(sink, 0xFFFF)
        .writeElementaryStreamDescriptor(sink)
        if .options.pixelAspectWidth
        {
            .writePixelAspectRatio(sink)
        }

        endBox(sink, entry)
        endBox(sink, stsd)
    }

    // Writes the optional sample aspect ratio without changing coded or display dimensions.
    #[Swag.Propagate]
    mtd const writePixelAspectRatio(sink: *ByteSink) fail
    {
        let box = beginBox(sink, EncodePixelAspectRatioId)
        writeU32(sink, .options.pixelAspectWidth)
        writeU32(sink, .options.pixelAspectHeight)
        endBox(sink, box)
    }

    // Identifies the generic `mp4v` sample entry as ISO/IEC 10918-1 JPEG.
    #[Swag.Propagate]
    mtd const writeElementaryStreamDescriptor(sink: *ByteSink) fail
    {
        let box = beginBox(sink, ElementaryStreamId)
        writeFullBox(sink, 0, 0)

        writeU8(sink, 3)
        writeU8(sink, 21)
        writeU16(sink, 1)
        writeU8(sink, 0)

        writeU8(sink, 4)
        writeU8(sink, 13)
        writeU8(sink, JpegObjectType)
        writeU8(sink, 0x11)
        writeU8(sink, 0)
        writeU8(sink, 0)
        writeU8(sink, 0)
        writeU32(sink, 0)
        writeU32(sink, 0)

        writeU8(sink, 6)
        writeU8(sink, 1)
        writeU8(sink, 2)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeTimeToSample(sink: *ByteSink) fail
    {
        let box = beginBox(sink, TimeToSampleId)
        writeFullBox(sink, 0, 0)
        writeU32(sink, 1)
        writeU32(sink, cast(u32, .frames.count))
        writeU32(sink, .info.frameRate.denominator())
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeSampleToChunk(sink: *ByteSink) fail
    {
        let box = beginBox(sink, SampleToChunkId)
        writeFullBox(sink, 0, 0)
        writeU32(sink, 1)
        writeU32(sink, 1)
        writeU32(sink, 1)
        writeU32(sink, 1)
        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeSampleSizes(sink: *ByteSink) fail
    {
        let box = beginBox(sink, SampleSizeId)
        writeFullBox(sink, 0, 0)
        writeU32(sink, 0)
        writeU32(sink, cast(u32, .frames.count))
        for frame in .frames
        {
            writeU32(sink, frame.size)
        }

        endBox(sink, box)
    }

    #[Swag.Propagate]
    mtd const writeChunkOffsets(sink: *ByteSink) fail
    {
        let box = beginBox(sink, ChunkOffset64Id)
        writeFullBox(sink, 0, 0)
        writeU32(sink, cast(u32, .frames.count))
        for frame in .frames
        {
            writeU64(sink, frame.offset)
        }

        endBox(sink, box)
    }
}
