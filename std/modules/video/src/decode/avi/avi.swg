//! Format: Audio Video Interleave (AVI/RIFF) decoder component.
//! Supported: Motion JPEG, MPEG-4 Part 2, start-code-delimited H.264, H.265, MPEG-1 and MPEG-2, VP8, VP9, AV1, VC-1, 16-bit RGB555 under BI_RGB or BI_BITFIELDS, and
//! 16-bit RGB565 under BI_BITFIELDS. Also reads 24-/32-bit RGB video, PCM, G.711, ADPCM, AAC, AC-3, DTS,
//! and MPEG Layer II and III audio, plus classic idx1 and OpenDML indexes across RIFF AVIX continuations.
//! Not supported: RGB BI_BITFIELDS masks other than RGB555 and RGB565, or other video codecs.
//! Role: This file owns RIFF chunks, stream indexes, frame/audio packet lookup, and top-level decode.
//
#global namespace Avi

using Core, Core.Errors, Pixel, Audio

// Builds the 32-bit value a RIFF file stores for a four-character identifier.
//
// Identifiers are compared as little-endian words rather than as text, so walking a container
// costs one integer comparison per chunk.
#[Swag.ConstExpr]
func fourCc(a, b, c, d: u32) => a | (b << 8) | (c << 16) | (d << 24)

// Identifiers of the container itself.
const RiffId         = fourCc('R'_u32, 'I'_u32, 'F'_u32, 'F'_u32)
const AviId          = fourCc('A'_u32, 'V'_u32, 'I'_u32, ' '_u32)
const ListId         = fourCc('L'_u32, 'I'_u32, 'S'_u32, 'T'_u32)
const HeaderListId   = fourCc('h'_u32, 'd'_u32, 'r'_u32, 'l'_u32)
const StreamListId   = fourCc('s'_u32, 't'_u32, 'r'_u32, 'l'_u32)
const FrameListId    = fourCc('m'_u32, 'o'_u32, 'v'_u32, 'i'_u32)
const MainHeaderId   = fourCc('a'_u32, 'v'_u32, 'i'_u32, 'h'_u32)
const StreamHeaderId = fourCc('s'_u32, 't'_u32, 'r'_u32, 'h'_u32)
const StreamFormatId = fourCc('s'_u32, 't'_u32, 'r'_u32, 'f'_u32)
const IndexId        = fourCc('i'_u32, 'd'_u32, 'x'_u32, '1'_u32)
const VideoStreamId  = fourCc('v'_u32, 'i'_u32, 'd'_u32, 's'_u32)
const AudioStreamId  = fourCc('a'_u32, 'u'_u32, 'd'_u32, 's'_u32)

const AvixId          = fourCc('A'_u32, 'V'_u32, 'I'_u32, 'X'_u32)
const OpenDmlListId   = fourCc('o'_u32, 'd'_u32, 'm'_u32, 'l'_u32)
const OpenDmlHeaderId = fourCc('d'_u32, 'm'_u32, 'l'_u32, 'h'_u32)
const OpenDmlIndexId  = fourCc('i'_u32, 'n'_u32, 'd'_u32, 'x'_u32)
const IndexOfIndexes  = 0_u8
const IndexOfChunks   = 1_u8
private const OpenDmlNonKeyFlag = 0x8000_0000_u32

// Identifier of the list an OpenDML file groups its frames into.
private const RecordListId = fourCc('r'_u32, 'e'_u32, 'c'_u32, ' '_u32)

// Codec identifiers whose frames are complete JPEG images.
//
// The four spellings all mean Motion JPEG; which one a file carries says who wrote it, not what
// its frames contain. The first one is what an encoded stream declares.
const MotionJpegIds: [4] u32 = [
    fourCc('M'_u32, 'J'_u32, 'P'_u32, 'G'_u32),
    fourCc('m'_u32, 'j'_u32, 'p'_u32, 'g'_u32),
    fourCc('J'_u32, 'P'_u32, 'E'_u32, 'G'_u32),
    fourCc('j'_u32, 'p'_u32, 'e'_u32, 'g'_u32)]

// Codec identifiers whose frames are uncompressed bitmap rows.
//
// `BI_RGB` and `BI_BITFIELDS` are the bitmap header values; the three tags are spellings other
// writers use when they want the field to read as a name.
private const UncompressedIds: [5] u32 = [
    cast(u32, Bmp.BI_RGB),
    cast(u32, Bmp.BI_BITFIELDS),
    fourCc('D'_u32, 'I'_u32, 'B'_u32, ' '_u32),
    fourCc('R'_u32, 'A'_u32, 'W'_u32, ' '_u32),
    fourCc('R'_u32, 'G'_u32, 'B'_u32, ' '_u32)]

// Identifier and size of a chunk header, and of one entry of the index.
const FourCcSize      = 4_u64
const ChunkHeaderSize = 8_u64
const IndexEntrySize  = 16_u64

// Extension the frames are handed to the image codecs under.
//
// A Motion JPEG frame is a complete JPEG image, so the picture codec is the Pixel one, selected
// the way every other caller selects it.

const JpegName = ".jpg"

// Highest stream ordinal a frame chunk identifier can name, since it spells it with two digits.
private const MaxStreamIndex = 99_u32

// Frame index meaning that the decoder sits nowhere in particular.
//
// A read that fails part way through a frame leaves the position meaningless, so it is what the
// decoder holds until a seek reestablishes where it is.
private const NoFrameIndex = Swag.U64.Max

// Layout of the `avih` chunk, which describes the file rather than one of its streams.
#[Swag.Pack(1)]
struct MainHeader
{
    microSecPerFrame:    u32     // Nominal frame duration, in microseconds.
    maxBytesPerSec:      u32     // Average data rate of the whole file.
    paddingGranularity:  u32     // Alignment the writer padded chunks to, or zero.
    flags:               u32     // Container flags, such as `MainHasIndex`.
    totalFrames:         u32     // Number of frames in the first stream.
    initialFrames:       u32     // Frames of lead-in before the interleaved streams start.
    streams:             u32     // Number of streams the file declares.
    suggestedBufferSize: u32     // Size of the largest chunk, in bytes.
    width:               u32     // Frame width, in pixels.
    height:              u32     // Frame height, in pixels.
    reserved:            [4] u32
}

#assert(#sizeof(MainHeader) == 56)

// Layout of a `strh` chunk, which describes one stream of the file.
#[Swag.Pack(1)]
struct StreamHeader
{
    kind:                u32     // What the stream carries, `vids` for a picture stream.
    handler:             u32     // Codec identifier suggested by the writer.
    flags:               u32
    priority:            u16
    language:            u16
    initialFrames:       u32
    scale:               u32     // Denominator of the stream rate.
    rate:                u32     // Numerator of the stream rate, in `scale` units per second.
    start:               u32
    length:              u32     // Number of samples, which is the number of frames here.
    suggestedBufferSize: u32     // Size of the largest chunk of this stream, in bytes.
    quality:             u32
    sampleSize:          u32     // Fixed sample size, or zero when samples vary in length.
    frameLeft:           s16
    frameTop:            s16
    frameRight:          s16
    frameBottom:         s16
}

#assert(#sizeof(StreamHeader) == 56)

// Layout of the base WAVE format structure carried by an audio `strf` chunk.
#[Swag.Pack(1)]
private struct AudioFormat
{
    formatTag:     u16
    channels:      u16
    sampleRate:    u32
    averageBytes:  u32
    blockAlign:    u16
    bitsPerSample: u16
}

#assert(#sizeof(AudioFormat) == 16)

// One chunk header: what it identifies, where its payload lies, and where the next one starts.
private struct Chunk
{
    id:   u32
    size: u64
    data: u64
    next: u64
}

// The range of chunk headers and payloads in one `movi` list.
private struct MovieList
{
    start, end: u64
}

// Standard indexes and superindexes both start with these 24 bytes.
#[Swag.Pack(1)]
struct OpenDmlIndexHeader
{
    entryWords: u16
    subtype:    u8
    kind:       u8
    count:      u32
    chunkId:    u32
    base:       u64
    reserved:   u32
}

#assert(#sizeof(OpenDmlIndexHeader) == 24)

#[Swag.Pack(1)]
struct OpenDmlIndexReference
{
    offset:   u64
    size:     u32
    duration: u32
}

#assert(#sizeof(OpenDmlIndexReference) == 16)

// Indexed movie chunks advance in file order across the RIFF continuations.
private struct OpenDmlIndexCursor
{
    movie: u64
    next:  u64
}

// One video slot and the payload used to decode it.
internal struct FrameEntry
{
    offset: u64      // Offset of the payload in the stream, in bytes.
    size:   u32      // RIFF chunk length; zero when a coded slot repeats or starts with no picture.
    isSync: bool     // Whether the frame starts a decode that depends on nothing before it.
}

#assert(#sizeof(FrameEntry) == 16)

// One on-disk record of the idx1 table. RIFF only aligns chunks to two bytes.
#[Swag.Pack(1)]
struct IndexRecord
{
    id:     u32
    flags:  u32
    offset: u32
    size:   u32
}

#assert(#sizeof(IndexRecord) == IndexEntrySize)

// Index flag a frame carries when it depends on nothing before it.
const IndexKeyFrameFlag = 0x0000_0010_u32

// One playable audio stream found in the AVI header.
private struct AudioTrack
{
    format:       AudioFormat     // With the tag that an extensible description stands for.
    speakerMask:  u32
    config:       Array!{u8}     // What follows the format.
    startSeconds: f64
    streamIndex:  u32
}

// The chunks of a playable audio stream, in the order of the file.
#[Swag.NoCopy]
struct StoredSound
{
    layout:     MpegPs.StreamLayout
    marks:      SoundMarks
    sound:      TimedSound
    frameBytes: u32     // Size of an uncompressed sample frame, or zero for a coded sound.
    start:      f64
}

impl StoredSound
{
    // Takes the next chunk of the stream, whose time only the first one states.
    mtd add(chunk: Chunk)
        where ends .layout.extents
        where ends .layout.marks
        where ends .marks.marks
    {
        if chunk.size
        {
            .marks.marks.add({.layout.count, chunk.size, .start, .marks.marks.isEmpty()})
            .layout.append({offset: chunk.data, size: chunk.size})
        }
    }

    // Moves the chunks of uncompressed sound to whole sample frames, which some writers cut.
    private mtd closeMarks()
    {
        let frameBytes = cast(u64, .frameBytes)
        if not frameBytes
        {
            return
        }

        let total = .layout.count / frameBytes * frameBytes
        for ref mark in .marks.marks
        {
            let end = Math.min((mark.offset + mark.size + frameBytes - 1) / frameBytes * frameBytes, total)
            mark.offset = Math.min((mark.offset + frameBytes - 1) / frameBytes * frameBytes, end)
            mark.size   = end - mark.offset
        }
    }
}

// What walking the container found, before it is turned into a stream description.
private struct Layout
{
    main:              MainHeader             // Contents of the `avih` chunk.
    stream:            StreamHeader           // Stream header of the first video stream.
    format:            Bmp.Header             // Bitmap header describing the frames of that stream.
    isRgb555Bitfields: bool                   // Whether its explicit masks describe RGB555 pixels.
    isRgb565:          bool                   // Whether its explicit masks describe RGB565 pixels.
    movieLists:        Array!{MovieList}      // Every `movi` list in file order.
    openDmlIndex:      Chunk                  // The video stream's `indx` chunk, if any.
    openDmlFrameCount: u32                    // Total video frames in the OpenDML header.
    indexStart:        u64                    // Offset of the `idx1` payload, or zero when the file has none.
    indexSize:         u64                    // Length of the `idx1` payload, in bytes.
    streamIndex:       u32                    // Ordinal of the video stream among the streams of the file.
    audioTracks:       Array!{AudioTrack}     // Playable sound streams, in declaration order.
    setup:             Array!{u8}             // What follows that bitmap header, for VC-1.
    hasMain:           bool
    hasStream:         bool
}

// Returns the identifier a frame chunk of stream `index` carries.
//
// The first two characters spell the stream ordinal and the last two say what the chunk holds:
// `db` for uncompressed bits and `dc` for compressed ones. Writers disagree on which one an
// uncompressed stream deserves, so a decoder accepts both.
#[Swag.ConstExpr]
func frameChunkId(index: u32, a, b: u32)->u32 => fourCc('0'_u32 + index / 10, '0'_u32 + index % 10, a, b)

// Reads one chunk header and reports where its payload and its successor start.
private func readChunk(source: *ByteSource, end: u64)->Chunk fail
{
    if source.position() > end or ChunkHeaderSize > end - source.position()
    {
        fail InvalidFormatError{"AVI chunk header runs past the end of its list"}
    }

    let header = try source.readNative!{#type [2] u32}()
    var result: #returntype
    result.id   = Math.littleEndianToNative(header[0])
    result.size = cast(u64, Math.littleEndianToNative(header[1]))
    result.data = source.position()
    if result.data > end or result.size > end - result.data
    {
        fail InvalidFormatError{"AVI chunk runs past the end of the stream"}
    }

    // RIFF pads an odd payload with one byte that belongs to neither chunk.
    let payloadEnd = result.data + result.size
    result.next = payloadEnd + (payloadEnd < end ? result.size & 1 : 0)
    return result
}

// Reads the chunk that a stream cut short ends in. A frame list is bounded to the chunks it holds
// complete; any other chunk comes back without a list.
//
// Leaves the stream where it was.
private func readCutChunk(source: *ByteSource)->struct { isCut: bool, list: MovieList } fail
{
    let start = source.position()
    defer catch source.seek(start) {}
    let id   = try source.readLittleEndian!{u32}()
    let size = cast(u64, try source.readLittleEndian!{u32}())
    let data = source.position()
    if size <= source.size() - data
    {
        return {false, {}}
    }

    if id != ListId or
       source.size() - data < FourCcSize or
       (try source.readLittleEndian!{u32}()) != FrameListId
    {
        return {true, {}}
    }

    var result = MovieList{data + FourCcSize, data + FourCcSize}
    while ChunkHeaderSize <= source.size() - result.end
    {
        try source.seek(result.end + FourCcSize)
        let length = cast(u64, try source.readLittleEndian!{u32}())
        let next   = result.end + ChunkHeaderSize + length + (length & 1)
        if next > source.size()
        {
            break
        }

        result.end = next
    }

    return {true, result}
}

// Returns `id` as the four characters a file stores, for an error message.
//
// A byte that is not printable becomes a question mark: the identifier of a stream this decoder
// refuses is exactly the field most likely to hold something that is not text at all.
private func describeId(id: u32)->String
{
    var result: #returntype
    for shift in 4
    {
        let value = cast(u8, ((id >> cast(u32, (shift * 8))) & 0xFF))
        result.append(value >= 0x20 and value < 0x7F ? cast(rune, value) : '?'_rune)
    }

    return result
}

private impl Layout
{
    // Collects the movie lists of the initial AVI RIFF and any OpenDML AVIX continuations.
    mtd parse(source: *ByteSource) fail
    {
        let tag = try source.readLittleEndian!{u32}()
        if tag != RiffId
        {
            fail InvalidFormatError{"AVI stream is not a RIFF file"}
        }

        // An interrupted classic capture can leave the RIFF length unset or overstated.
        let fileEnd  = source.size()
        let declared = cast(u64, (try source.readLittleEndian!{u32}()))
        let end      = declared < FourCcSize ? fileEnd : Math.min(fileEnd, source.position() + declared)
        let form     = try source.readLittleEndian!{u32}()
        if form != AviId
        {
            fail InvalidFormatError{"RIFF stream does not hold an AVI file"}
        }

        // The file bounds a chunk in the first RIFF because classic writers sometimes leave
        // the form length a few bytes short even though the final chunk is complete.
        try .parseRiff(source, end, fileEnd, initial: true)
        let next = end + (end < fileEnd ? declared & 1 : 0)
        if source.position() > next
        {
            return
        }

        try source.seek(next)
        while source.remaining() >= ChunkHeaderSize + FourCcSize
        {
            let continuation = try source.readLittleEndian!{u32}()
            if continuation != RiffId
            {
                return
            }

            let size = cast(u64, (try source.readLittleEndian!{u32}()))
            let kind = try source.readLittleEndian!{u32}()
            if kind != AvixId
            {
                return
            }

            if size < FourCcSize or size - FourCcSize > source.remaining()
            {
                fail InvalidFormatError{"AVI continuation runs past the end of the stream"}
            }

            let segmentEnd = source.position() + (size - FourCcSize)
            try .parseRiff(source, segmentEnd, segmentEnd, initial: false)
            try source.seek(segmentEnd + (segmentEnd < fileEnd ? size & 1 : 0))
        }
    }

    // Reads top-level chunks without consuming frame data.
    mtd parseRiff(source: *ByteSource, end, chunkBound: u64, initial: bool) fail
    {
        while source.position() <= end and ChunkHeaderSize <= end - source.position()
        {
            if initial
            {
                let last = try readCutChunk(source)
                if last.isCut
                {
                    // Only the index can be missing after the frames, and the frames replace it.
                    if last.list.start
                    {
                        .movieLists.add(last.list)
                    }

                    if .movieLists.count
                    {
                        return
                    }
                }
            }

            let chunk = try readChunk(source, chunkBound)
            if initial and chunk.id == IndexId
            {
                .indexStart = chunk.data
                .indexSize  = chunk.size
            }
            else if chunk.id == ListId and chunk.size >= FourCcSize
            {
                switch try source.readLittleEndian!{u32}()
                {
                case HeaderListId where initial: try .parseHeaderList(source, chunk.data + chunk.size)
                case FrameListId: .movieLists.add(MovieList{chunk.data + FourCcSize, chunk.data + chunk.size})
                }
            }

            try source.seek(chunk.next)
        }
    }

    // Reads the `hdrl` list: the header of the file, and the streams it declares.
    mtd parseHeaderList(source: *ByteSource, end: u64) fail
    {
        var index = 0_u32
        while source.position() + ChunkHeaderSize <= end
        {
            let chunk = try readChunk(source, end)
            if chunk.id == MainHeaderId and chunk.size >= #sizeof(MainHeader)
            {
                .main    = try source.readNative!{MainHeader}()
                .hasMain = true
            }
            else if chunk.id == ListId and chunk.size >= FourCcSize
            {
                switch try source.readLittleEndian!{u32}()
                {
                case StreamListId:
                    try .parseStreamList(source, chunk.data + chunk.size, index)
                    index += 1

                case OpenDmlListId:
                    try .parseOpenDmlHeader(source, chunk.data + chunk.size)
                }
            }

            try source.seek(chunk.next)
        }
    }

    // Reads the total frame count from the OpenDML header, including continuations.
    mtd parseOpenDmlHeader(source: *ByteSource, end: u64) fail
    {
        while source.position() <= end and ChunkHeaderSize <= end - source.position()
        {
            let chunk = try readChunk(source, end)
            if chunk.id == OpenDmlHeaderId and chunk.size >= 4
            {
                .openDmlFrameCount = try source.readLittleEndian!{u32}()
            }

            try source.seek(chunk.next)
        }
    }

    // Reads one `strl` list, keeping the first video stream and every playable audio stream.
    mtd parseStreamList(source: *ByteSource, end: u64, index: u32) fail
    {
        var header:     StreamHeader
        var indexChunk: Chunk
        var hasHeader:  bool
        var hasAudio:   bool

        while source.position() + ChunkHeaderSize <= end
        {
            let chunk = try readChunk(source, end)
            if chunk.id == StreamHeaderId and chunk.size >= #sizeof(StreamHeader)
            {
                header    = try source.readNative!{StreamHeader}()
                hasHeader = true
            }
            else if chunk.id == OpenDmlIndexId
            {
                indexChunk = chunk
            }
            else if chunk.id == StreamFormatId and
                    hasHeader and
                    not .hasStream and
                    header.kind == VideoStreamId
            {
                if chunk.size < #sizeof(Bmp.Header)
                {
                    fail UnsupportedFormatError{"AVI video stream is not described by a bitmap header"}
                }

                let format = try source.readNative!{Bmp.Header}()
                if format.biCompression == Bmp.BI_BITFIELDS
                {
                    let headerSize = cast(u32, #sizeof(Bmp.Header))
                    let hasMasks   = format.biSize == headerSize or format.biSize == headerSize + 12
                    if format.biBitCount != 16 or
                       not hasMasks or
                       chunk.size < #sizeof(Bmp.Header) + 12
                    {
                        fail UnsupportedFormatError{"AVI decoder only supports BI_BITFIELDS with a 40- or 52-byte 16-bit header and three RGB555 or RGB565 masks"}
                    }

                    let redMask   = try source.readLittleEndian!{u32}()
                    let greenMask = try source.readLittleEndian!{u32}()
                    let blueMask  = try source.readLittleEndian!{u32}()
                    let isRgb555  = redMask == 0x7C00 and greenMask == 0x03E0 and blueMask == 0x001F
                    let isRgb565  = redMask == 0xF800 and greenMask == 0x07E0 and blueMask == 0x001F
                    if not isRgb555 and not isRgb565
                    {
                        fail UnsupportedFormatError{"AVI decoder only supports RGB555 or RGB565 BI_BITFIELDS masks"}
                    }

                    .isRgb555Bitfields = isRgb555
                    .isRgb565 = isRgb565
                }

                // What follows the header configures the decoder of VC-1.
                const MaxSetupBytes = 64 * 1024_u64
                if Video.isVc1FourCc(format.biCompression) and chunk.size > #sizeof(Bmp.Header)
                {
                    .setup.resize(Math.min(chunk.size - #sizeof(Bmp.Header), MaxSetupBytes))
                    try source.readExact(.setup.toSlice())
                }

                .format      = format
                .stream      = header
                .streamIndex = index
                .hasStream   = true
            }
            else if chunk.id == StreamFormatId and
                    hasHeader and
                    not hasAudio and
                    header.kind == AudioStreamId and
                    chunk.size >= #sizeof(AudioFormat)
            {
                var track = try readAudioTrack(source, chunk)
                if track.isPlayable()
                {
                    let unit = header.rate ? cast(f64, header.scale) / cast(f64, header.rate) : 0
                    track.startSeconds = cast(f64, header.start) * unit
                    track.streamIndex  = index
                    .audioTracks.add(#move track)
                    hasAudio = true
                }
            }

            try source.seek(chunk.next)
        }

        if .hasStream and .streamIndex == index
        {
            .openDmlIndex = indexChunk
        }
    }

    // Returns the exact rate of the video stream.
    //
    // The stream header states it as a ratio and is the accurate answer; the header of the file
    // rounds it to whole microseconds, and is what a file without a stream rate leaves.
    mtd const frameRate()->FrameRate fail
    {
        if .stream.scale and .stream.rate
        {
            return try FrameRate.create(.stream.rate, .stream.scale)
        }

        if .main.microSecPerFrame
        {
            return try FrameRate.create(1_000_000, .main.microSecPerFrame)
        }

        fail InvalidFormatError{"AVI stream declares no frame rate"}
    }
}

private impl AudioFormat
{
    // Returns the encoding std/audio reads this format as. MPEG audio frames state their own layer.
    mtd const encoding()->SoundFileEncoding => storedSoundEncoding(.formatTag, .bitsPerSample)
}

private impl AudioTrack
{
    // Reports whether std/audio can stream this interleaved AVI format without conversion.
    mtd const isPlayable()->bool
    {
        let encoding = .format.encoding()
        let bits     = Audio.pcmSampleBits(encoding)
        if bits and .format.blockAlign != .format.channels * bits / 8
        {
            return false
        }

        return canPlayStoredSound(encoding, .format.sampleRate, .format.channels, .format.blockAlign, .config.toSlice())
    }
}

// Reads the `strf` chunk of a stream of sound, which holds an [[AudioFormat]] at least.
private func readAudioTrack(source: *ByteSource, chunk: *const Chunk)->AudioTrack fail
{
    const CountBytes = 2_u64
    var result: #returntype
    result.format = try source.readNative!{AudioFormat}()
    let left = chunk.size - #sizeof(AudioFormat)
    if left < CountBytes
    {
        return result
    }

    let count = Math.min(cast(u64, try source.readLittleEndian!{u16}()), left - CountBytes)
    result.config.resize(count)
    try source.readExact(result.config.toSlice())
    var tag = cast(u32, result.format.formatTag)
    result.speakerMask      = readExtensibleFormat(ref tag, ref result.config)
    result.format.formatTag = cast(u16, tag)
    return result
}

// Reads AVI files one frame at a time.
//
// The container says where every frame lies, either in its own index or in the list holding the
// frames, so opening a stream reads its headers and its frame table and never a picture. That
// table is what makes a seek free, and it is the only part of the file the decoder holds: sixteen
// bytes per frame, whatever a frame itself weighs.
//
// Frames are Motion JPEG, planes of a coded picture stream, or uncompressed bitmap rows. A Motion
// JPEG frame is a complete JPEG image and is decoded by the Pixel image codec, so both modules read
// the same pictures. A coded stream is driven by the same picture decoders the other containers
// use. PCM sound chunks remain in file order and stream through their own std/audio cursor.
#[Swag.ReflectPublic]
struct Decoder
{
    internal
    {
        info:            StreamInfo                    // What the container headers described.
        frames:          Array!{FrameEntry}            // Where every frame of the video stream lies.
        payload:         Array!{u8}                    // Scratch storage of one encoded frame.
        storedSounds:    Array!{Own!{StoredSound}}     // What the tracks read, which stays in place while they live.
        soundTracks:     Array!{SoundFile}             // Tracks streamed from the AVI file.
        bytesPerPixel:   u64                           // Source bytes of one pixel of an uncompressed frame.
        rowBytes:        u64                           // Padded length of one row of an uncompressed frame.
        streamStartTime: f64                           // The video stream's initial time, in seconds.
        nextIndex:       u64                           // Index of the frame the decoder is positioned on.
        pictures:        Mpeg4.Mpeg4Stream             // Coded pictures, when frames are a coded stream.
        isTopDown:       bool                          // Whether uncompressed rows start with the top one.
        isJpeg:          bool                          // Whether frames are complete JPEG images.
        isCoded:         bool                          // Whether frames are planes of an MPEG-4 Part 2 stream.
        isElementary:    bool                          // Whether `track` holds the pictures.
        track:           ElementaryTrack               // Pictures of the codecs that tell where they start.
        slotRate:        FrameRate                     // Rate of the slots, some of which can lack a picture.
        pictureOnly:     bool                          // Whether the reader opens without sound tracks.
        isRgb565:        bool                          // Whether uncompressed rows use explicit RGB565 masks.
    }
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool =>
        bytes.count >= 12 and Utf8.startsWith(bytes, "RIFF") and Utf8.startsWith(bytes[8 to], "AVI ")
}

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail
    {
        if source.remaining() < 3 * FourCcSize or (try source.readLittleEndian!{u32}()) != RiffId
        {
            fail InvalidFormatError{"AVI stream is not a RIFF file"}
        }

        try source.skip(FourCcSize)
        if (try source.readLittleEndian!{u32}()) != AviId
        {
            fail InvalidFormatError{"RIFF stream does not hold an AVI file"}
        }

        while source.remaining() >= ChunkHeaderSize
        {
            let chunk = try readChunk(source, source.size())
            if chunk.id == ListId and
               chunk.size >= FourCcSize and
               (try source.readLittleEndian!{u32}()) == HeaderListId
            {
                return try listStreams(source, chunk.data + chunk.size)
            }

            try source.seek(chunk.next)
        }

        fail InvalidFormatError{"AVI file has no main header"}
    }
}

// Describes the streams of a header list that ends at `end`.
private func listStreams(source: *ByteSource, end: u64)->Array!{TrackInfo} fail
{
    var result: #returntype
    var hasPictures = false
    while source.position() + ChunkHeaderSize <= end and result.count < MaxDescribedTracks
    {
        let chunk = try readChunk(source, end)
        if chunk.id == ListId and
           chunk.size >= FourCcSize and
           (try source.readLittleEndian!{u32}()) == StreamListId
        {
            var info = try describeStream(source, chunk.data + chunk.size)
            if info.kind == .Picture
            {
                // The reader shows the first stream of pictures.
                info.isDefault = not hasPictures
                hasPictures    = true
                if not info.isDefault and info.isPlayable
                {
                    info.setObstacle(.Unselected)
                }
            }

            result.add(#move info)
        }

        try source.seek(chunk.next)
    }

    return result
}

// Describes one stream from its header, its format and its name.
private func describeStream(source: *ByteSource, end: u64)->TrackInfo fail
{
    const TextStreamId = fourCc('t'_u32, 'x'_u32, 't'_u32, 's'_u32)
    const StreamNameId = fourCc('s'_u32, 't'_u32, 'r'_u32, 'n'_u32)
    var result = TrackInfo{obstacle: .Setup}
    var header: StreamHeader
    while source.position() + ChunkHeaderSize <= end
    {
        let chunk = try readChunk(source, end)
        if chunk.id == StreamHeaderId and chunk.size >= #sizeof(StreamHeader)
        {
            header         = try source.readNative!{StreamHeader}()
            result.codecId = header.handler ? describeId(header.handler) : String{}
            switch header.kind
            {
            case VideoStreamId: result.kind = .Picture
            case AudioStreamId: result.kind = .Sound
            case TextStreamId:  result.kind = .Subtitle
            }

            if result.kind == .Subtitle or result.kind == .Other
            {
                result.setObstacle(.Codec)
            }
        }
        else if chunk.id == StreamNameId and chunk.size and chunk.size <= MaxContainerTextBytes
        {
            var name: Array!{u8}
            name.resize(chunk.size)
            try source.readExact(name.toSlice())
            let zero = Slice.findSubslice(name.toSlice(), [0_u8])
            result.title = containerText(name.toSlice()[until Math.min(zero, name.count)])
        }
        else if chunk.id == StreamFormatId and result.kind == .Picture and chunk.size >= #sizeof(Bmp.Header)
        {
            let format      = try source.readNative!{Bmp.Header}()
            let compression = format.biCompression
            if Slice.contains(UncompressedIds, compression)
            {
                // The other depths have a palette.
                let bits = format.biBitCount
                result.codecId = String.from("Uncompressed RGB")
                result.setObstacle(bits == 16 or bits == 24 or bits == 32 ? .None : .Codec)
            }
            else
            {
                let isDecoded = Slice.contains(MotionJpegIds, compression) or
                                Video.isMpeg4FourCc(compression) or
                                ElementaryTrack.kindOf(compression).isKnown
                result.codecId = describeId(compression)
                result.setObstacle(isDecoded ? .None : .Codec)
            }
        }
        else if chunk.id == StreamFormatId and result.kind == .Sound and chunk.size >= #sizeof(AudioFormat)
        {
            let track = try readAudioTrack(source, chunk)
            result.codecId = Video.waveCodecName(track.format.formatTag, track.format.bitsPerSample)
            result.setObstacle(track.isPlayable() ? .None : .Codec)
        }

        try source.seek(chunk.next)
    }

    return result
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"AVI - Audio Video Interleave", ".avi"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var layout: Layout
        try layout.parse(source)
        if not layout.hasMain
        {
            fail InvalidFormatError{"AVI file has no main header"}
        }

        if not layout.hasStream
        {
            fail UnsupportedFormatError{"AVI file has no video stream"}
        }

        if layout.movieLists.isEmpty()
        {
            fail InvalidFormatError{"AVI file has no frame list"}
        }

        try .describeFrames(ref layout)
        try .buildFrameTable(source, ref layout)
        if .frames.isEmpty()
        {
            fail InvalidFormatError{"AVI video stream has no frame"}
        }

        .info.frameCount = .frames.count
        .nextIndex       = 0
        if .isCoded
        {
            try .openPictures(source)
            .frames.reserve(0)
        }
        else if .isElementary
        {
            .track.setup.add(layout.setup.toSlice())
            try .track.open(source, .frames.toSlice(), .info.width, .info.height)
            .frames.free()
            try .describeElementaryPictures()
        }

        if not .pictureOnly
        {
            try .buildSoundTracks(source, ref layout)
        }

        return .info
    }

    mtd impl syncFrameAt(index: u64)->u64 =>
        .isCoded ? .pictures.IPictureTrack.syncRankAt(index) : .isElementary ? .track.video.syncRankAt(index) : index

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        // The container gave every frame position away when the stream was opened, so seeking is
        // arithmetic on the frame table and never touches the source.
        if index >= .info.frameCount
        {
            fail BadParameterError{"AVI frame index exceeds the stream frame count"}
        }

        .nextIndex = index
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail
    {
        let current = .nextIndex
        if current >= .info.frameCount
        {
            fail InvalidFormatError{"AVI stream has no frame at this position"}
        }

        if .isCoded
        {
            .nextIndex = NoFrameIndex
            .pictures.IPictureTrack.seekTo(current)
            try .pictures.IPictureDecoder.decodeNext(source, target)
            .nextIndex = current + 1
            return
        }

        if .isElementary
        {
            .nextIndex = NoFrameIndex
            .track.video.seekTo(current)
            try .track.video.decodeNext(ref .track.source, target)
            .nextIndex = current + 1
            return
        }

        .nextIndex = NoFrameIndex
        let entry = .frames[current]
        let size  = cast(u64, entry.size)
        if not size
        {
            fail InvalidFormatError{"AVI stream starts with a frame that carries no picture"}
        }

        if entry.offset > source.size() or size > source.size() - entry.offset
        {
            fail InvalidFormatError{"AVI frame payload is truncated"}
        }

        try source.seek(entry.offset)
        if .isJpeg
        {
            // The input buffer already contains the complete encoded sample.
            let borrowed = not source.path().count
            var payload: [..] const u8
            if borrowed
            {
                payload = (try source.peek(size))[until size]
            }
            else
            {
                if .payload.count != size
                {
                    .payload.resize(size)
                }

                try source.readExact(.payload.toSlice())
                payload = .payload.toSlice()
            }

            try .decodeJpegFrame(payload, target)
            if borrowed
            {
                try source.skip(size)
            }
        }
        else
        {
            try .decodeBitmapFrame(source, size, target)
        }

        .nextIndex = current + 1
    }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64
    {
        let rate = .slotRate
        if not rate.isValid()
        {
            return 0
        }

        let slot      = .isElementary ? .track.slotOf(index) : index
        let frameTime = cast(f64, slot) * cast(f64, rate.denominator()) /
                        cast(f64, rate.numerator())
        return .streamStartTime + frameTime
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        let count = .info.frameCount
        let rate  = .slotRate
        if seconds != seconds or seconds < .streamStartTime
        {
            return 0
        }

        if not rate.isValid()
        {
            return count ? count : Swag.U64.Max
        }

        if count and seconds >= .frameTimestamp(count)
        {
            return count
        }

        if not Math.isFinite(seconds)
        {
            return count ? count : Swag.U64.Max
        }

        if .isElementary
        {
            var low  = 0_u64
            var high = count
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

        let elapsed = seconds - .streamStartTime
        let frame   = elapsed * cast(f64, rate.numerator()) / cast(f64, rate.denominator())
        if not Math.isFinite(frame) or frame >= cast(f64, Swag.U64.Max)
        {
            return count ? count : Swag.U64.Max
        }

        var index = cast(u64, frame)
        if index and seconds < .frameTimestamp(index)
        {
            index -= 1
        }
        else if index < Swag.U64.Max and seconds >= .frameTimestamp(index + 1)
        {
            index += 1
        }

        return count ? Math.min(index, count) : index
    }
}

impl ISyncPictureDecoder for Decoder
{
    mtd impl decodeSyncPicture(source: *ByteSource, rank: u64, target: *Image)->bool fail
    {
        if not .isCoded
        {
            return false
        }

        return try .pictures.decodeSyncPicture(source, rank, target)
    }
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .isCoded or .isElementary

    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .decodeCoded(source, target)
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .decodeCoded(source, target)
}

private impl Decoder
{
    mtd decodeCoded!{T}(source: *ByteSource, target: *T) fail
    {
        if not .isCoded and not .isElementary
        {
            fail UnsupportedFormatError{"AVI frames of this codec are not coded planes"}
        }

        let current = .nextIndex
        if current >= .info.frameCount
        {
            fail InvalidFormatError{"AVI stream has no frame at this position"}
        }

        .nextIndex = NoFrameIndex
        if .isElementary
        {
            .track.video.seekTo(current)
            #static if T == PlanarFrame
            {
                try .track.video.decodeNextPlanes(ref .track.source, target)
            }
            else
            {
                try .track.video.decodeNextDeep(ref .track.source, target)
            }
        }
        else
        {
            .pictures.IPictureTrack.seekTo(current)
            #static if T == PlanarFrame
            {
                try .pictures.IPictureDecoder.decodeNextPlanes(source, target)
            }
            else
            {
                try .pictures.IPictureDecoder.decodeNextDeep(source, target)
            }
        }

        .nextIndex = current + 1
    }
}

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks()
    {
        .pictureOnly = true
    }
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .soundTracks.count)

    mtd impl audioTrack(index: u32)->maybe *const SoundFile
    {
        if index >= .soundTracks.count
        {
            return null
        }

        return ref .soundTracks[index]
    }
}

private impl Decoder
{
    // Exposes each supported stream as a sparse, file-backed audio source. One that cannot be read is left out.
    mtd buildSoundTracks(source: *ByteSource, layout: *const Layout) fail
    {
        if not source.path().count or layout.audioTracks.isEmpty()
        {
            return
        }

        // A zero slot means the file did not declare a supported stream at this ordinal.
        var trackForStream: [MaxStreamIndex + 1] u8
        for ref track in layout.audioTracks where track.streamIndex <= MaxStreamIndex
        {
            var stored: StoredSound
            with ref stored
            {
                .frameBytes        = Audio.pcmSampleBits(track.format.encoding()) ? track.format.blockAlign : 0
                .marks.blockBytes  = track.format.blockAlign
                .start             = track.startSeconds
                .sound.encoding    = track.format.encoding()
                .sound.sampleRate  = track.format.sampleRate
                .sound.channels    = track.format.channels
                .sound.speakerMask = track.speakerMask
                if storedSoundNeedsConfig(.sound.encoding)
                {
                    .sound.config = track.config
                }
            }

            .storedSounds.add(Own!{StoredSound}.create(#move stored))
            trackForStream[track.streamIndex] = cast(u8, .storedSounds.count)
        }

        if .storedSounds.isEmpty()
        {
            return
        }

        try .walkSoundPackets(source, layout, trackForStream)
        for ref owner in .storedSounds
        {
            let stored = owner.getMutable()
            stored.closeMarks()
            var failure: Swag.Error
            let sound = catch stored.marks.open(source, ref stored.layout, ref stored.sound, 0) into failure orelse {}
            if failure.isEmpty()
            {
                .soundTracks.add(#move sound)
            }
        }
    }

    // Walks each movie list once and gives each chunk to its declared audio stream.
    mtd walkSoundPackets(source: *ByteSource, layout: *const Layout, trackForStream: [..] const u8) fail
    {
        #[Swag.Inline]
        func trackIndex(id: u32, trackForStream: [..] const u8)->u8
        {
            if id >> 16 != ('w'_u32 | ('b'_u32 << 8))
            {
                return 0
            }

            let tens = id & 0xFF
            let ones = (id >> 8) & 0xFF
            if tens < '0' or tens > '9' or ones < '0' or ones > '9'
            {
                return 0
            }

            return trackForStream[(tens - '0'_u32) * 10 + (ones - '0'_u32)]
        }

        for movie in layout.movieLists
        {
            var position = movie.start
            while position <= movie.end and ChunkHeaderSize <= movie.end - position
            {
                try source.seek(position)
                let chunk = try readChunk(source, movie.end)
                let index = trackIndex(chunk.id, trackForStream)
                if index
                {
                    .storedSounds[index - 1].getMutable().add(chunk)
                }
                else if chunk.id == ListId and
                        chunk.size >= FourCcSize and
                        (try source.readLittleEndian!{u32}()) == RecordListId
                {
                    let groupEnd       = chunk.data + chunk.size
                    var nestedPosition = chunk.data + FourCcSize
                    while nestedPosition <= groupEnd and ChunkHeaderSize <= groupEnd - nestedPosition
                    {
                        try source.seek(nestedPosition)
                        let nested      = try readChunk(source, groupEnd)
                        let nestedIndex = trackIndex(nested.id, trackForStream)
                        if nestedIndex
                        {
                            .storedSounds[nestedIndex - 1].getMutable().add(nested)
                        }

                        nestedPosition = nested.next
                    }

                    if nestedPosition != groupEnd
                    {
                        fail InvalidFormatError{"AVI record list ends with a partial chunk"}
                    }
                }

                position = chunk.next
            }
        }
    }

    // Turns the bitmap header of the video stream into everything decoding a frame needs.
    mtd describeFrames(layout: *const Layout) fail
    {
        let width  = layout.format.biWidth
        let height = Math.abs(layout.format.biHeight)
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"AVI frame dimensions need positive values"}
        }

        if width > Swag.S32.Max / 4 or height > Swag.S32.Max / 4
        {
            fail UnsupportedFormatError{"AVI frame dimensions exceed Pixel image storage"}
        }

        .info.width     = width
        .info.height    = height
        .info.frameRate = try layout.frameRate()
        .slotRate       = .info.frameRate
        .isRgb565       = layout.isRgb565
        if layout.stream.rate and layout.stream.scale
        {
            .streamStartTime = cast(f64, layout.stream.start) *
                               cast(f64, layout.stream.scale) / cast(f64, layout.stream.rate)
        }

        let compression = layout.format.biCompression
        if Slice.contains(MotionJpegIds, compression)
        {
            .isJpeg         = true
            .info.codecName = "Motion JPEG"
            return
        }

        if Video.isMpeg4FourCc(compression)
        {
            .isCoded        = true
            .info.codecName = "MPEG-4 Part 2"
            return
        }

        let elementary = ElementaryTrack.kindOf(compression)
        if elementary.isKnown
        {
            .isElementary = true
            .track.kind   = elementary.kind
            return
        }

        if not Slice.contains(UncompressedIds, compression)
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the AVI '%' video codec", describeId(compression)))}
        }

        let bitCount = layout.format.biBitCount
        let isRgb555 = bitCount == 16 and (compression == Bmp.BI_RGB or layout.isRgb555Bitfields)
        .info.codecName = "Uncompressed RGB"
        if bitCount != 24 and bitCount != 32 and not isRgb555 and not .isRgb565
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support uncompressed AVI frames of % bits per pixel", bitCount))}
        }

        // Uncompressed frames follow the bitmap rules: rows are padded to a multiple of four
        // bytes, and only a negative height stores the top row first.
        .bytesPerPixel = cast(u64, bitCount) / 8
        .rowBytes      = (cast(u64, width) * cast(u64, bitCount) + 31) / 32 * 4
        .isTopDown     = layout.format.biHeight < 0
    }

    // Records where every frame of the video stream lies.
    mtd buildFrameTable(source: *ByteSource, layout: *const Layout) fail
    {
        if layout.streamIndex > MaxStreamIndex
        {
            fail UnsupportedFormatError{"AVI file declares more streams than the container can name"}
        }

        let dataId       = frameChunkId(layout.streamIndex, 'd'_u32, 'b'_u32)
        let compressedId = frameChunkId(layout.streamIndex, 'd'_u32, 'c'_u32)
        if .readOpenDmlIndex(source, layout, dataId, compressedId) or
           (layout.movieLists.count == 1 and .readIndex(source, layout, dataId, compressedId))
        {
            return
        }

        try .walkFrames(source, layout, dataId, compressedId)
    }

    // Intra-only formats can reuse the previous payload directly when a slot is empty.
    // Inter-coded streams keep empty slots so the picture stream can apply presentation order.
    #[Swag.Inline]
    mtd appendFrame(offset, size: u64, isSync: bool)
    {
        if size or .isCoded or .isElementary or .frames.isEmpty()
        {
            .frames.add(FrameEntry{offset, cast(u32, size), isSync})
            return
        }

        let previous = .frames.back()
        .frames.add(FrameEntry{previous.offset, previous.size, isSync})
    }

    // Tries the OpenDML frame index before scanning movie lists.
    mtd readOpenDmlIndex(source: *ByteSource, layout: *const Layout, dataId, compressedId: u32)->bool
    {
        let declared = layout.openDmlFrameCount ? layout.openDmlFrameCount : layout.stream.length
        if not layout.openDmlIndex.size or not declared
        {
            return false
        }

        var indexError: Swag.Error
        catch .readOpenDmlIndexEntries(source, layout, dataId, compressedId) into indexError
        if indexError.value() == null and .frames.count == declared
        {
            return true
        }

        .frames.clear()
        return false
    }

    mtd readOpenDmlIndexEntries(source: *ByteSource, layout: *const Layout, dataId, compressedId: u32) fail
    {
        let root   = layout.openDmlIndex
        let header = try readOpenDmlIndexHeader(source, root, dataId, compressedId)
        var cursor: OpenDmlIndexCursor
        if header.kind == IndexOfChunks
        {
            try .readOpenDmlFrameEntries(source, layout, header, ref cursor)
        }
        else
        {
            let indexId = fourCc('i'_u32, 'x'_u32, '0'_u32 + layout.streamIndex / 10, '0'_u32 + layout.streamIndex % 10)
            let end     = source.size()
            for _ in header.count
            {
                let reference = try source.readNative!{OpenDmlIndexReference}()
                let resume    = source.position()
                let offset    = Math.littleEndianToNative(reference.offset)
                let size      = cast(u64, Math.littleEndianToNative(reference.size))
                if offset > end or size > end - offset
                {
                    fail InvalidFormatError{"AVI OpenDML index points past the end of the stream"}
                }

                try source.seek(offset)
                let child = try readChunk(source, offset + size)
                if child.id != indexId or child.size + ChunkHeaderSize != size
                {
                    fail InvalidFormatError{"AVI OpenDML index points at the wrong chunk"}
                }

                let table = try readOpenDmlIndexHeader(source, child, dataId, compressedId)
                if table.kind != IndexOfChunks
                {
                    fail InvalidFormatError{"AVI OpenDML index does not point at a frame table"}
                }

                try .readOpenDmlFrameEntries(source, layout, table, ref cursor)
                try source.seek(resume)
            }
        }

        if not cursor.next
        {
            fail InvalidFormatError{"AVI OpenDML index contains no frame payload"}
        }
    }

    mtd readOpenDmlFrameEntries(source: *ByteSource, layout: *const Layout, table: OpenDmlIndexHeader, cursor: *OpenDmlIndexCursor) fail
    {
        var probed: bool
        for entry in table.count
        {
            let record = try source.readNative!{#type [2] u32}()
            let offset = cast(u64, Math.littleEndianToNative(record[0]))
            let flags  = Math.littleEndianToNative(record[1])
            let size   = cast(u64, flags & ~OpenDmlNonKeyFlag)
            if not size
            {
                .appendFrame(0, 0, isSync: false)
                continue
            }

            // Standard index offsets address the payload eight bytes after its chunk header.
            // Compare before adding the relative offset to the unsigned 64-bit base.
            if offset > Swag.U64.Max - table.base or table.base + offset < ChunkHeaderSize
            {
                fail InvalidFormatError{"AVI OpenDML frame offset exceeds the stream"}
            }

            let start  = table.base + offset
            let header = start - ChunkHeaderSize
            while cursor.movie < layout.movieLists.count and header >= layout.movieLists[cursor.movie].end
            {
                cursor.movie += 1
            }

            if cursor.movie >= layout.movieLists.count
            {
                fail InvalidFormatError{"AVI OpenDML frame lies outside a movie list"}
            }

            let movie = layout.movieLists[cursor.movie]
            if header < movie.start or
               header < cursor.next or
               start > movie.end or
               size > movie.end - start
            {
                fail InvalidFormatError{"AVI OpenDML frame lies outside a movie list or overlaps an earlier frame"}
            }

            // Sample both ends of the index so a bad base or offset convention triggers the
            // fallback without reading the headers of every picture in a large recording.
            if not probed or entry + 1 == table.count
            {
                let resume = source.position()
                try source.seek(header)
                let chunk = try readChunk(source, movie.end)
                if chunk.id != table.chunkId or chunk.size != size
                {
                    fail InvalidFormatError{"AVI OpenDML index does not identify the frame chunk"}
                }

                try source.seek(resume)
                probed = true
            }

            let payloadEnd = start + size
            cursor.next = payloadEnd + (payloadEnd < movie.end ? size & 1 : 0)
            .appendFrame(start, size, (flags & OpenDmlNonKeyFlag) == 0)
        }
    }

    // Builds the frame table from the `idx1` chunk, and reports whether it produced one.
    //
    // An index that does not describe the frames it claims to is not a reason to refuse the file:
    // the frame list itself always holds the answer, so a rejected index falls back to a walk.
    mtd readIndex(source: *ByteSource, layout: *const Layout, dataId, compressedId: u32)->bool
    {
        if not layout.indexSize
        {
            return false
        }

        var indexErrorOutcome: Swag.Error
        catch .readIndexEntries(source, layout, dataId, compressedId) into indexErrorOutcome
        let indexError = indexErrorOutcome.value()
        if indexError == null and not .frames.isEmpty()
        {
            return true
        }

        .frames.clear()
        return false
    }

    // Reads the entries of the `idx1` chunk that belong to the video stream.
    mtd readIndexEntries(source: *ByteSource, layout: *const Layout, dataId, compressedId: u32) fail
    {
        if layout.indexSize % IndexEntrySize
        {
            fail InvalidFormatError{"AVI index ends with a partial entry"}
        }

        let indexEnd   = layout.indexStart + layout.indexSize
        let sourceSize = source.size()
        var position   = layout.indexStart
        var base       = Swag.U64.Max
        while position < indexEnd
        {
            try source.seek(position)
            let bytes   = try source.peek(IndexEntrySize)
            let records = cast([*] const IndexRecord, bytes.buffer)
            let count   = Math.min(indexEnd - position, bytes.count) / IndexEntrySize
            for index in count
            {
                let record = records[index]
                let id     = Math.littleEndianToNative(record.id)
                position += IndexEntrySize
                if id != dataId and id != compressedId
                {
                    continue
                }

                let flags      = Math.littleEndianToNative(record.flags)
                let offset     = cast(u64, Math.littleEndianToNative(record.offset))
                let size       = cast(u64, Math.littleEndianToNative(record.size))
                let needsProbe = base == Swag.U64.Max
                if needsProbe
                {
                    base = try probeIndexBase(source, layout, id, offset)
                }

                let start = base + offset + ChunkHeaderSize
                if start > sourceSize or size > sourceSize - start
                {
                    fail InvalidFormatError{"AVI index points past the end of the stream"}
                }

                .appendFrame(start, size, (flags & IndexKeyFrameFlag) != 0)

                // The probe moves the cursor and can replace the borrowed window.
                if needsProbe
                {
                    break
                }
            }
        }

        if layout.stream.length and .frames.count != cast(u64, layout.stream.length)
        {
            fail InvalidFormatError{"AVI index does not describe every video frame"}
        }
    }

    // Walks the frame list, which is what a file without a usable index leaves.
    //
    // Chunk headers are read once, and MPEG-4 samples are scanned only through their first plane
    // header to recover clean points when the AVI index is absent or unusable.
    mtd walkFrames(source: *ByteSource, layout: *const Layout, dataId, compressedId: u32) fail
    {
        func isCodedIntra(source: *ByteSource, end, plane, layerBody: u64, layer: *Mpeg4.Layer)->bool fail
        {
            if layerBody
            {
                // A supported video object layer, including both quantiser matrices, fits here.
                const LayerHeaderBytes = 256_u64
                let count = Math.min(LayerHeaderBytes, plane - FourCcSize - layerBody)
                try source.seek(layerBody)
                var bits    = Mpeg4.BitReader.create((try source.peek(count))[until count])
                var updated = deref layer
                var layerError: Swag.Error
                catch updated.readVideoObjectLayer(ref bits) into layerError
                if layerError.value() != null
                {
                    return false
                }

                deref layer = updated
            }

            if not layer.configured or plane >= end
            {
                return false
            }

            // The plane parser bounds the time base to 64 bits. The whole intra header fits in
            // sixteen bytes, so a padding VOP can be recognized without reading a picture body.
            const IntraHeaderBytes = 16_u64
            let count = Math.min(IntraHeaderBytes, end - plane)
            try source.seek(plane)
            let bytes = (try source.peek(count))[until count]
            if (cast(u32, bytes[0]) >> 6) != Mpeg4.VopIntra
            {
                return false
            }

            var bits = Mpeg4.BitReader.create(bytes)
            var header:      Mpeg4.PlaneHeader
            var headerError: Swag.Error
            catch Mpeg4.readPlaneHeader(layer, ref bits, ref header) into headerError
            return headerError.value() == null and header.coded
        }

        func isMpeg4SyncFrame(source: *ByteSource, offset, size: u64, layer: *Mpeg4.Layer)->bool fail
        {
            try source.seek(offset)
            var startCode = Swag.U32.Max
            var layerBody = 0_u64
            var scanned   = 0_u64
            while scanned < size
            {
                let bytes = try source.peek(1)
                let count = Math.min(bytes.count, size - scanned)
                for byte, index in bytes[until count]
                {
                    startCode = (startCode << 8) | cast(u32, byte)
                    if startCode >> 8 != 1
                    {
                        continue
                    }

                    let code = startCode & 0xFF
                    let next = index + 1
                    let body = offset + scanned + next
                    if code >= 0x20 and code <= 0x2F
                    {
                        layerBody = body
                    }
                    else if code == Mpeg4.CodeVop
                    {
                        // Most packets start with a predicted plane and carry no layer header.
                        if not layerBody and
                           next < count and
                           (cast(u32, bytes[next]) >> 6) != Mpeg4.VopIntra
                        {
                            return false
                        }

                        return try isCodedIntra(source, offset + size, body, layerBody, layer)
                    }
                }

                try source.skip(count)
                scanned += count
            }

            return false
        }

        var layer: Mpeg4.Layer
        for movie in layout.movieLists
        {
            var position = movie.start
            while position <= movie.end and ChunkHeaderSize <= movie.end - position
            {
                try source.seek(position)
                let chunk = try readChunk(source, movie.end)
                if chunk.id == dataId or chunk.id == compressedId
                {
                    var isSync = .frames.isEmpty()
                    if .isCoded
                    {
                        isSync = try isMpeg4SyncFrame(source, chunk.data, chunk.size, ref layer)
                    }

                    .appendFrame(chunk.data, chunk.size, isSync)
                    position = chunk.next
                    continue
                }

                // An OpenDML file groups its frames into `rec ` lists, one level below the frame
                // list; descending into one reaches the frames it holds without a second walk. Any
                // other list is skipped rather than entered, since its content is not chunks.
                let isGroup = chunk.id == ListId and
                              chunk.size >= FourCcSize and
                              (try source.readLittleEndian!{u32}()) == RecordListId
                if isGroup
                {
                    let groupEnd       = chunk.data + chunk.size
                    var nestedPosition = chunk.data + FourCcSize
                    while nestedPosition <= groupEnd and ChunkHeaderSize <= groupEnd - nestedPosition
                    {
                        try source.seek(nestedPosition)
                        let nested = try readChunk(source, groupEnd)
                        if nested.id == dataId or nested.id == compressedId
                        {
                            var isSync = .frames.isEmpty()
                            if .isCoded
                            {
                                isSync = try isMpeg4SyncFrame(source, nested.data, nested.size, ref layer)
                            }

                            .appendFrame(nested.data, nested.size, isSync)
                        }

                        nestedPosition = nested.next
                    }

                    if nestedPosition != groupEnd
                    {
                        fail InvalidFormatError{"AVI record list ends with a partial chunk"}
                    }

                    position = chunk.next
                }
                else
                {
                    position = chunk.next
                }
            }
        }
    }

    // Hands the frame table to the picture decoder the stream header named.
    //
    // AVI numbers slots at the declared frame rate, including empty slots that hold a picture.
    // When the codec reorders pictures it supplies their display order independently.
    mtd openPictures(source: *ByteSource) fail
    {
        var samples: Array!{SampleEntry}
        samples.reserve(.frames.count)

        // AVI supplies slot order here. Reader derives presentation times from the frame rate.
        for index in .frames.count
        {
            let entry = .frames[index]
            samples.add(SampleEntry{
                offset: entry.offset,
                size: cast(u64, entry.size),
                presentationTime: cast(s64, index),
                isSync: entry.isSync and entry.size != 0,
                repeatPrevious: entry.size == 0})
        }

        // The setup headers of such a file live at the front of its first frame, never in the
        // container, so that is where the layer is read from.
        let first = .frames[0]
        let size  = cast(u64, first.size)
        if size > source.size() or first.offset > source.size() - size
        {
            fail InvalidFormatError{"AVI frame payload is truncated"}
        }

        try source.seek(first.offset)
        let available = try source.peek(Math.min(size, FourCcSize))
        let head      = available[until Math.min(available.count, size)]
        var setup     = Video.inlineSetupHeaders(head)

        // The usual layer header and first VOP marker both fit in the existing window.
        // When user data stretches beyond it, read the complete sample to find the boundary.
        var full: Array!{u8}
        if setup.count == head.count and head.count < size
        {
            full.grow(size)
            full.count = size
            try source.readExact(full.toSlice())
            setup = Video.inlineSetupHeaders(full.toSlice())
        }

        try .pictures.open(setup, #move samples, slotTimestamps: true)
        .info.width              = .pictures.width
        .info.height             = .pictures.height
        .info.sampleAspectWidth  = .pictures.decoder.layer.sampleAspectWidth
        .info.sampleAspectHeight = .pictures.decoder.layer.sampleAspectHeight

        let display = pictureDisplaySize(.info.width,
                                         .info.height,
                                         .info.sampleAspectWidth,
                                         .info.sampleAspectHeight)
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
    }

    // States what the pictures themselves say, which the headers of the container only repeat.
    mtd describeElementaryPictures() fail
    {
        let video   = ref .track.video
        let width   = video.width()
        let height  = video.height()
        let display = video.displaySize(width, height)
        .info.width         = width
        .info.height        = height
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
        .info.frameCount    = video.frameCount()
        switch .track.kind
        {
        case .Avc:  .info.codecName = "H.264 / AVC"
        case .Hevc: .info.codecName = "H.265 / HEVC"
        case .Vp8:  .info.codecName = "VP8"
        case .Vp9:  .info.codecName = "VP9"
        case .Av1:  .info.codecName = "AV1"
        case .Vc1:  .info.codecName = video.vc1.decoder.codecName()
        default:    .info.codecName = Mpeg2.codecName(video.mpeg2.decoder.sequence.isMpeg1)
        }

        // A slot without a picture prolongs the one before it: fewer pictures last as long.
        let rate = .slotRate
        if .info.frameCount != .track.slots and rate.isValid()
        {
            var numerator   = cast(u64, rate.numerator()) * .info.frameCount
            var denominator = cast(u64, rate.denominator()) * .track.slots
            while numerator > Swag.U32.Max or denominator > Swag.U32.Max
            {
                numerator   /= 2
                denominator /= 2
            }

            .info.frameRate = try FrameRate.create(cast(u32, numerator), cast(u32, denominator))
        }
    }

    // Decodes one Motion JPEG frame, which is a complete JPEG image.
    mtd decodeJpegFrame(payload: [..] const u8, target: *Image) fail
    {
        try Jpg.decodeRgbInto(target, payload, .info.width, .info.height)
    }

    // Decodes one uncompressed frame, whose rows are bitmap rows.
    mtd decodeBitmapFrame(source: *ByteSource, payloadSize: u64, target: *Image) fail
    {
        let height = cast(u64, .info.height)
        let size   = .rowBytes * height
        if size > payloadSize
        {
            fail InvalidFormatError{"AVI frame payload is smaller than the picture it declares"}
        }

        .prepareTarget(target)
        if not source.path().count
        {
            // Memory-backed bitmap rows can be converted directly from the borrowed payload.
            let pixels  = (try source.peek(size)).buffer
            let workers = cast(u64, target.width) * height >= 3840_u64 * 2160 ? Swag.workerCount() : 1_u32
            let bands   = Math.min(cast(u64, workers), (height + 63) / 64)
            let output  = target.pixels.toSlice()[until target.byteCount]
            let layout  = .bitmapLayout()
            if bands <= 1
            {
                layout.copyRows(pixels, output, height)
            }
            else
            {
                let lanes = Swag.lanesOf(output, cast(u64, target.rowStride), bands)
                parallel for |const layout, pixels, lanes, height| index in lanes.count()
                {
                    let first     = lanes.firstRow(index)
                    let end       = lanes.firstRow(index + 1)
                    let sourceRow = layout.isTopDown ? height - end : first
                    layout.copyRows(pixels + sourceRow * layout.rowBytes, lanes[index], end - first)
                }
            }

            try source.skip(payloadSize)
            return
        }

        // Convert file-backed rows while the bytes just read are still in cache.
        const ReadSize = 256 * 1024_u64
        let rowsPerRead = Math.min(height, Math.max(1_u64, ReadSize / .rowBytes))
        let capacity    = rowsPerRead * .rowBytes
        if .payload.count != capacity
        {
            .payload.resize(capacity)
        }

        let layout   = .bitmapLayout()
        var readRows = 0_u64
        while readRows < height
        {
            let count = Math.min(rowsPerRead, height - readRows)
            try source.readExact(.payload.toSlice()[until count * .rowBytes])
            let destRow = .isTopDown ? height - readRows - count : readRows
            let first   = destRow * cast(u64, target.rowStride)
            layout.copyRows(.payload.storage(), target.pixels.toSlice()[first until first + count * cast(u64, target.rowStride)], count)
            readRows += count
        }

        try source.skip(payloadSize - size)
    }

    mtd const bitmapLayout()->BitmapLayout => {.info.width, .rowBytes, .bytesPerPixel, .isTopDown, .isRgb565}

    // Reuses the frame the caller already has, and creates one only when it cannot hold this one.
    //
    // This is what keeps decoding a whole stream at the memory cost of a single frame.
    mtd const prepareTarget(target: *Image)
    {
        if target.width != .info.width or target.height != .info.height or target.pixelFormat != .RGB8
        {
            deref target = Image.create(.info.width, .info.height, .RGB8)
        }
    }
}

// How the rows of an uncompressed frame are stored, without the decoder, for the tasks that convert them.
private struct BitmapLayout
{
    width:         s32      // Pixels of a row.
    rowBytes:      u64      // Bytes from one row to the next one.
    bytesPerPixel: u64      // Two, three or four.
    isTopDown:     bool     // Whether the first row is the one at the top.
    isRgb565:      bool     // Whether a pixel of two bytes has six bits of green.
}

private impl BitmapLayout
{
    // Converts `count` rows of the bitmap to `output`, which holds exactly these rows of the picture.
    mtd const copyRows(pixels: [*] const u8, output: [..] u8, count: u64)
    {
        switch .bytesPerPixel
        {
        case 2: copyBitmapRows!{2}(pixels, output, .width, .rowBytes, .isTopDown, .isRgb565, count)
        case 3: copyBitmapRows!{3}(pixels, output, .width, .rowBytes, .isTopDown, false, count)
        case 4: copyBitmapRows!{4}(pixels, output, .width, .rowBytes, .isTopDown, false, count)
        }
    }
}

// Selects the RGB channels of four BGR or BGRA pixels in output order.
private const Bgr24ToRgb  = cast(Math.Simd.U8x16, [2_u8, 1, 0, 5, 4, 3, 8, 7, 6, 11, 10, 9, 128, 128, 128, 128])
private const Bgra32ToRgb = cast(Math.Simd.U8x16, [2_u8, 1, 0, 6, 5, 4, 10, 9, 8, 14, 13, 12, 128, 128, 128, 128])

#[Swag.Inline]
private func storeRgb5558(target: [*] u8, pixels: Math.Simd.U16x8)
{
    using Math.Simd
    const LowRg  = cast(U8x16, [0_u8, 8, 128, 1, 9, 128, 2, 10, 128, 3, 11, 128, 4, 12, 128, 5])
    const LowB   = cast(U8x16, [128_u8, 128, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 4, 128])
    const HighRg = cast(U8x16, [13_u8, 128, 6, 14, 128, 7, 15, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    const HighB  = cast(U8x16, [128_u8, 5, 128, 128, 6, 128, 128, 7, 128, 128, 128, 128, 128, 128, 128, 128])
    let red   = ((pixels >> 7) & 248) | ((pixels >> 12) & 7)
    let green = ((pixels >> 2) & 248) | ((pixels >> 7) & 7)
    let blue  = ((pixels << 3) & 248) | ((pixels >> 2) & 7)
    let rg    = packUnsigned(cast #bit(S16x8, red), cast #bit(S16x8, green))
    let b     = packUnsigned(cast #bit(S16x8, blue), cast #bit(S16x8, blue))
    store(target, shuffle(rg, LowRg) | shuffle(b, LowB))
    storeLow8(target + 16, shuffle(rg, HighRg) | shuffle(b, HighB))
}

#[Swag.Inline]
private func storeRgb5658(target: [*] u8, pixels: Math.Simd.U16x8)
{
    using Math.Simd
    const LowRg  = cast(U8x16, [0_u8, 8, 128, 1, 9, 128, 2, 10, 128, 3, 11, 128, 4, 12, 128, 5])
    const LowB   = cast(U8x16, [128_u8, 128, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 4, 128])
    const HighRg = cast(U8x16, [13_u8, 128, 6, 14, 128, 7, 15, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    const HighB  = cast(U8x16, [128_u8, 5, 128, 128, 6, 128, 128, 7, 128, 128, 128, 128, 128, 128, 128, 128])
    let red   = ((pixels >> 8) & 248) | ((pixels >> 13) & 7)
    let green = ((pixels >> 3) & 252) | ((pixels >> 9) & 3)
    let blue  = ((pixels << 3) & 248) | ((pixels >> 2) & 7)
    let rg    = packUnsigned(cast #bit(S16x8, red), cast #bit(S16x8, green))
    let b     = packUnsigned(cast #bit(S16x8, blue), cast #bit(S16x8, blue))
    store(target, shuffle(rg, LowRg) | shuffle(b, LowB))
    storeLow8(target + 16, shuffle(rg, HighRg) | shuffle(b, HighB))
}

private func copyBitmapRows!{PIXEL_BYTES: u64}(pixels: [*] const u8,
                                               output:       [..] u8,
                                               width:        s32,
                                               sourceStride: u64,
                                               topDown,
                                               isRgb565: bool,
                                               rows: u64)
{
    let targetStride = output.count / rows
    for y in rows
    {
        // Pixel storage is bottom-up, so a top-down bitmap is turned over here.
        let sourceY     = topDown ? rows - y - 1 : y
        var source      = pixels + sourceY * sourceStride
        var destination = output.buffer + y * targetStride
        var count       = width

        #static if PIXEL_BYTES == 2
        {
            if isRgb565
            {
                while count >= 8
                {
                    let packed = Math.Simd.load(cast([*] const u16, source))
                    storeRgb5658(destination, packed)
                    source      += 16
                    destination += 24
                    count       -= 8
                }
            }
            else
            {
                while count >= 8
                {
                    let packed = Math.Simd.load(cast([*] const u16, source))
                    storeRgb5558(destination, packed)
                    source      += 16
                    destination += 24
                    count       -= 8
                }
            }
        }
        else
        {
            let shuffle = PIXEL_BYTES == 3 ? Bgr24ToRgb : Bgra32ToRgb

            // Two remaining pixels cover the overlap of the second load and store.
            while count >= 10
            {
                let low  = Math.Simd.load(source)
                let high = Math.Simd.load(source + 4 * PIXEL_BYTES)
                Math.Simd.store(destination, Math.Simd.shuffle(low, shuffle))
                Math.Simd.store(destination + 12, Math.Simd.shuffle(high, shuffle))
                source      += 8 * PIXEL_BYTES
                destination += 24
                count       -= 8
            }

            if count >= 6
            {
                let packed = Math.Simd.load(source)
                Math.Simd.store(destination, Math.Simd.shuffle(packed, shuffle))
                source      += 4 * PIXEL_BYTES
                destination += 12
                count       -= 4
            }
        }

        for _ in count
        {
            #static if PIXEL_BYTES == 2
            {
                let pixel = cast(u32, source[0]) | (cast(u32, source[1]) << 8)
                if isRgb565
                {
                    let blue  = pixel & 0x1F
                    let green = (pixel >> 5) & 0x3F
                    let red   = (pixel >> 11) & 0x1F
                    destination[0] = cast(u8, (red << 3) | (red >> 2))
                    destination[1] = cast(u8, (green << 2) | (green >> 4))
                    destination[2] = cast(u8, (blue << 3) | (blue >> 2))
                }
                else
                {
                    let blue  = pixel & 0x1F
                    let green = (pixel >> 5) & 0x1F
                    let red   = (pixel >> 10) & 0x1F
                    destination[0] = cast(u8, (red << 3) | (red >> 2))
                    destination[1] = cast(u8, (green << 3) | (green >> 2))
                    destination[2] = cast(u8, (blue << 3) | (blue >> 2))
                }
            }
            else
            {
                destination[0] = source[2]
                destination[1] = source[1]
                destination[2] = source[0]
            }

            source      += PIXEL_BYTES
            destination += 3
        }
    }
}

// Reads one index header and bounds its records before a caller consumes them.
private func readOpenDmlIndexHeader(source: *ByteSource, chunk: Chunk, dataId, compressedId: u32)->OpenDmlIndexHeader fail
{
    if chunk.size < #sizeof(OpenDmlIndexHeader)
    {
        fail InvalidFormatError{"AVI OpenDML index header is truncated"}
    }

    try source.seek(chunk.data)
    var table = try source.readNative!{OpenDmlIndexHeader}()
    table.entryWords = Math.littleEndianToNative(table.entryWords)
    table.count      = Math.littleEndianToNative(table.count)
    table.chunkId    = Math.littleEndianToNative(table.chunkId)
    table.base       = Math.littleEndianToNative(table.base)
    if table.subtype or
       (table.kind != IndexOfIndexes and table.kind != IndexOfChunks) or
       table.entryWords != (table.kind == IndexOfIndexes ? 4 : 2) or
       (table.chunkId != dataId and table.chunkId != compressedId)
    {
        fail InvalidFormatError{"AVI OpenDML index has an unsupported layout"}
    }

    let bytes = cast(u64, table.entryWords) * 4
    if table.count > (chunk.size - #sizeof(OpenDmlIndexHeader)) / bytes
    {
        fail InvalidFormatError{"AVI OpenDML index ends inside a frame entry"}
    }

    return table
}

// Returns the base the offsets of an index are counted from.
//
// Most writers count them from the frame-list identifier and some store absolute stream offsets,
// and nothing in the file says which. The first entry decides: whichever base puts the chunk the
// entry names where the entry claims it is, is the base the file used.
private func probeIndexBase(source: *ByteSource, layout: *const Layout, id: u32, offset: u64)->u64 fail
{
    let movieType = layout.movieLists[0].start - FourCcSize
    if matchesChunkId(source, movieType + offset, id)
    {
        return movieType
    }

    if matchesChunkId(source, offset, id)
    {
        return 0
    }

    fail InvalidFormatError{"AVI index does not point at the frames it describes"}
}

// Reports whether the chunk header at `offset` carries `id`.
//
// A probe past the end of the stream is an answer, not a failure: it says the index counts its
// offsets from somewhere else.
private func matchesChunkId(source: *ByteSource, offset: u64, id: u32)->bool
{
    var probeErrorOutcome: Swag.Error
    var found: #decltype(expect readChunkIdAt(source, offset))
    catch { found = try readChunkIdAt(source, offset) } into probeErrorOutcome
    let probeError = probeErrorOutcome.value()
    return probeError == null and found == id
}

// Returns the identifier of the chunk header at `offset`.
private func readChunkIdAt(source: *ByteSource, offset: u64)->u32 fail
{
    try source.seek(offset)
    return try source.readLittleEndian!{u32}()
}
