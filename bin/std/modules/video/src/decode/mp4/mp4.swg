//! Format: ISO Base Media File Format (MP4/M4V/MOV) decoder component.
//! Supported: Classic sample-table files containing Motion JPEG, MPEG-1, MPEG-2, MPEG-4 Part 2, H.264, H.265, VP9, AV1, ProRes, DNxHD, or VC-1 video, AAC-LC, HE-AAC, AC-3, ALAC, or MPEG Layer II or III audio, and `tx3g` or `wvtt` timed text, and audio-only files. Sound opens alone when no picture codec is supported. The same tracks are read from movie fragments, whose samples may follow classic tables.
//! Not supported: Classic tracks with more than 1,048,576 samples, picture edits at another rate than the movie, movie fragments that go back in time, encrypted media, unsupported sample-entry versions, picture codecs other than Motion JPEG/MPEG-1/MPEG-2/MPEG-4 Part 2/H.264/H.265/VP9/AV1/ProRes/DNxHD/VC-1, and audio codecs other than AAC-LC, HE-AAC, AC-3, ALAC, or MPEG Layers II and III.
//! Role: This file owns box parsing, sample tables, track selection, timestamps, and top-level decoding.
//
#global namespace Mp4

using Core, Core.Errors, Pixel, Audio

// Builds the big-endian value an ISO-BMFF box stores for a four-character identifier.
#[Swag.ConstExpr]
func fourCc(a, b, c, d: u32)->u32 => (a << 24) | (b << 16) | (c << 8) | d

const FileTypeId            = fourCc('f'_u32, 't'_u32, 'y'_u32, 'p'_u32)
const MovieId               = fourCc('m'_u32, 'o'_u32, 'o'_u32, 'v'_u32)
const TrackId               = fourCc('t'_u32, 'r'_u32, 'a'_u32, 'k'_u32)
const TrackHeaderId         = fourCc('t'_u32, 'k'_u32, 'h'_u32, 'd'_u32)
const ParsedEditContainerId = fourCc('e'_u32, 'd'_u32, 't'_u32, 's'_u32)
const ParsedEditListId      = fourCc('e'_u32, 'l'_u32, 's'_u32, 't'_u32)
const ParsedFreeBoxId       = fourCc('f'_u32, 'r'_u32, 'e'_u32, 'e'_u32)
const QuickTimeBrandId      = fourCc('q'_u32, 't'_u32, ' '_u32, ' '_u32)
const WideBoxId             = fourCc('w'_u32, 'i'_u32, 'd'_u32, 'e'_u32)
const MediaDataId           = fourCc('m'_u32, 'd'_u32, 'a'_u32, 't'_u32)
const MediaId               = fourCc('m'_u32, 'd'_u32, 'i'_u32, 'a'_u32)
const MediaHeaderId         = fourCc('m'_u32, 'd'_u32, 'h'_u32, 'd'_u32)
const HandlerId             = fourCc('h'_u32, 'd'_u32, 'l'_u32, 'r'_u32)
const MediaInfoId           = fourCc('m'_u32, 'i'_u32, 'n'_u32, 'f'_u32)
const SampleTableId         = fourCc('s'_u32, 't'_u32, 'b'_u32, 'l'_u32)
const SampleDescriptionId   = fourCc('s'_u32, 't'_u32, 's'_u32, 'd'_u32)
const TimeToSampleId        = fourCc('s'_u32, 't'_u32, 't'_u32, 's'_u32)
const SampleToChunkId       = fourCc('s'_u32, 't'_u32, 's'_u32, 'c'_u32)
const SampleSizeId          = fourCc('s'_u32, 't'_u32, 's'_u32, 'z'_u32)
const ChunkOffsetId         = fourCc('s'_u32, 't'_u32, 'c'_u32, 'o'_u32)
const ChunkOffset64Id       = fourCc('c'_u32, 'o'_u32, '6'_u32, '4'_u32)
const PictureHandlerId      = fourCc('p'_u32, 'i'_u32, 'c'_u32, 't'_u32)
const VideoHandlerId        = fourCc('v'_u32, 'i'_u32, 'd'_u32, 'e'_u32)
const AudioHandlerId        = fourCc('s'_u32, 'o'_u32, 'u'_u32, 'n'_u32)
const ElementaryStreamId    = fourCc('e'_u32, 's'_u32, 'd'_u32, 's'_u32)
const PixelAspectRatioId    = fourCc('p'_u32, 'a'_u32, 's'_u32, 'p'_u32)
const ColorInformationId    = fourCc('c'_u32, 'o'_u32, 'l'_u32, 'r'_u32)
const NclxColorId           = fourCc('n'_u32, 'c'_u32, 'l'_u32, 'x'_u32)
const NclcColorId           = fourCc('n'_u32, 'c'_u32, 'l'_u32, 'c'_u32)
const Mpeg4VisualId         = fourCc('m'_u32, 'p'_u32, '4'_u32, 'v'_u32)
const Mpeg4AudioId          = fourCc('m'_u32, 'p'_u32, '4'_u32, 'a'_u32)
const AlacAudioId           = fourCc('a'_u32, 'l'_u32, 'a'_u32, 'c'_u32)
const Ac3AudioId            = fourCc('a'_u32, 'c'_u32, '-'_u32, '3'_u32)
const Ac3ConfigId           = fourCc('d'_u32, 'a'_u32, 'c'_u32, '3'_u32)

// Descriptors of a sound that are read. A real one takes less than a hundred bytes.
const MaxSoundDescriptorBytes = 64 * 1024_u64

const WaveId = fourCc('w'_u32, 'a'_u32, 'v'_u32, 'e'_u32)

const SyncSampleId           = fourCc('s'_u32, 't'_u32, 's'_u32, 's'_u32)
const CompositionId          = fourCc('c'_u32, 't'_u32, 't'_u32, 's'_u32)
const AvcConfigId            = fourCc('a'_u32, 'v'_u32, 'c'_u32, 'C'_u32)
const HevcConfigId           = fourCc('h'_u32, 'v'_u32, 'c'_u32, 'C'_u32)
const Vp9CodecId             = fourCc('v'_u32, 'p'_u32, '0'_u32, '9'_u32)
const Av1CodecId             = fourCc('a'_u32, 'v'_u32, '0'_u32, '1'_u32)
const Vc1CodecId             = fourCc('v'_u32, 'c'_u32, '-'_u32, '1'_u32)
const Vc1ConfigId            = fourCc('d'_u32, 'v'_u32, 'c'_u32, '1'_u32)
const VpConfigId             = fourCc('v'_u32, 'p'_u32, 'c'_u32, 'C'_u32)
const Av1ConfigId            = fourCc('a'_u32, 'v'_u32, '1'_u32, 'C'_u32)
const FragmentId             = fourCc('m'_u32, 'o'_u32, 'o'_u32, 'f'_u32)
const FragmentRandomAccessId = fourCc('m'_u32, 'f'_u32, 'r'_u32, 'a'_u32)
const FragmentTrackId        = fourCc('t'_u32, 'r'_u32, 'a'_u32, 'f'_u32)
const FragmentTrackHeaderId  = fourCc('t'_u32, 'f'_u32, 'h'_u32, 'd'_u32)
const FragmentDecodeTimeId   = fourCc('t'_u32, 'f'_u32, 'd'_u32, 't'_u32)
const FragmentRunId          = fourCc('t'_u32, 'r'_u32, 'u'_u32, 'n'_u32)
const FragmentDefaultsId     = fourCc('m'_u32, 'v'_u32, 'e'_u32, 'x'_u32)
const TrackDefaultsId        = fourCc('t'_u32, 'r'_u32, 'e'_u32, 'x'_u32)

const JpegCodecIds: [3] u32 = [
    fourCc('j'_u32, 'p'_u32, 'e'_u32, 'g'_u32),
    fourCc('m'_u32, 'j'_u32, 'p'_u32, 'g'_u32),
    fourCc('m'_u32, 'j'_u32, 'p'_u32, 'a'_u32)]

const AvcCodecIds: [2] u32 = [
    fourCc('a'_u32, 'v'_u32, 'c'_u32, '1'_u32),
    fourCc('a'_u32, 'v'_u32, 'c'_u32, '3'_u32)]

// `hvc1` keeps its parameter sets in the sample entry alone; `hev1` may repeat them in the access
// units as well. Both are read the same way, because the decoder accepts either source.
// The Dolby Vision names mean the same two things.
const HevcCodecIds: [4] u32 = [
    fourCc('h'_u32, 'v'_u32, 'c'_u32, '1'_u32),
    fourCc('h'_u32, 'e'_u32, 'v'_u32, '1'_u32),
    fourCc('d'_u32, 'v'_u32, 'h'_u32, '1'_u32),
    fourCc('d'_u32, 'v'_u32, 'h'_u32, 'e'_u32)]

// Avid stores both generations of its codec as a track of plain frames.
const DnxhdCodecIds = [fourCc('A'_u32, 'V'_u32, 'd'_u32, 'n'_u32), fourCc('A'_u32, 'V'_u32, 'd'_u32, 'h'_u32)]

// QuickTime names MPEG video in the sample entry, which then holds no setup headers.
const Mpeg2CodecIds: [4] u32 = [
    fourCc('m'_u32, '2'_u32, 'v'_u32, '1'_u32),
    fourCc('m'_u32, 'p'_u32, '2'_u32, 'v'_u32),
    fourCc('m'_u32, '1'_u32, 'v'_u32, '1'_u32),
    fourCc('m'_u32, 'p'_u32, '1'_u32, 'v'_u32)]

const JpegName       = ".jpg"
const JpegObjectType = 0x6C_u8

// MPEG-4 Part 2, whose setup headers the elementary-stream descriptor holds.
const Mpeg4VisualObjectType = 0x20_u8

// The profiles of MPEG-2 video, from Simple to 4:2:2, and MPEG-1 video.
const FirstMpeg2ObjectType = 0x60_u8
const LastMpeg2ObjectType  = 0x65_u8
const Mpeg1ObjectType      = 0x6A_u8
const BoxHeaderSize        = 8_u64
const FullBoxSize          = 4_u64
const NoFrameIndex         = Swag.U64.Max
const AacFrameSamples      = 1024_u32

// Bound classic sample-table expansion before allocating per-sample metadata.
const MaxClassicSampleCount = 1_048_576_u32

// Reads a numeric `colr` payload. Unsupported encodings and malformed declarations are omitted.
private func readColorDescription(source: *ByteSource, end: u64)->IsoBmffColorDescription fail
{
    var result: #returntype
    let size = end - source.position()
    if size != 10 and size != 11
    {
        return result
    }

    let kind = try source.readBigEndian!{u32}()
    if (size == 10 and kind != NclcColorId) or (size == 11 and kind != NclxColorId)
    {
        return result
    }

    result.primaries = try source.readBigEndian!{u16}()
    result.transfer  = try source.readBigEndian!{u16}()
    result.matrix    = try source.readBigEndian!{u16}()
    if size == 10
    {
        result.kind = .Nclc
        return result
    }

    let flags = try source.readByte()
    if flags & 0x7F
    {
        return {}
    }

    result.kind  = .Nclx
    result.range = flags & 0x80 ? .Full : .Limited
    return result
}

// One bounded box in the stream.
struct Box
{
    kind: u32
    data: u64
    end:  u64
}

internal impl Box
{
    mtd const holds(position: u64)->bool => position >= .data and position < .end
}

// One ISO descriptor nested in an `esds` box.
private struct Descriptor
{
    tag: u8
    end: u64
}

// One compressed frame in the media-data boxes.
struct FrameEntry
{
    offset:      u64
    size:        u64
    fieldOffset: u64     // Where the second field lives when the track stores it as its own sample.
    fieldSize:   u64     // Its size in bytes, or zero.
    description: u32     // Sample entry of the track that describes the frame, from zero.
}

// One complete sample described by a movie fragment.
internal struct FragmentSample
{
    offset:           u64
    size:             u32
    decodeTime:       u64
    presentationTime: s64
    duration:         u32
    isKeyFrame:       bool
}

internal impl FragmentSample
{
    mtd const endTime()->u64 => .decodeTime + .duration
}

// The samples a movie fragment adds to one track.
internal struct FragmentTrackSamples
{
    trackId: u32
    samples: Array!{FragmentSample}
}

private impl FragmentTrackSamples
{
    // Fails on a sample without bytes or duration, which only text may have.
    mtd const checkMediaSamples() fail
    {
        for sample in .samples where not sample.size or not sample.duration
        {
            fail InvalidFormatError{"MP4 fragment sample size or duration is invalid"}
        }
    }
}

// What the samples of a fragmented track share unless their fragment or run says otherwise.
private struct FragmentDefaults
{
    trackId:  u32
    duration: u32
    size:     u32
    flags:    u32
}

// One run of samples sharing a duration.
private struct TimeEntry
{
    sampleCount: u32
    sampleDelta: u32
}

// One change in the mapping from samples to chunks.
private struct ChunkEntry
{
    firstChunk:       u32
    samplesPerChunk:  u32
    descriptionIndex: u32
}

// Tables describing one media track.
struct Track
{
    id:                u32
    codec:             u32
    width:             s32
    height:            s32
    timescale:         u32
    handler:           u32
    times:             Array!{TimeEntry}
    chunks:            Array!{ChunkEntry}
    sizes:             Array!{u32}
    offsets:           Array!{u64}
    syncSamples:       Array!{u32}          // Zero-based sync sample indices; empty means every sample.
    ctsEntries:        Array!{CtsEntry}     // Composition offset runs, empty for decode-order streams.
    videoConfig:       Array!{u8}           // The decoder configuration of a coded track: `avcC`, `hvcC`, `vpcC`, or the headers of its pictures.
    pixelAspectWidth:  u32
    pixelAspectHeight: u32
    displayRotationQuarterTurns: u32
    colorDescription:  IsoBmffColorDescription
    aacConfig:         Array!{u8}     // MPEG-4 AudioSpecificConfig of an AAC track, or the configuration of an ALAC one.
    channelCount:      u32
    sampleRate:        u32
    sampleBits:        u32
    hasDescription:    bool
    isCut:             bool     // The source ends before the samples the chunk table describes.
    isJpeg:            bool
    isAvc:             bool
    isHevc:            bool
    isMpeg2:           bool     // MPEG-2 video, or MPEG-1, which the same decoder reads.
    isMpeg4:           bool     // MPEG-4 Part 2 video.
    isVp9:             bool
    isAv1:             bool
    isVc1:             bool
    isProRes:          bool
    isDnxhd:           bool
    isAac:             bool
    isHeAac:           bool     // AAC that rebuilds its upper bands.
    isMpegAudio:       bool     // MPEG audio, whose frames state the layer.
    mpegLayer:         SoundFileEncoding
    isAc3:             bool
    isAlac:            bool
    editMediaTime:     s64
    editDuration:      u64
    hasSingleEdit:     bool
    editBoxOffset:     u64
    editList:          Box

    fragments: Array!{FragmentSample}     // Samples read from movie fragments, in decoding order.

    hasSignedOffsets:   bool     // Composition offsets are signed in every version of their table.
    hasSyncSampleTable: bool     // Whether the classic sample table explicitly records sync samples.

    properties:           TrackProperties
    infoIndex:            u32     // Entry of the track in the container description.
    textKind:             TimedTextKind
    headerWidth:          u32     // Dimensions the track header states, in whole pixels.
    headerHeight:         u32
    subpictureSetup:      Array!{u8}     // Palette of a DVD subtitle track, as its descriptor stores it.
    textDescriptionCount: u32            // Sample entries of a text track, all of the same kind.

    laterDescriptions: Array!{SampleDescription}     // The sample entries of a picture track after the first one.
    sampleSets:        Array!{Array!{u8}}            // Parameter sets of each entry when the samples use several.
    hasTooManySamples: bool     // The sample tables exceed the limit and were left out.
}

private impl Track
{
    // Whether the track carries a coded picture stream this module decodes across access units,
    // as opposed to the still images a Motion JPEG track stores.
    mtd const isCodedVideo()->bool => .isAvc or .isHevc or .isVp9 or .isAv1 or .isMpeg2 or .isMpeg4 or .isProRes or .isDnxhd or .isVc1

    // Which coded picture format the track names, once it is known to carry one.
    internal mtd const pictureKind()->PictureKind
    {
        switch
        {
        case .isVp9:    return PictureKind.Vp9
        case .isAv1:    return PictureKind.Av1
        case .isVc1:    return PictureKind.Vc1
        case .isHevc:   return PictureKind.Hevc
        case .isMpeg2:  return PictureKind.Mpeg2
        case .isMpeg4:  return PictureKind.Mpeg4
        case .isProRes: return PictureKind.ProRes
        case .isDnxhd:  return PictureKind.Dnxhd
        default:        return PictureKind.Avc
        }
    }
}

// One run of samples sharing a composition-time offset.
private struct CtsEntry
{
    sampleCount: u32
    offset:      s64
}

// Shortens a table of runs to its first `count` samples.
private func trimRuns!{T}(runs: *Array!{T}, count: u64)
{
    var left = count
    for index in runs.count
    {
        let samples = cast(u64, runs[index].sampleCount)
        if samples >= left
        {
            runs[index].sampleCount = cast(u32, left)
            runs.resize(left ? index + 1 : index)
            return
        }

        left -= samples
    }
}

// The packets of a sound track in decoding order.
private struct SoundPackets
{
    packets:         Array!{SoundPacket}
    frameCount:      u64     // Sample frames that all of them decode to.
    maxPacketFrames: u32
}

// What walking the movie metadata found.
internal struct Layout
{
    track:            Track
    audioTracks:      Array!{Track}
    textTracks:       Array!{Track}
    textSampleCount:  u64     // Samples of every kept text track together.
    chapterStarts:    Array!{ChapterStart}     // The chapter list of the movie header.
    trackInfos:       Array!{TrackInfo}
    chapterTrackIds:  Array!{u32}     // Text tracks that other tracks name as their chapters.
    trackIds:         Array!{u32}     // Every declared track, kept or not.
    fragmentDefaults: Array!{FragmentDefaults}
    hasMovie:         bool
    hasVideo:         bool
    hasFragments:     bool
    movieTimescale:   u32
    unsupportedCodec: u32
    lacksDecoder:     bool     // The movie has pictures in `unsupportedCodec` alone, and sound to play.
    fileType:         IsoBmffFileType
}

// Skips the version and flags shared by every full box and returns the version.
internal func readFullBox(source: *ByteSource)->u8 fail
{
    let version = try source.readByte()
    try source.skip(3)
    return version
}

// Takes the setup headers of an MPEG-2 track from its first sample when its sample entry holds
// none: they are repeated in the stream.
private func readMpeg2Setup(source: *ByteSource, samples: [..] const SampleEntry, config: *Array!{u8}) fail
{
    const MaxSetupSize = 64 * 1024_u64
    if not config.isEmpty() or samples.count == 0
    {
        return
    }

    config.resize(Math.min(samples[0].size, MaxSetupSize))
    try source.seek(samples[0].offset)
    try source.readExact(config.toSlice())
    config.resize(Mpeg2.setupHeaders(config.toSlice()).count)
}

// Takes the header of the first frame of a ProRes or DNxHD track, which alone states its geometry in
// full. `maxSize` bytes hold it.
func readFrameSetup(source: *ByteSource, samples: [..] const SampleEntry, maxSize: u64, config: *Array!{u8}) fail
{
    if samples.count
    {
        config.resize(Math.min(samples[0].size, maxSize))
        try source.seek(samples[0].offset)
        try source.readExact(config.toSlice())
    }
}

// Reads an ISO descriptor tag and its base-128 length.
private func readDescriptor(source: *ByteSource, parentEnd: u64)->Descriptor fail
{
    if source.position() >= parentEnd
    {
        fail InvalidFormatError{"MP4 descriptor header runs past its parent descriptor"}
    }

    let tag  = try source.readByte()
    var size = 0_u64
    var complete: bool
    for 4
    {
        if source.position() >= parentEnd
        {
            fail InvalidFormatError{"MP4 descriptor length runs past its parent descriptor"}
        }

        let value = try source.readByte()
        size = (size << 7) | cast(u64, (value & 0x7F))
        if not (value & 0x80)
        {
            complete = true
            break
        }
    }

    if not complete
    {
        fail InvalidFormatError{"MP4 descriptor length exceeds four bytes"}
    }

    if size > parentEnd - source.position()
    {
        fail InvalidFormatError{"MP4 descriptor runs past its parent descriptor"}
    }

    return Descriptor{tag, source.position() + size}
}

// Reads a box header within `parentEnd`.
func readBox(source: *ByteSource, parentEnd: u64)->Box fail
{
    let start = source.position()
    if start > parentEnd or BoxHeaderSize > parentEnd - start
    {
        fail InvalidFormatError{"MP4 box header runs past its parent box"}
    }

    let compactSize = try source.readBigEndian!{u32}()
    let kind        = try source.readBigEndian!{u32}()
    var size        = cast(u64, compactSize)
    if compactSize == 1
    {
        if 8 > parentEnd - source.position()
        {
            fail InvalidFormatError{"MP4 extended box size runs past its parent box"}
        }

        size = try source.readBigEndian!{u64}()
        if size < 16
        {
            fail InvalidFormatError{"MP4 extended box size is smaller than its header"}
        }
    }
    else if not compactSize
    {
        size = parentEnd - start
    }
    else if compactSize < BoxHeaderSize
    {
        fail InvalidFormatError{"MP4 box size is smaller than its header"}
    }

    if size > parentEnd - start
    {
        fail InvalidFormatError{"MP4 box runs past its parent box"}
    }

    return Box{kind, source.position(), start + size}
}

// Whether the box at the current position is media data that runs past the end of the source.
private func isCutMediaData(source: *ByteSource)->bool fail
{
    let start = source.position()
    defer catch source.seek(start) {}
    let compactSize = try source.readBigEndian!{u32}()
    if (try source.readBigEndian!{u32}()) != MediaDataId
    {
        return false
    }

    let size = compactSize == 1 and source.remaining() >= 8 ? try source.readBigEndian!{u64}() : cast(u64, compactSize)
    return size > source.size() - start
}

// Returns a four-character identifier as printable text.
internal func describeId(id: u32)->String
{
    var result: #returntype
    for shift in 4
    {
        let value = cast(u8, ((id >> cast(u32, ((3 - shift) * 8))) & 0xFF))
        result.append(value >= 0x20 and value < 0x7F ? cast(rune, value) : '?'_rune)
    }

    return result
}

// Reads the file-type payload without allowing a diagnostic to change track selection.
internal func readFileType(source: *ByteSource, end: u64)->IsoBmffFileType fail
{
    const FixedBytes = 8_u64
    const BrandBytes = 4_u64
    let start = source.position()
    var result: #returntype
    if start > end or end - start < FixedBytes or (end - start - FixedBytes) % BrandBytes != 0
    {
        return result
    }

    result.majorBrand           = try source.readBigEndian!{u32}()
    result.minorVersion         = try source.readBigEndian!{u32}()
    result.compatibleBrandCount = (end - start - FixedBytes) / BrandBytes
    for index in result.retainedBrandCount()
    {
        result.compatibleBrands[index] = try source.readBigEndian!{u32}()
    }

    result.present = true
    return result
}

impl Layout
{
    // Finds the track that keeps the samples of `trackId`, or null when the movie leaves it out.
    mtd findTrack(trackId: u32)->maybe *Track
    {
        if .track.id == trackId and .track.hasDescription
        {
            return ref .track
        }

        for ref track in .audioTracks where track.id == trackId
        {
            return track
        }

        for ref track in .textTracks where track.id == trackId
        {
            return track
        }

        return null
    }

    mtd const findAudioTrack(trackId: u32)->u64
    {
        for index in .audioTracks.count where .audioTracks[index].id == trackId
        {
            return index
        }

        return Swag.U64.Max
    }

    // Whether complete fragments already hold something to play.
    mtd const hasFragmentSamples()->bool
    {
        if .hasVideo
        {
            return .track.fragments.count != 0
        }

        for ref track in .audioTracks where track.fragments.count
        {
            return true
        }

        return false
    }

    // Moves the samples the movie box describes itself in front of those of its fragments.
    //
    // A writer may keep the first samples in classic tables and fragment only what follows.
    mtd startFragments(source: *ByteSource) fail
    {
        try .track.moveSamplesToFragments(source)
        for ref track in .audioTracks
        {
            try track.moveSamplesToFragments(source)
        }

        for ref track in .textTracks
        {
            catch track.moveSamplesToFragments(source)
            {
                track.textKind = .None
            }
        }
    }

    mtd validateFragmentSample(sample: FragmentSample, box: Box) fail
    {
        if sample.offset < box.data or
           sample.offset > box.end or
           sample.size > box.end - sample.offset
        {
            fail InvalidFormatError{"MP4 fragment sample runs outside its media-data box"}
        }
    }

    // Walks the top-level boxes and keeps the first supported video track plus playable audio.
    mtd parse(source: *ByteSource) fail
    {
        var pending:   Array!{FragmentTrackSamples}
        var hasPending  = false
        var mediaData: Box
        var interrupted = false
        while source.position() < source.size()
        {
            let start     = source.position()
            let remaining = source.size() - start
            if remaining < BoxHeaderSize
            {
                if not .hasFragmentSamples()
                {
                    fail InvalidFormatError{"MP4 stream has a partial box header"}
                }

                interrupted = true
                break
            }

            // The writer patches `moof` when complete and declares `mdat` before its payload.
            // Its optional final `mfra` may also be cut. A partial final box cannot invalidate
            // fragments already indexed.
            if .hasFragmentSamples()
            {
                let declared = try source.readBigEndian!{u32}()
                let kind     = try source.readBigEndian!{u32}()
                try source.seek(start)
                var incomplete = false
                if declared == 1 and
                   (kind == FragmentId or kind == MediaDataId or kind == FragmentRandomAccessId)
                {
                    incomplete = remaining < 16
                    if not incomplete
                    {
                        try source.seek(start + BoxHeaderSize)
                        incomplete = (try source.readBigEndian!{u64}()) > remaining
                    }

                    try source.seek(start)
                }
                else if declared >= BoxHeaderSize and
                        declared > remaining and
                        (kind == FragmentId or kind == MediaDataId or kind == FragmentRandomAccessId)
                {
                    incomplete = true
                }

                if (kind == FragmentId or kind == MediaDataId or kind == FragmentRandomAccessId) and
                   ((kind == FragmentId and not declared) or
                    incomplete)
                {
                    interrupted = true
                    break
                }
            }

            // A download that stopped, or a copy, can end inside the media data its tables describe.
            if .hasMovie and not .hasFragments and (try isCutMediaData(source))
            {
                try .trimToSource(source.size())
                interrupted = true
                break
            }

            let box = try readBox(source, source.size())
            if hasPending and
               box.kind != MediaDataId and
               box.kind != ParsedFreeBoxId and
               box.kind != WideBoxId
            {
                fail InvalidFormatError{"MP4 movie fragment is not followed by media data"}
            }

            switch box.kind
            {
            case FileTypeId:
                if not .fileType.present
                {
                    .fileType = catch readFileType(source, box.end) orelse {}
                }

            case MovieId:
                .hasMovie = true
                try .parseMovie(source, box.end)

            case FragmentId:
                if not .hasMovie or hasPending
                {
                    fail InvalidFormatError{"MP4 movie fragment is out of order"}
                }

                try .checkPictureTrack()
                if not .hasFragments
                {
                    try .startFragments(source)
                    .hasFragments = true
                }

                pending    = try .parseFragments(source, start, box.end)
                hasPending = pending.count != 0

                // QuickTime recordings describe the media data they have just written.
                if hasPending and mediaData.holds(pending[0].samples[0].offset)
                {
                    try .addFragments(ref pending, mediaData)
                    hasPending = false
                }

            case MediaDataId:
                if hasPending
                {
                    try .addFragments(ref pending, box)
                    hasPending = false
                }

                mediaData = box
            }

            try source.seek(box.end)
        }

        if hasPending and not .hasFragmentSamples()
        {
            fail InvalidFormatError{"MP4 movie fragment has no complete media-data box"}
        }

        if not interrupted and not hasPending and source.position() != source.size()
        {
            fail InvalidFormatError{"MP4 stream has trailing bytes outside a box"}
        }

        if not .hasMovie
        {
            fail InvalidFormatError{"MP4 stream has no movie box"}
        }

        if not .hasVideo and .audioTracks.isEmpty()
        {
            fail UnsupportedFormatError{"MP4 file has no playable video or audio track"}
        }

        try .checkPictureTrack()
    }

    // Reads what the movie box declares, without its fragments or anything after it.
    mtd parseTrackList(source: *ByteSource) fail
    {
        while source.position() < source.size()
        {
            let box = try readBox(source, source.size())
            if box.kind == FileTypeId and not .fileType.present
            {
                .fileType = catch readFileType(source, box.end) orelse {}
            }
            else if box.kind == MovieId
            {
                try .parseMovie(source, box.end)
                return
            }

            try source.seek(box.end)
        }

        fail InvalidFormatError{"MP4 stream has no movie box"}
    }

    // Leaves out the pictures of a movie when this module decodes none of them and has sound to
    // play. Fails when it has none.
    mtd checkPictureTrack() fail
    {
        if not .hasVideo or .track.hasDescription
        {
            return
        }

        if .unsupportedCodec and not .audioTracks.isEmpty()
        {
            .hasVideo     = false
            .lacksDecoder = true
            return
        }

        try .refusePictures()
    }

    // Fails with the reason the pictures cannot be decoded.
    mtd const refusePictures() fail
    {
        if .unsupportedCodec
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the MP4 '%' video codec", describeId(.unsupportedCodec)))}
        }

        fail InvalidFormatError{"MP4 video track has no sample description"}
    }

    // Leaves out the samples that a source cut short does not hold any more.
    private mtd trimToSource(sourceSize: u64) fail
    {
        try .track.trimToSource(sourceSize)
        for ref track in .audioTracks
        {
            try track.trimToSource(sourceSize)
        }

        for ref track in .textTracks
        {
            try track.trimToSource(sourceSize)
        }

        for index in reversed(.audioTracks.count) where .audioTracks[index].sizes.isEmpty()
        {
            .audioTracks.removeAtOrdered(index)
        }

        for index in reversed(.textTracks.count) where .textTracks[index].sizes.isEmpty()
        {
            .textTracks.removeAtOrdered(index)
        }
    }

    // Takes the samples of one movie fragment, all stored in `mediaData`.
    mtd addFragments(fragments: *Array!{FragmentTrackSamples}, mediaData: Box) fail
    {
        for ref fragment in deref fragments
        {
            try .addFragment(fragment, mediaData)
        }

        fragments.clear()
    }

    private mtd addFragment(fragment: *const FragmentTrackSamples, mediaData: Box) fail
    {
        for sample in fragment.samples
        {
            try .validateFragmentSample(sample, mediaData)
        }

        let track = .findTrack(fragment.trackId)
        if not track
        {
            if not Slice.contains(.trackIds.toSlice(), fragment.trackId)
            {
                fail UnsupportedFormatError{"MP4 fragment refers to an unsupported track"}
            }

            return
        }

        if track.textKind == .None
        {
            try fragment.checkMediaSamples()
        }

        let isPicture = track == ref .track
        if isPicture and track.fragments.isEmpty() and not fragment.samples[0].isKeyFrame
        {
            fail InvalidFormatError{"MP4 fragmented video must start with a key frame"}
        }

        // A recorder can cut a fragment short and write its end again in the next one, which then
        // replaces the pictures from its own start.
        if isPicture and fragment.samples[0].isKeyFrame
        {
            track.dropFragmentSamplesFrom(fragment.samples[0].decodeTime)
        }

        for sample in fragment.samples
        {
            if track.fragments.count and sample.decodeTime < track.fragments.back().endTime()
            {
                // Sound and text that go back repeat what the track already holds.
                if sample.decodeTime <= track.fragments.back().decodeTime
                {
                    if isPicture
                    {
                        fail InvalidFormatError{"MP4 fragment decode times overlap"}
                    }

                    continue
                }
            }

            try track.addFragmentSample(sample)
        }
    }

    // Walks every track in a movie box.
    mtd parseMovie(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == TrackId
            {
                var candidate: Track
                candidate.hasSignedOffsets = .fileType.majorBrand == QuickTimeBrandId
                try candidate.parse(source, box.end)
                candidate.foldNegativeOffsets()
                if candidate.hasTooManySamples and
                   candidate.isDecodedSound()
                {
                    fail UnsupportedFormatError{"MP4 sample count exceeds the supported range"}
                }

                .trackIds.add(candidate.id)
                .describeTrack(ref candidate)
                if candidate.handler == VideoHandlerId or candidate.handler == PictureHandlerId
                {
                    .hasVideo = true
                    let isDecoded = candidate.hasDescription and (candidate.isJpeg or candidate.isCodedVideo())
                    .markPlayable(ref candidate, isDecoded)
                    if isDecoded and not .track.hasDescription
                    {
                        .track = #move candidate
                    }
                    else if not .unsupportedCodec
                    {
                        .unsupportedCodec = candidate.codec
                    }
                }
                else if candidate.handler == AudioHandlerId and
                        candidate.hasDescription and
                        candidate.isDecodedSound()
                {
                    .markPlayable(ref candidate, true)
                    .audioTracks.add(#move candidate)
                }
                else if candidate.textKind != .None
                {
                    // QuickTime text is read for chapters alone.
                    .markPlayable(ref candidate, candidate.textKind != .QuickTime)
                    .addTextTrack(ref candidate)
                }
            }
            else if box.kind == UserDataId and .chapterStarts.isEmpty()
            {
                .chapterStarts = catch readChapterStarts(source, box.end) orelse {}
            }
            else if box.kind == FragmentDefaultsId
            {
                try .parseFragmentDefaults(source, box.end)
            }
            else if box.kind == MovieHeaderId
            {
                let version = try readFullBox(source)
                if version > 1
                {
                    fail UnsupportedFormatError{"MP4 movie-header version is unsupported"}
                }

                let prefix = version == 1 ? 16_u64 : 8_u64
                if box.end - source.position() < prefix + 4
                {
                    fail InvalidFormatError{"MP4 movie header has no timescale"}
                }

                try source.skip(prefix)
                .movieTimescale = try source.readBigEndian!{u32}()
            }

            try source.seek(box.end)
        }
    }

    // Reads the sample defaults the movie declares for each of its fragmented tracks.
    mtd parseFragmentDefaults(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == TrackDefaultsId
            {
                const DefaultsSize = 24_u64
                if box.end - source.position() < DefaultsSize
                {
                    fail InvalidFormatError{"MP4 fragment track defaults are truncated"}
                }

                discard try readFullBox(source)
                let trackId = try source.readBigEndian!{u32}()
                try checkFragmentDescription(try source.readBigEndian!{u32}())
                .fragmentDefaults.add({trackId, try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}()})
            }

            try source.seek(box.end)
        }
    }

    // Reads the samples of the only track of a movie fragment.
    mtd parseFragment(source: *ByteSource, start, end: u64)->FragmentTrackSamples fail
    {
        var tracks = try .parseFragments(source, start, end)
        if tracks.count > 1
        {
            fail UnsupportedFormatError{"MP4 packet reading supports one track per movie fragment"}
        }

        if tracks.isEmpty()
        {
            fail InvalidFormatError{"MP4 movie fragment lacks a complete video run"}
        }

        try tracks[0].checkMediaSamples()
        return #move tracks[0]
    }

    // Reads the samples a movie fragment adds to its tracks. A track it leaves empty is left out.
    mtd parseFragments(source: *ByteSource, start, end: u64)->Array!{FragmentTrackSamples} fail
    {
        var result: #returntype
        var found = false

        // A track that names no data origin is counted from the end of the track before it.
        var origin = start
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == FragmentTrackId
            {
                var fragment = try .parseFragmentTrack(source, start, box.end, ref origin)
                found = true
                if fragment.samples.count
                {
                    result.add(#move fragment)
                }
            }

            try source.seek(box.end)
        }

        if source.position() != end
        {
            fail InvalidFormatError{"MP4 movie fragment ends with a partial box"}
        }

        if not found
        {
            fail InvalidFormatError{"MP4 movie fragment has no track run"}
        }

        return result
    }

    // Reads the runs of one track, and moves `origin` past the last of them.
    mtd parseFragmentTrack(source: *ByteSource, start, end: u64, origin: *u64)->FragmentTrackSamples fail
    {
        var hasHeader = false
        var hasTime   = false
        var result:     #returntype
        var shared:     FragmentDefaults
        var decodeTime: u64

        // Data offsets count from here. A run without one follows the run before it.
        var base   = deref origin
        var offset = base
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            switch box.kind
            {
            case FragmentTrackHeaderId:
                if hasHeader
                {
                    fail InvalidFormatError{"MP4 fragment track header is incomplete or repeated"}
                }

                shared    = try .readFragmentHeader(source, start, box.end, ref base)
                offset    = base
                hasHeader = true

            case FragmentDecodeTimeId:
                if hasTime or box.end - source.position() < 8
                {
                    fail InvalidFormatError{"MP4 fragment decode time is incomplete or repeated"}
                }

                let version = try readFullBox(source)
                if version > 1
                {
                    fail UnsupportedFormatError{"MP4 fragment decode-time version is unsupported"}
                }

                if version == 1 and box.end - source.position() < 8
                {
                    fail InvalidFormatError{"MP4 fragment decode time is incomplete or repeated"}
                }

                decodeTime = version == 1 ? try source.readBigEndian!{u64}() : cast(u64, try source.readBigEndian!{u32}())
                hasTime    = true

            case FragmentRunId:
                if not hasHeader
                {
                    fail InvalidFormatError{"MP4 movie fragment lacks a complete video run"}
                }

                // Without a time of its own, a fragment follows the samples its track already has.
                if not hasTime
                {
                    let track = .findTrack(shared.trackId)
                    decodeTime = track and track.fragments.count ? track.fragments.back().endTime() : 0
                    hasTime    = true
                }

                try readFragmentRun(source, box.end, ref shared, base, ref offset, ref decodeTime, ref result.samples, .fileType.majorBrand == QuickTimeBrandId)
            }

            try source.seek(box.end)
        }

        if source.position() != end
        {
            fail InvalidFormatError{"MP4 track fragment ends with a partial box"}
        }

        if not hasHeader
        {
            fail InvalidFormatError{"MP4 movie fragment lacks a complete video run"}
        }

        deref origin   = offset
        result.trackId = shared.trackId
        return result
    }

    // Reads which track a fragment extends and what its samples share. An explicit data origin replaces `base`.
    mtd readFragmentHeader(source: *ByteSource, start, end: u64, base: *u64)->FragmentDefaults fail
    {
        const HasDataOrigin         = 0x01_u32
        const HasDescription        = 0x02_u32
        const HasDuration           = 0x08_u32
        const HasSize               = 0x10_u32
        const HasFlags              = 0x20_u32
        const IsEmpty               = 0x0001_0000_u32
        const StartsAtMovieFragment = 0x0002_0000_u32
        if end - source.position() < 8
        {
            fail InvalidFormatError{"MP4 fragment track header is incomplete or repeated"}
        }

        let header = try source.readBigEndian!{u32}()
        let track  = try source.readBigEndian!{u32}()
        if not track or
           header & ~(HasDataOrigin |
                      HasDescription |
                      HasDuration |
                      HasSize |
                      HasFlags |
                      IsEmpty |
                      StartsAtMovieFragment) != 0
        {
            fail UnsupportedFormatError{"MP4 fragment track header is unsupported"}
        }

        let fields = Swag.countOnes(header & (HasDescription | HasDuration | HasSize | HasFlags)) + (header & HasDataOrigin ? 2_u32 : 0)
        if end - source.position() < cast(u64, fields) * 4
        {
            fail InvalidFormatError{"MP4 fragment track header is incomplete or repeated"}
        }

        var result = FragmentDefaults{trackId: track}
        for defaults in .fragmentDefaults where defaults.trackId == track
        {
            result = defaults
        }

        if header & StartsAtMovieFragment
        {
            deref base = start
        }

        if header & HasDataOrigin
        {
            deref base = try source.readBigEndian!{u64}()
        }

        if header & HasDescription
        {
            try checkFragmentDescription(try source.readBigEndian!{u32}())
        }

        if header & HasDuration
        {
            result.duration = try source.readBigEndian!{u32}()
        }

        if header & HasSize
        {
            result.size = try source.readBigEndian!{u32}()
        }

        if header & HasFlags
        {
            result.flags = try source.readBigEndian!{u32}()
        }

        return result
    }
}

// Tracks keep the first of their sample descriptions, which fragments number from one.
private func checkFragmentDescription(index: u32) fail
{
    if index != 1
    {
        fail UnsupportedFormatError{"MP4 fragment uses another sample description than the first one"}
    }
}

// Appends the samples of one track run, and leaves `offset` and `decodeTime` at its end.
private func readFragmentRun(source: *ByteSource, end: u64, shared: *const FragmentDefaults, base: u64, offset, decodeTime: *u64, samples: *Array!{FragmentSample}, hasSignedOffsets: bool) fail
{
    const HasDataOffset  = 0x0001_u32
    const HasFirstFlags  = 0x0004_u32
    const HasDuration    = 0x0100_u32
    const HasSize        = 0x0200_u32
    const HasFlags       = 0x0400_u32
    const HasComposition = 0x0800_u32
    const NonSyncSample  = 0x0001_0000_u32
    const MaxSamples     = 65_536_u64
    if end - source.position() < 8
    {
        fail InvalidFormatError{"MP4 fragment run is incomplete"}
    }

    let header  = try source.readBigEndian!{u32}()
    let version = header >> 24
    let fields  = header & 0x00FF_FFFF
    if version > 1 or fields & ~(HasDataOffset | HasFirstFlags | HasDuration | HasSize | HasFlags | HasComposition) != 0
    {
        fail UnsupportedFormatError{"MP4 fragment sample fields are unsupported"}
    }

    let count = try source.readBigEndian!{u32}()
    if not count or samples.count + count > MaxSamples
    {
        fail UnsupportedFormatError{"MP4 fragment sample count is outside the supported range"}
    }

    let leading   = Swag.countOnes(fields & (HasDataOffset | HasFirstFlags))
    let perSample = Swag.countOnes(fields & (HasDuration | HasSize | HasFlags | HasComposition))
    if (cast(u64, count) * perSample + leading) * 4 > end - source.position()
    {
        fail InvalidFormatError{"MP4 fragment run has incomplete samples"}
    }

    if fields & HasDataOffset
    {
        let displacement = cast #bit(s32, try source.readBigEndian!{u32}())
        if displacement < 0 or cast(u64, displacement) > Swag.U64.Max - base
        {
            fail InvalidFormatError{"MP4 fragment sample offset is invalid"}
        }

        deref offset = base + cast(u64, displacement)
    }

    let firstFlags = fields & HasFirstFlags ? try source.readBigEndian!{u32}() : shared.flags
    samples.reserve(samples.count + count)
    for index in count
    {
        let duration = fields & HasDuration ? try source.readBigEndian!{u32}() : shared.duration
        let size     = fields & HasSize ? try source.readBigEndian!{u32}() : shared.size
        let flags    = fields & HasFlags ? try source.readBigEndian!{u32}() : (index ? shared.flags : firstFlags)
        let stored   = fields & HasComposition ? try source.readBigEndian!{u32}() : 0_u32
        if size > Swag.U64.Max - deref offset
        {
            fail InvalidFormatError{"MP4 fragment sample size or duration is invalid"}
        }

        if deref decodeTime > cast(u64, Swag.S64.Max)
        {
            fail UnsupportedFormatError{"MP4 fragment decode time exceeds the supported range"}
        }

        // Version 0 makes composition offsets unsigned, except in QuickTime files.
        let composition = version or hasSignedOffsets ? cast(s64, cast #bit(s32, stored)) : cast(s64, stored)
        let decode      = cast(s64, deref decodeTime)
        if (composition < 0 and -composition > decode) or
           (composition > 0 and decode > Swag.S64.Max - composition)
        {
            fail InvalidFormatError{"MP4 fragment presentation time is outside the supported range"}
        }

        samples.add({deref offset, size, deref decodeTime, decode + composition, duration, (flags & NonSyncSample) == 0})
        deref offset     += size
        deref decodeTime += duration
    }
}

impl Track
{
    // Reads the media hierarchy of one track.
    #[Swag.Propagate]
    mtd parse(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let boxStart = source.position()
            let box      = readBox(source, end)
            .properties.observe(source, box)
            switch box.kind
            {
            case TrackHeaderId:
                .parseTrackHeader(source, box.end)

            case ParsedEditContainerId:
                .parseEdits(source, box.end)
                if .hasSingleEdit and box.end - boxStart == 44
                {
                    .editBoxOffset = boxStart
                }

            case ParsedFreeBoxId:
                if box.end - boxStart == 44
                {
                    let childSize = source.readBigEndian!{u32}()
                    let childKind = source.readBigEndian!{u32}()
                    if childSize == 36 and childKind == ParsedEditListId
                    {
                        .editBoxOffset = boxStart
                    }
                }

            case MediaId:
                .parseMedia(source, box.end)
            }

            source.seek(box.end)
        }
    }

    mtd parseEdits(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == ParsedEditListId
            {
                .editList = box
                if box.end - source.position() < 8
                {
                    fail InvalidFormatError{"MP4 edit list is truncated"}
                }

                let version = try readFullBox(source)
                let count   = try source.readBigEndian!{u32}()
                if version == 0 and count == 1 and box.end - source.position() >= 12
                {
                    let duration  = try source.readBigEndian!{u32}()
                    let mediaTime = cast #bit(s32, (try source.readBigEndian!{u32}()))
                    let rate      = try source.readBigEndian!{u32}()
                    if mediaTime >= 0 and rate == 0x0001_0000 and duration
                    {
                        .editDuration  = duration
                        .editMediaTime = mediaTime
                        .hasSingleEdit = true
                    }
                }
                else if version == 1 and count == 1 and box.end - source.position() >= 20
                {
                    let duration  = try source.readBigEndian!{u64}()
                    let mediaTime = try source.readBigEndian!{u64}()
                    let rate      = try source.readBigEndian!{u32}()
                    if mediaTime <= cast(u64, Swag.S64.Max) and rate == 0x0001_0000 and duration
                    {
                        .editDuration  = duration
                        .editMediaTime = cast(s64, mediaTime)
                        .hasSingleEdit = true
                    }
                }
            }

            try source.seek(box.end)
        }
    }

    mtd parseTrackHeader(source: *ByteSource, end: u64) fail
    {
        if end - source.position() < 4
        {
            fail InvalidFormatError{"MP4 track header is truncated"}
        }

        let version = try readFullBox(source)
        if version > 1
        {
            fail UnsupportedFormatError{"MP4 track-header version is unsupported"}
        }

        let prefix = version == 1 ? 16_u64 : 8_u64
        if end - source.position() < prefix + 4
        {
            fail InvalidFormatError{"MP4 track header has no track identifier"}
        }

        try source.skip(prefix)
        .id = try source.readBigEndian!{u32}()
        .displayRotationQuarterTurns = 0

        // Skip the reserved word, duration, reserved pair, layer, alternate group, volume and
        // final reserved short to reach the display matrix. Older or minimal headers stay usable.
        let matrixOffset = version == 1 ? 28_u64 : 24_u64
        if end - source.position() < matrixOffset + 36
        {
            return
        }

        try source.skip(matrixOffset)
        let a = try source.readBigEndian!{u32}()
        let b = try source.readBigEndian!{u32}()
        let u = try source.readBigEndian!{u32}()
        let c = try source.readBigEndian!{u32}()
        let d = try source.readBigEndian!{u32}()
        let v = try source.readBigEndian!{u32}()
        try source.skip(8)
        let w = try source.readBigEndian!{u32}()
        if end - source.position() >= 8
        {
            .headerWidth  = (try source.readBigEndian!{u32}()) >> 16
            .headerHeight = (try source.readBigEndian!{u32}()) >> 16
        }

        if u or v or w != 0x4000_0000
        {
            return
        }

        // Only a pure quarter turn in the 16.16 part is supported. Positioning the track in the
        // movie canvas is separate from drawing its picture upright.
        const One      = 0x0001_0000_u32
        const MinusOne = 0xFFFF_0000_u32
        switch
        {
        case not a and b == One and c == MinusOne and not d:      .displayRotationQuarterTurns = 1
        case a == MinusOne and not b and not c and d == MinusOne: .displayRotationQuarterTurns = 2
        case not a and b == MinusOne and c == One and not d:      .displayRotationQuarterTurns = 3
        }
    }

    mtd parseMedia(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            try .properties.observe(source, box)
            switch box.kind
            {
            case MediaHeaderId:
                try .parseMediaHeader(source, box.end)

            case HandlerId:
                try .parseHandler(source, box.end)

            case MediaInfoId:
                if .handler == VideoHandlerId or
                   .handler == PictureHandlerId or
                   .handler == AudioHandlerId
                {
                    try .parseMediaInfo(source, box.end)
                }
                else if .isTextHandler()
                {
                    // Text accompanies the pictures: one that cannot be indexed is not offered.
                    catch .parseMediaInfo(source, box.end)
                    {
                        .textKind = .None
                    }
                }
            }

            try source.seek(box.end)
        }
    }

    mtd parseMediaHeader(source: *ByteSource, end: u64) fail
    {
        if FullBoxSize > end - source.position()
        {
            fail InvalidFormatError{"MP4 media header is truncated"}
        }

        let version = try readFullBox(source)
        switch version
        {
        case 0:
            if 16 > end - source.position()
            {
                fail InvalidFormatError{"MP4 media header is truncated"}
            }

            try source.skip(8)
            .timescale = try source.readBigEndian!{u32}()
            try source.skip(4)

        case 1:
            if 28 > end - source.position()
            {
                fail InvalidFormatError{"MP4 media header is truncated"}
            }

            try source.skip(16)
            .timescale = try source.readBigEndian!{u32}()
            try source.skip(8)

        default:
            fail UnsupportedFormatError{"video decoder does not support this MP4 media-header version"}
        }

        if not .timescale
        {
            fail InvalidFormatError{"MP4 video track has a zero timescale"}
        }
    }

    #[Swag.Propagate]
    mtd parseHandler(source: *ByteSource, end: u64) fail
    {
        if 12 > end - source.position()
        {
            fail InvalidFormatError{"MP4 handler box is truncated"}
        }

        discard readFullBox(source)
        source.skip(4)
        .handler = source.readBigEndian!{u32}()
    }

    #[Swag.Propagate]
    mtd parseMediaInfo(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = readBox(source, end)
            if box.kind == SampleTableId
            {
                .parseSampleTable(source, box.end)
            }

            source.seek(box.end)
        }
    }

    #[Swag.Propagate]
    mtd parseSampleTable(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = readBox(source, end)
            switch box.kind
            {
            case SampleDescriptionId: .parseSampleDescription(source, box.end)
            case TimeToSampleId:      .parseTimeToSample(source, box.end)
            case SampleToChunkId:     .parseSampleToChunk(source, box.end)
            case SampleSizeId:        .parseTrackSizes(source, box.end)
            case ChunkOffsetId:       .parseChunkOffsets(source, box.end, false)
            case ChunkOffset64Id:     .parseChunkOffsets(source, box.end, true)
            case SyncSampleId:        .parseSyncSamples(source, box.end)
            case CompositionId:       .parseCompositionOffsets(source, box.end)
            }

            source.seek(box.end)
        }
    }

    mtd parseSampleDescription(source: *ByteSource, end: u64) fail
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-description box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if not count
        {
            fail InvalidFormatError{"MP4 video track has no sample description"}
        }

        if .isTextHandler()
        {
            try .parseTextDescription(source, count, end)
            return
        }

        let entry = try readBox(source, end)
        if .handler == AudioHandlerId
        {
            try .parseAudioDescription(source, entry)
            return
        }

        try .parsePictureEntry(source, entry)
        try source.seek(entry.end)
        try .parseLaterDescriptions(source, count - 1, end)
    }

    // Reads one sample entry of a picture track and the decoder configuration it holds.
    internal mtd parsePictureEntry(source: *ByteSource, entry: Box) fail
    {
        if 28 > entry.end - entry.data
        {
            fail InvalidFormatError{"MP4 visual sample entry is truncated"}
        }

        .codec = entry.kind
        try source.seek(entry.data + 24)
        .width          = cast(s32, (try source.readBigEndian!{u16}()))
        .height         = cast(s32, (try source.readBigEndian!{u16}()))
        .hasDescription = true
        if .width <= 0 or .height <= 0
        {
            fail InvalidFormatError{"MP4 video track needs positive frame dimensions"}
        }

        .isJpeg   = Slice.contains(JpegCodecIds, .codec)
        .isMpeg2  = Slice.contains(Mpeg2CodecIds, .codec)
        .isProRes = ProRes.codecName(.codec) != null
        .isDnxhd  = Slice.contains(DnxhdCodecIds, .codec)
        if .codec == Mpeg4VisualId
        {
            let objectType = try .parseMpeg4VisualDescription(source, entry)
            .isJpeg  = objectType == JpegObjectType
            .isMpeg2 = (objectType >= FirstMpeg2ObjectType and objectType <= LastMpeg2ObjectType) or
                       objectType == Mpeg1ObjectType
            .isMpeg4 = objectType == Mpeg4VisualObjectType and .videoConfig.count != 0
        }

        if .isJpeg or .isMpeg2 or .isMpeg4 or .isProRes or .isDnxhd
        {
            try .parseStillSampleProperties(source, entry)
        }

        if Slice.contains(AvcCodecIds, .codec)
        {
            .isAvc = try .parseCodecConfiguration(source, entry, AvcConfigId)
        }

        if Slice.contains(HevcCodecIds, .codec)
        {
            .isHevc = try .parseCodecConfiguration(source, entry, HevcConfigId)
        }

        if .codec == Vp9CodecId
        {
            .isVp9 = try .parseCodecConfiguration(source, entry, VpConfigId)
            if not .isVp9
            {
                fail InvalidFormatError{"MP4 VP9 sample entry has no decoder configuration"}
            }
        }

        if .codec == Vc1CodecId
        {
            // The headers follow seven bytes that repeat what they say, SMPTE RP 2025.
            .isVc1 = try .parseCodecConfiguration(source, entry, Vc1ConfigId)
            if not .isVc1
            {
                fail InvalidFormatError{"MP4 VC-1 sample entry has no decoder configuration"}
            }
        }

        if .codec == Av1CodecId
        {
            .isAv1 = try .parseCodecConfiguration(source, entry, Av1ConfigId)
            if not .isAv1
            {
                fail InvalidFormatError{"MP4 AV1 sample entry has no decoder configuration"}
            }
        }
    }

    // An entry without a configuration record of its own only needs its visual properties read.
    mtd parseStillSampleProperties(source: *ByteSource, entry: Box) fail
    {
        const VisualSampleEntrySize = 78_u64
        var position = entry.data + VisualSampleEntrySize
        while position + BoxHeaderSize <= entry.end
        {
            try source.seek(position)
            let child = try readBox(source, entry.end)
            try .parseVisualProperty(source, child)
            position = child.end
        }
    }

    mtd parseVisualProperty(source: *ByteSource, child: Box) fail
    {
        if child.kind == PixelAspectRatioId
        {
            if child.end - child.data < 8
            {
                fail InvalidFormatError{"MP4 pixel-aspect-ratio box is truncated"}
            }

            // A zero ratio states nothing, and the one of the stream then applies.
            let width  = try source.readBigEndian!{u32}()
            let height = try source.readBigEndian!{u32}()
            if width and height
            {
                .pixelAspectWidth  = width
                .pixelAspectHeight = height
            }
        }
        else if child.kind == ColorInformationId and .colorDescription.kind == .None
        {
            .colorDescription = try readColorDescription(source, child.end)
        }
    }

    // Returns whether the description names a sound that std/audio decodes.
    mtd const isDecodedSound()->bool => .isAac or .isMpegAudio or .isAc3 or .isAlac

    // Reads an audio sample entry and locates the configuration of its decoder.
    mtd parseAudioDescription(source: *ByteSource, entry: Box) fail
    {
        const AudioSampleEntrySize = 28_u64
        if AudioSampleEntrySize > entry.end - entry.data
        {
            fail InvalidFormatError{"MP4 audio sample entry is truncated"}
        }

        .codec = entry.kind
        try source.seek(entry.data + 8)
        let version = try source.readBigEndian!{u16}()
        try source.skip(6)
        .channelCount = try source.readBigEndian!{u16}()
        .sampleBits   = try source.readBigEndian!{u16}()
        try source.skip(4)
        .sampleRate     = try source.readBigEndian!{u32}() >> 16
        .hasDescription = true
        if .codec != AlacAudioId and (not .channelCount or not .sampleRate)
        {
            fail InvalidFormatError{"MP4 audio track needs channels and a sample rate"}
        }

        // A track whose sound is not decoded in any case leaves the pictures readable.
        if .codec != Mpeg4AudioId and .codec != Ac3AudioId and .codec != AlacAudioId
        {
            return
        }

        var childStart = entry.data + AudioSampleEntrySize
        switch version
        {
        case 0:
            break

        case 1:
            childStart += 16

        case 2:

            // QuickTime puts fixed values in the fields above, and the real ones after them.
            const LongEntrySize = 64_u64
            if LongEntrySize > entry.end - entry.data
            {
                fail InvalidFormatError{"MP4 audio sample entry is truncated"}
            }

            let size     = try source.readBigEndian!{u32}()
            let rate     = cast #bit(f64, try source.readBigEndian!{u64}())
            let channels = try source.readBigEndian!{u32}()
            if size < BoxHeaderSize + LongEntrySize or
               not (rate >= 1 and rate <= cast(f64, Swag.S32.Max)) or
               not channels
            {
                fail InvalidFormatError{"MP4 audio track needs channels and a sample rate"}
            }

            .sampleRate   = cast(u32, Math.round(rate))
            .channelCount = channels
            childStart    = entry.data + size - BoxHeaderSize

        default:
            fail UnsupportedFormatError{"video decoder does not support this MP4 audio sample-entry version"}
        }

        if childStart > entry.end
        {
            fail InvalidFormatError{"MP4 audio sample entry is truncated"}
        }

        if .codec == Mpeg4AudioId
        {
            try .parseAudioChildren(source, childStart, entry.end)
        }
        else if .codec == Ac3AudioId
        {
            try .parseAc3AudioDescription(source, childStart, entry.end)
        }
        else if .codec == AlacAudioId
        {
            try .parseAlacDescription(source, childStart, entry.end)
        }
    }

    // Reads the configuration of an ALAC track, which QuickTime keeps in a `wave` box, alone or in boxes.
    //
    // The entry cannot state a rate above 65,535 Hz, and names 16 bits for any width, so the
    // configuration replaces what it says.
    mtd parseAlacDescription(source: *ByteSource, start, end: u64) fail
    {
        var position = start
        while position + BoxHeaderSize <= end
        {
            try source.seek(position)
            let child = try readBox(source, end)
            position = child.end
            if child.kind != WaveId and child.kind != AlacAudioId
            {
                continue
            }

            if child.kind == AlacAudioId
            {
                if FullBoxSize > child.end - child.data
                {
                    fail InvalidFormatError{"MP4 ALAC configuration is truncated"}
                }

                discard try readFullBox(source)
            }

            var record: Array!{u8}
            record.resize(Math.min(child.end - source.position(), MaxSoundDescriptorBytes))
            try source.readExact(record.toSlice())
            var format = try Audio.alacFormat(record.toSlice())
            .sampleRate   = format.sampleRate
            .channelCount = format.channels
            .sampleBits   = format.sampleBits
            .aacConfig    = #move format.decoderConfig
            .isAlac       = true
            return
        }
    }

    // AC-3 sync frames carry their own decoder state; `dac3` establishes the MP4 sample entry.
    mtd parseAc3AudioDescription(source: *ByteSource, start, end: u64) fail
    {
        var position = start
        while position + BoxHeaderSize <= end
        {
            try source.seek(position)
            let child = try readBox(source, end)
            if child.kind == Ac3ConfigId
            {
                if child.end - child.data != 3
                {
                    fail InvalidFormatError{"MP4 AC-3 decoder configuration must contain three bytes"}
                }

                .isAc3 = true
                return
            }

            position = child.end
        }

        fail InvalidFormatError{"MP4 AC-3 sample entry has no decoder configuration"}
    }

    // Recursively searches the sample entry and its QuickTime `wave` wrapper for `esds`.
    mtd parseAudioChildren(source: *ByteSource, start, end: u64) fail
    {
        var position = start
        while position + BoxHeaderSize <= end
        {
            try source.seek(position)
            let child = try readBox(source, end)
            if child.kind == ElementaryStreamId
            {
                try .parseAudioElementaryStreamDescriptor(source, child.end)
                return
            }

            // The children of a `wave` box come next, and then the boxes after it.
            position = child.kind == WaveId ? child.data : child.end
        }
    }

    // Reads an MPEG-4 systems descriptor and retains an AAC AudioSpecificConfig.
    #[Swag.Propagate]
    mtd parseAudioElementaryStreamDescriptor(source: *ByteSource, end: u64) fail
    {
        if FullBoxSize > end - source.position()
        {
            fail InvalidFormatError{"MP4 elementary-stream box is truncated"}
        }

        discard readFullBox(source)
        var bytes: Array!{u8}
        bytes.resize(Math.min(end - source.position(), MaxSoundDescriptorBytes))
        source.readExact(bytes.toSlice())
        var descriptor = Audio.readElementaryStreamDescriptor(bytes.toSlice())
        switch descriptor.objectType
        {
        case Audio.Mpeg4AudioObjectType:
            .aacConfig = #move descriptor.decoderConfig
            .isAac     = true

        // std/audio checks the frame headers while building the packet index.
        case Audio.Mpeg2AudioObjectType, Audio.Mpeg1AudioObjectType:
            .isMpegAudio = true
        }
    }

    // Locates and keeps the decoder configuration record of a coded visual sample entry.
    mtd parseCodecConfiguration(source: *ByteSource, entry: Box, kind: u32)->bool fail
    {
        const VisualSampleEntrySize = 78_u64
        var position = entry.data + VisualSampleEntrySize
        var found    = false
        while position + BoxHeaderSize <= entry.end
        {
            try source.seek(position)
            let child = try readBox(source, entry.end)
            if child.kind == kind
            {
                let size = child.end - child.data
                .videoConfig.resize(size)
                try source.readExact(.videoConfig.toSlice())
                found = true
            }
            else
            {
                try .parseVisualProperty(source, child)
            }

            position = child.end
        }

        return found
    }

    // Reads the sync sample table, converting indices to zero-based sample numbers.
    mtd parseSyncSamples(source: *ByteSource, end: u64) fail
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sync-sample box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if cast(u64, count) * 4 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sync-sample table is truncated"}
        }

        if count > MaxClassicSampleCount
        {
            fail InvalidFormatError{"MP4 sync-sample table exceeds the supported sample count"}
        }

        .hasSyncSampleTable = true
        .syncSamples.reserve(count)
        var previous = 0_u32
        for count
        {
            let number = try source.readBigEndian!{u32}()
            if number <= previous
            {
                fail InvalidFormatError{"MP4 sync-sample numbers are not strictly increasing"}
            }

            .syncSamples.add(number - 1)
            previous = number
        }
    }

    // Reads the composition offset table.
    // Reads the offsets of an unsigned table as signed when they reach far past the whole track.
    //
    // Some writers store negative offsets in such a table. Taken as stated, one of them would move
    // its picture two billion ticks ahead.
    mtd foldNegativeOffsets()
    {
        const Limit = 0x8000_0000_s64
        var duration = 0_u64
        for entry in .times
        {
            duration += #wrap cast(u64, entry.sampleCount) * entry.sampleDelta
        }

        if duration >= Limit
        {
            return
        }

        for ref entry in .ctsEntries where entry.offset >= Limit
        {
            entry.offset -= 2 * Limit
        }
    }

    mtd parseCompositionOffsets(source: *ByteSource, end: u64) fail
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 composition-offset box is truncated"}
        }

        let version = try readFullBox(source)
        let count   = try source.readBigEndian!{u32}()
        if cast(u64, count) * 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 composition-offset table is truncated"}
        }

        if version > 1
        {
            fail UnsupportedFormatError{"video decoder does not support this MP4 composition-offset version"}
        }

        .ctsEntries.reserve(count)
        for count
        {
            let sampleCount = try source.readBigEndian!{u32}()

            let rawOffset = try source.readBigEndian!{u32}()
            let offset    = version or .hasSignedOffsets ? cast(s64, cast #bit(s32, rawOffset)) : cast(s64, rawOffset)
            .ctsEntries.add({sampleCount, offset})
        }
    }

    // Returns the object type an `mp4v` sample entry states, or zero when it states none.
    //
    // The entry is generic: its elementary-stream descriptor names the real codec, which can be
    // MPEG-2 or JPEG as well as MPEG-4.
    mtd parseMpeg4VisualDescription(source: *ByteSource, entry: Box)->u8 fail
    {
        const VisualSampleEntrySize = 78_u64
        var position = entry.data + VisualSampleEntrySize
        while position + BoxHeaderSize <= entry.end
        {
            try source.seek(position)
            let child = try readBox(source, entry.end)
            if child.kind == ElementaryStreamId
            {
                return try .parseElementaryStreamDescriptor(source, child.end)
            }

            position = child.end
        }

        return 0
    }

    // Reads the decoder object type of `esds`, and the setup headers it holds into `videoConfig`.
    #[Swag.Propagate]
    mtd parseElementaryStreamDescriptor(source: *ByteSource, end: u64)->u8 fail
    {
        if FullBoxSize > end - source.position()
        {
            fail InvalidFormatError{"MP4 elementary-stream box is truncated"}
        }

        discard readFullBox(source)
        let es = readDescriptor(source, end)
        if es.tag != 3 or 3 > es.end - source.position()
        {
            fail InvalidFormatError{"MP4 elementary-stream descriptor is truncated"}
        }

        source.skip(2)
        let flags = source.readByte()
        if flags & 0x80
        {
            .skipDescriptorBytes(source, es.end, 2)
        }

        if flags & 0x40
        {
            if source.position() >= es.end
            {
                fail InvalidFormatError{"MP4 elementary-stream URL length is truncated"}
            }

            let urlSize = source.readByte()
            .skipDescriptorBytes(source, es.end, urlSize)
        }

        if flags & 0x20
        {
            .skipDescriptorBytes(source, es.end, 2)
        }

        let decoder = readDescriptor(source, es.end)
        if decoder.tag != 4 or source.position() >= decoder.end
        {
            fail InvalidFormatError{"MP4 decoder-configuration descriptor is truncated"}
        }

        // Buffer size and bit rates separate the object type from the codec's own setup, which is
        // optional.
        const RateFieldsSize = 12_u64
        let objectType = source.readByte()
        if decoder.end - source.position() > RateFieldsSize
        {
            source.skip(RateFieldsSize)
            let specific = readDescriptor(source, decoder.end)
            if specific.tag == 5 and specific.end > source.position()
            {
                .videoConfig.resize(specific.end - source.position())
                source.readExact(.videoConfig.toSlice())
            }
        }

        return objectType
    }

    // Skips bytes without leaving their descriptor.
    mtd skipDescriptorBytes(source: *ByteSource, end: u64, count: u64) fail
    {
        if source.position() > end or count > end - source.position()
        {
            fail InvalidFormatError{"MP4 elementary-stream descriptor is truncated"}
        }

        try source.skip(count)
    }

    mtd parseTimeToSample(source: *ByteSource, end: u64) fail
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 time-to-sample box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if cast(u64, count) * 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 time-to-sample table is truncated"}
        }

        .times.reserve(count)
        for count
        {
            .times.add(TimeEntry{try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}()})
        }
    }

    mtd parseSampleToChunk(source: *ByteSource, end: u64) fail
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-to-chunk box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if cast(u64, count) * 12 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-to-chunk table is truncated"}
        }

        .chunks.reserve(count)
        var previous = 0_u32
        for count
        {
            let entry = ChunkEntry{try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}()}
            if entry.firstChunk <= previous
            {
                fail InvalidFormatError{"MP4 sample-to-chunk entries are not in ascending chunk order"}
            }

            previous = entry.firstChunk
            .chunks.add(entry)
        }
    }

    // Reads the sizes, and leaves out a sound table with too many of them. Uncompressed sound has one
    // sample for each instant, which only matters when the track is played.
    #[Swag.Propagate]
    private mtd parseTrackSizes(source: *ByteSource, end: u64) fail
    {
        var error: Swag.Error
        catch .parseSampleSizes(source, end) into error
        if not .hasTooManySamples or .handler != AudioHandlerId
        {
            error.raise()
        }
    }

    #[Swag.Propagate]
    mtd parseSampleSizes(source: *ByteSource, end: u64) fail
    {
        if 12 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-size box is truncated"}
        }

        discard readFullBox(source)
        let fixedSize = source.readBigEndian!{u32}()
        let count     = source.readBigEndian!{u32}()

        if count > MaxClassicSampleCount
        {
            .hasTooManySamples = true
            fail UnsupportedFormatError{"MP4 sample count exceeds the supported range"}
        }

        if not fixedSize and cast(u64, count) * 4 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-size table is truncated"}
        }

        .sizes.resize(count)
        for ref size in .sizes
        {
            deref size = fixedSize ? fixedSize : source.readBigEndian!{u32}()
        }
    }

    mtd parseChunkOffsets(source: *ByteSource, end: u64, wide: bool) fail
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 chunk-offset box is truncated"}
        }

        discard try readFullBox(source)
        let count     = try source.readBigEndian!{u32}()
        let entrySize = wide ? 8_u64 : 4_u64
        if cast(u64, count) * entrySize > end - source.position()
        {
            fail InvalidFormatError{"MP4 chunk-offset table is truncated"}
        }

        .offsets.reserve(count)
        for count
        {
            .offsets.add(wide ? try source.readBigEndian!{u64}() : cast(u64, (try source.readBigEndian!{u32}())))
        }
    }

    // Returns the exact frame rate of a constant-duration track, and the exact average rate
    // of a variable one, which is what a caller pacing playback can best use.
    mtd const frameRate()->FrameRate fail
    {
        if .times.isEmpty()
        {
            fail InvalidFormatError{"MP4 video track has no time-to-sample table"}
        }

        if not .timescale
        {
            fail InvalidFormatError{"MP4 video track has no media timescale"}
        }

        let delta    = .times[0].sampleDelta
        var constant = true
        var samples  = 0_u64
        var ticks    = 0_u64
        for entry in .times
        {
            if entry.sampleDelta != delta
            {
                constant = false
            }

            samples += entry.sampleCount
            ticks   += cast(u64, entry.sampleCount) * cast(u64, entry.sampleDelta)
        }

        if samples != .sizes.count
        {
            fail InvalidFormatError{"MP4 timing and sample-size tables describe different frame counts"}
        }

        if constant
        {
            if not delta
            {
                fail InvalidFormatError{"MP4 video samples have a zero duration"}
            }

            return try FrameRate.create(.timescale, delta)
        }

        if not ticks
        {
            fail InvalidFormatError{"MP4 video samples have a zero duration"}
        }

        // The average `timescale * samples / ticks`, reduced so it fits the rate's parts.
        var numerator   = cast(u64, .timescale) * samples
        var denominator = ticks
        var a           = numerator
        var b           = denominator
        while b != 0
        {
            let remainder = a % b
            a = b
            b = remainder
        }

        numerator   /= a
        denominator /= a
        if numerator <= Swag.U32.Max and denominator <= Swag.U32.Max
        {
            return try FrameRate.create(cast(u32, numerator), cast(u32, denominator))
        }

        return try FrameRate.create(.timescale, cast(u32, Math.max(ticks / samples, 1)))
    }

    // Adds one sample of a movie fragment, in decoding order, to the tables of the track.
    mtd addFragmentSample(sample: FragmentSample) fail
    {
        if .fragments.count >= Swag.U32.Max
        {
            fail UnsupportedFormatError{"MP4 fragments describe too many samples"}
        }

        // The time to the next sample replaces the stated duration, which leaves gaps out.
        if .fragments.count
        {
            let delta = sample.decodeTime - .fragments.back().decodeTime
            if delta > Swag.U32.Max
            {
                fail UnsupportedFormatError{"MP4 fragment decode-time gap exceeds 32 bits"}
            }

            .times[.times.count - 1].sampleDelta = cast(u32, delta)
        }

        if sample.isKeyFrame
        {
            .syncSamples.add(cast(u32, .fragments.count))
        }

        .times.add({1, sample.duration})
        .sizes.add(sample.size)
        .fragments.add(sample)
    }

    // Removes the fragment samples decoded at or after `decodeTime`, unless all of them are.
    mtd dropFragmentSamplesFrom(decodeTime: u64)
    {
        if .fragments.isEmpty() or decodeTime <= .fragments[0].decodeTime
        {
            return
        }

        while .fragments.back().decodeTime >= decodeTime
        {
            .fragments.removeBack()
            .times.removeBack()
            .sizes.removeBack()
        }

        while .syncSamples.count and .syncSamples.back() >= .fragments.count
        {
            .syncSamples.removeBack()
        }
    }

    // Turns the classic sample tables of the track into the samples of a first fragment.
    mtd moveSamplesToFragments(source: *ByteSource) fail
    {
        if .sizes.isEmpty()
        {
            return
        }

        let frames    = try .buildFrames(source.size())
        let times     = try .sampleTimes()
        let durations = #move .times
        let sync      = #move .syncSamples
        .sizes.clear()
        .times.clear()
        .syncSamples.clear()

        var index      = 0_u64
        var decodeTime = 0_u64
        for run in durations
        {
            for run.sampleCount
            {
                if index >= frames.count
                {
                    fail InvalidFormatError{"MP4 timing and sample-size tables describe different frame counts"}
                }

                let frame = frames[index]
                let isKey = not .hasSyncSampleTable or Slice.containsSorted(sync.toSlice(), cast(u32, index))
                try .addFragmentSample({frame.offset, cast(u32, frame.size), decodeTime, times[index], run.sampleDelta, isKey})
                decodeTime += run.sampleDelta
                index      += 1
            }
        }

        if index != frames.count
        {
            fail InvalidFormatError{"MP4 timing and sample-size tables describe different frame counts"}
        }
    }

    // Expands the composition offsets into the display time of every sample.
    mtd const sampleTimes()->Array!{s64} fail
    {
        var result: #returntype
        result.reserve(.sizes.count)
        if .fragments.count
        {
            for sample in .fragments
            {
                result.add(sample.presentationTime)
            }

            return result
        }

        // Decode times first.
        var time = 0_s64
        for entry in .times
        {
            for entry.sampleCount
            {
                if result.count >= .sizes.count
                {
                    break
                }

                result.add(time)
                time += cast(s64, entry.sampleDelta)
            }
        }

        while result.count < .sizes.count
        {
            result.add(time)
            time += cast(s64, (.times.count ? .times.back().sampleDelta : 1))
        }

        var index = 0_u64
        for entry in .ctsEntries
        {
            if not entry.sampleCount or entry.sampleCount > result.count - index
            {
                fail InvalidFormatError{"MP4 composition-offset and sample-size tables describe different frame counts"}
            }

            // The minimum signed composition offset marks a non-display sample in an HEVC
            // image track. Keep that access unit in decode order as a reference.
            let hidden = .handler == PictureHandlerId and .isHevc and entry.offset == Swag.S32.Min
            for entry.sampleCount
            {
                result[index] = hidden ? NoDisplaySampleTime : result[index] + entry.offset
                index         += 1
            }
        }

        if index and index != result.count
        {
            fail InvalidFormatError{"MP4 composition-offset and sample-size tables describe different frame counts"}
        }

        return result
    }

    // Returns the end of the presentation timeline, in the same raw ticks as sampleTimes.
    mtd const samplePresentationEnd(times: [..] const s64)->s64 fail
    {
        if times.count == 0
        {
            return 0
        }

        var result = Swag.S64.Min
        var index  = 0_u64
        for entry in .times
        {
            for entry.sampleCount
            {
                if index >= times.count
                {
                    break
                }

                let delta = cast(s64, entry.sampleDelta)
                if times[index] > Swag.S64.Max - delta
                {
                    fail InvalidFormatError{"MP4 sample presentation end overflows"}
                }

                if times[index] != NoDisplaySampleTime
                {
                    result = Math.max(result, times[index] + delta)
                }

                index += 1
            }
        }

        let lastDelta = cast(s64, .times.isEmpty() ? 1_u32 : .times.back().sampleDelta)
        while index < times.count
        {
            if times[index] > Swag.S64.Max - lastDelta
            {
                fail InvalidFormatError{"MP4 sample presentation end overflows"}
            }

            if times[index] != NoDisplaySampleTime
            {
                result = Math.max(result, times[index] + lastDelta)
            }

            index += 1
        }

        return result
    }

    // Shortens the sample tables to what comes before the first sample `sourceSize` cuts.
    mtd trimToSource(sourceSize: u64) fail
    {
        var kept       = 0_u64
        var tableIndex = 0_u64
        for start, chunkIndex in .offsets
        {
            while tableIndex + 1 < .chunks.count and cast(u64, .chunks[tableIndex + 1].firstChunk) <= chunkIndex + 1
            {
                tableIndex += 1
            }

            var offset = start
            let count  = tableIndex < .chunks.count ? cast(u64, .chunks[tableIndex].samplesPerChunk) : 0
            for Math.min(count, .sizes.count - kept)
            {
                let size = cast(u64, .sizes[kept])
                if offset > sourceSize or size > sourceSize - offset
                {
                    .isCut = true
                    break
                }

                offset += size
                kept   += 1
            }

            if .isCut
            {
                break
            }
        }

        if not .isCut
        {
            return
        }

        .sizes.resize(kept)
        while .syncSamples.count and .syncSamples.back() >= kept
        {
            .syncSamples.removeBack()
        }

        trimRuns(ref .times, kept)
        trimRuns(ref .ctsEntries, kept)
    }

    // Expands the chunk tables into one direct frame table.
    mtd buildFrames(sourceSize: u64)->Array!{FrameEntry} fail
    {
        if .fragments.count
        {
            var stored: #returntype
            stored.reserve(.fragments.count)
            for sample in .fragments
            {
                stored.add({sample.offset, sample.size})
            }

            return stored
        }

        if .sizes.isEmpty()
        {
            fail InvalidFormatError{"MP4 video track has no samples"}
        }

        for sample in .syncSamples where cast(u64, sample) >= .sizes.count
        {
            fail InvalidFormatError{"MP4 sync-sample table references a sample outside the track"}
        }

        if .offsets.isEmpty()
        {
            fail InvalidFormatError{"MP4 video track has no chunk offsets"}
        }

        if .chunks.isEmpty() or .chunks[0].firstChunk != 1
        {
            fail InvalidFormatError{"MP4 sample-to-chunk table does not start at the first chunk"}
        }

        var result: #returntype
        result.reserve(.sizes.count)
        var tableIndex  = 0_u64
        var sampleIndex = 0_u64
        for chunkIndex in .offsets.count
        {
            let chunkNumber = cast(u64, chunkIndex) + 1
            while tableIndex + 1 < .chunks.count and cast(u64, .chunks[tableIndex + 1].firstChunk) <= chunkNumber
            {
                tableIndex += 1
            }

            let mapping = .chunks[tableIndex]
            let descriptionCount = Math.max(.textDescriptionCount, cast(u32, .laterDescriptions.count) + 1)
            if not mapping.samplesPerChunk or
               not mapping.descriptionIndex or
               mapping.descriptionIndex > descriptionCount
            {
                fail UnsupportedFormatError{"video decoder does not support this MP4 sample-to-chunk mapping"}
            }

            var offset = .offsets[chunkIndex]
            for mapping.samplesPerChunk
            {
                if sampleIndex >= .sizes.count
                {
                    if .isCut
                    {
                        return result
                    }

                    fail InvalidFormatError{"MP4 chunk table describes more samples than the sample-size table"}
                }

                let size = cast(u64, .sizes[sampleIndex])
                if not size and .textKind == .None
                {
                    fail InvalidFormatError{"MP4 video sample has no payload"}
                }

                if offset > sourceSize or size > sourceSize - offset
                {
                    fail InvalidFormatError{"MP4 sample runs past the end of the stream"}
                }

                result.add(FrameEntry{offset: offset, size: size, description: mapping.descriptionIndex - 1})
                offset      += size
                sampleIndex += 1
            }
        }

        if sampleIndex != .sizes.count
        {
            fail InvalidFormatError{"MP4 chunk table does not describe every video sample"}
        }

        return result
    }

    // Selects the decoder of the layer the first packet states.
    mtd const mpegDecoder()->PacketDecoder => .mpegLayer == .Mp2 ? PacketDecoder.mp2() : PacketDecoder.mp3()

    // Expands this track like [[buildSoundPackets]], and states the rate and the channels it decodes to.
    //
    // The sample entry of an HE-AAC track describes the coded channels in some files and the decoded
    // sound in others.
    mtd describeSound(source: *ByteSource)->SoundPackets fail
    {
        let coded = catch Audio.aacFormat(.aacConfig.toSlice(), source, []) orelse {}
        if not .isAac or not coded.coreSampleRate
        {
            return try .buildSoundPackets(source)
        }

        // The packet durations are those of the coded channels at first.
        .sampleRate   = coded.coreSampleRate
        .channelCount = coded.coreChannels
        var result  = try .buildSoundPackets(source)
        let decoded = try Audio.aacFormat(.aacConfig.toSlice(), source, result.packets.toSlice())
        let scale   = decoded.packetFrames / AacFrameSamples
        .sampleRate   = decoded.sampleRate
        .channelCount = decoded.channels
        .isHeAac      = decoded.usesBandReplication
        for ref packet in result.packets
        {
            if packet.sampleFrameCount > Swag.U32.Max / scale
            {
                fail UnsupportedFormatError{"MP4 fragments leave a gap in the sound longer than 32 bits of samples"}
            }

            packet.sampleFrameCount *= scale
        }

        result.frameCount      *= scale
        result.maxPacketFrames *= scale
        return result
    }

    // Expands this AAC, AC-3, or MPEG audio track into the packet index consumed by std/audio.
    //
    // The duration a sample table states is a presentation time, and a writer is free to spread it
    // across packets so that a track's total lands on a clock it cares about. What a packet decodes
    // to is the codec's business, not the container's: AAC access units have a fixed duration,
    // while MPEG audio packets state theirs in the frame header. The table is still required to
    // describe every packet, because a table that does not is a broken one.
    mtd buildSoundPackets(source: *ByteSource)->SoundPackets fail
    {
        let frames = try .buildFrames(source.size())
        var result: #returntype
        result.packets.reserve(frames.count)

        var timed = 0_u64
        for timing in .times
        {
            timed += timing.sampleCount
        }

        if timed != frames.count
        {
            fail InvalidFormatError{"MP4 audio timing does not describe every packet"}
        }

        var alacDurations: Audio.PacketDurationProbe
        if .isAlac
        {
            try alacDurations.initialize(.Alac, .aacConfig.toSlice())
        }

        for frame, index in frames
        {
            var frameSamples = AacFrameSamples
            if .isMpegAudio
            {
                if frame.size < 4
                {
                    fail InvalidFormatError{"MP4 MPEG audio packet is shorter than its frame header"}
                }

                var header: [4] u8
                try source.seek(frame.offset)
                let headerSlice = Swag.makeSlice(ref header[0], header.count)
                try source.readExact(headerSlice)
                if result.packets.isEmpty()
                {
                    .mpegLayer = Audio.mpegAudioEncoding(headerSlice)
                }

                frameSamples = (try Audio.elementaryFrame(.mpegLayer, headerSlice)).sampleFrames
            }
            else if .isAc3
            {
                if frame.size < 7
                {
                    fail InvalidFormatError{"MP4 AC-3 packet is shorter than its frame header"}
                }

                var header: [7] u8
                try source.seek(frame.offset)
                let headerSlice = Swag.makeSlice(ref header[0], header.count)
                try source.readExact(headerSlice)
                frameSamples = try Audio.Dolby.ac3PacketFrameCount(headerSlice)
            }
            else if .isAlac
            {
                // A packet states its duration when it is shorter than the others.
                const HeaderSize = 8_u64
                try source.seek(frame.offset)
                let size = Math.min(frame.size, HeaderSize)
                frameSamples = try alacDurations.frames((try source.peek(size))[until size])
            }

            if .fragments.count
            {
                // Fragments state the time of every packet: silence fills what a gap leaves out.
                let elapsed = cast(f64, .fragments[index].decodeTime - .fragments[0].decodeTime) * .sampleRate / .timescale
                let missing = elapsed - cast(f64, result.frameCount)
                if missing >= frameSamples
                {
                    if missing > Swag.U32.Max
                    {
                        fail UnsupportedFormatError{"MP4 fragments leave a gap in the sound longer than 32 bits of samples"}
                    }

                    let silence = cast(u32, missing)
                    result.packets.add({0, 0, silence})
                    result.frameCount += silence
                }
            }

            result.packets.add(SoundPacket{frame.offset, cast(u32, frame.size), frameSamples})
            result.frameCount      += frameSamples
            result.maxPacketFrames = Math.max(result.maxPacketFrames, frameSamples)
        }

        return result
    }
}

impl Track
{
    // Places the decoded sound of the track on the timeline of the reader.
    //
    // `movieOrigin` is the reader's time at the start of the movie timeline, in seconds. Returns
    // false when all of the sound comes before that timeline starts. Packets after the end of the
    // edit list leave `packets`.
    mtd placeSound(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, packets: *SoundPackets, options: *PacketStreamOptions)->bool fail
    {
        const FrameTolerance = 0.001_f64
        if not .timescale
        {
            fail InvalidFormatError{"MP4 audio track has no media timescale"}
        }

        let times      = try .sampleTimes()
        let mediaStart = cast(f64, times[0]) / .timescale
        var start      = movieOrigin + mediaStart
        let edits      = catch readEditSegments(source, .editList, movieTimescale, .timescale) orelse {}
        for edit in edits where not edit.isEmpty
        {
            start += edit.movieStart - edit.mediaStart

            // Packets that start after the edit are left out. The header of a fragmented movie does
            // not tell where its sound ends.
            if edits.count == 1 and edit.duration > 0 and .fragments.isEmpty()
            {
                let mediaEnd = (edit.mediaStart + edit.duration) * .timescale
                while packets.packets.count > 1 and cast(f64, times[packets.packets.count - 1]) >= mediaEnd
                {
                    packets.frameCount -= packets.packets.back().sampleFrameCount
                    packets.packets.removeBack()
                }
            }

            // The padding of the last packet is left out too.
            let audible   = edit.duration * .sampleRate
            let remaining = cast(f64, packets.frameCount) - (edit.mediaStart - mediaStart) * .sampleRate
            if edits.count == 1 and
               audible > 0 and
               audible <= remaining and
               remaining - audible < packets.maxPacketFrames
            {
                options.trailingTrimFrames = cast(u64, remaining - Math.ceil(audible - FrameTolerance) + FrameTolerance)
            }

            break
        }

        // What comes before the timeline is decoded and left out. Times are fractions of a clock,
        // so a frame boundary computed from them can miss by less than the tolerance.
        if start < 0
        {
            let leading = Math.ceil(-start * .sampleRate - FrameTolerance)
            if leading >= packets.frameCount - options.trailingTrimFrames
            {
                return false
            }

            options.leadingTrimFrames = cast(u64, leading)
            start += leading / .sampleRate
        }

        options.timelineStartSeconds = Math.max(start, 0.0)
        return true
    }
}

// Reads ISO-BMFF files carrying Motion JPEG, H.264, H.265, VP9, or AV1 video samples.
//
// Opening expands classic sample tables or movie fragments into one direct
// offset-and-size entry per frame. A partial final fragment is ignored after earlier fragments
// have completed. Frame payloads remain in the source and are read only when requested.
// A Motion JPEG sample is a key frame, so seeking costs one table lookup; a coded
// stream seeks by decoding forward from the nearest sync sample, and its frames are returned
// in display order whatever order the file stores them in.
//
// AAC, AC-3 and MPEG audio tracks are exposed as packetized std/audio streams. Their payload remains
// in the MP4 file and each voice opens its own cursor, so sound and picture can stream in parallel.
#[Swag.ReflectPublic]
struct Decoder
{
    internal
    {
        info:                  StreamInfo
        frames:                Array!{FrameEntry}
        payload:               Array!{u8}
        nextIndex:             u64
        isCoded:               bool
        video:                 PictureStream
        soundTracks:           Array!{SoundFile}
        subtitleTracks:        Array!{Subtitle.Track}
        pictureSubtitles:      Array!{Subtitle.PictureTrack}
        container:             ContainerInfo
        skipsText:             bool     // The reader exposes no subtitle track, so none is read.
        presentationTimes:     Array!{s64}
        editedPictureRanks:    Array!{u32}     // Display ranks of the shown pictures when the edit list leaves some out.
        editedMediaTimes:      Array!{s64}     // Media time of every display rank of a film cut by its edit list.
        editedStart:           s64             // Movie time of the first shown picture of such a film.
        presentationTimescale: u32
        presentationEndTime:   s64

        presentationOrigin:       s64
        hasMovieFrameDiagnostics: bool
        hasSourceSyncSamples:     bool
        sourceSyncSamples:        Array!{u32}
    }
}

// Opens an ISO Base Media File Format stream directly, independent of the filename extension.
//
// The returned [[Video.Reader]] owns the file. File access, malformed data, and unsupported codecs report `fail`.
public func openReader(fileName: string, pictureOnly = false)->Reader fail
{
    var result: Reader
    result.source = try ByteSource.openFile(fileName, .ReadWrite | .Delete)

    let decoder = Memory.new!{Decoder}()
    result.decoder       = decoder
    result.decoderType   = #typeof(Decoder)
    result.format        = (result.decoder).format()
    result.planarDecoder = decoder
    result.timedDecoder  = decoder
    if pictureOnly
    {
        let pictures: IPictureOnlyDecoder = decoder
        pictures.skipOtherTracks()
    }
    else
    {
        result.audioDecoder     = decoder
        result.subtitleDecoder  = decoder
        result.pictureSubtitles = decoder
        result.container        = ref decoder.container
    }

    result.info = try (result.decoder).open(ref result.source)
    return result
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"MP4 - ISO Base Media File Format", ".mp4;.m4v;.mov;.3gp;.f4v;.heics;.heifs;.m4a;.m4b"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var layout: Layout
        try layout.parse(source)
        if layout.lacksDecoder
        {
            if .skipsText
            {
                try layout.refusePictures()
            }

            .info.unavailablePictureCodec = describeId(layout.unsupportedCodec)
        }

        .info.isoBmffFileType = layout.fileType
        var frames: Array!{FrameEntry}
        var times:  Array!{s64}
        var presentationEndTime = Swag.S64.Min
        var videoOrigin         = 0_s64
        if layout.hasVideo
        {
            .info.isoBmffColor = layout.track.colorDescription
            frames = try layout.track.buildFrames(source.size())
            try layout.track.selectDescriptions(frames.toSlice())
            times = try layout.track.sampleTimes()
            presentationEndTime = try layout.track.samplePresentationEnd(times.toSlice())
            if layout.track.isAvc
            {
                try layout.track.joinFields(source, ref frames, ref times)
            }

            .presentationTimescale = layout.track.timescale
            .presentationTimes.reserve(times.count)
            if layout.track.isCodedVideo()
            {
                var order: Array!{u32}
                order.reserve(times.count)
                for index in times.count where times[index] != NoDisplaySampleTime
                {
                    var position = order.count
                    while position > 0 and times[cast(u64, order[position - 1])] > times[index]
                    {
                        position -= 1
                    }

                    order.insertAt(position, cast(u32, index))
                }

                for sample in order
                {
                    .presentationTimes.add(times[sample])
                }
            }
            else
            {
                .presentationTimes = #move times
            }

            if layout.track.handler == PictureHandlerId and
               layout.track.isHevc and
               layout.track.editList.kind
            {
                try .applyPictureEdits(source, layout.track.editList, layout.movieTimescale, presentationEndTime)
            }
            else if not .applyFilmEdits(source, ref layout, presentationEndTime) and not .presentationTimes.isEmpty()
            {
                videoOrigin = .presentationTimes[0]
                for ref time in .presentationTimes
                {
                    deref time -= videoOrigin
                }

                if presentationEndTime != Swag.S64.Min
                {
                    .presentationEndTime = presentationEndTime - videoOrigin
                }
            }

            .hasMovieFrameDiagnostics = layout.track.handler == VideoHandlerId
            .presentationOrigin       = videoOrigin
        }

        let path = source.path()
        if path.count
        {
            let movieOrigin = .movieOrigin(source, ref layout, videoOrigin)
            .soundTracks.reserve(layout.audioTracks.count)
            for index in layout.audioTracks.count
            {
                let audioTrack = ref layout.audioTracks[index]
                if layout.hasFragments and audioTrack.fragments.isEmpty()
                {
                    continue
                }

                var packetLayout = try audioTrack.describeSound(source)
                var options: PacketStreamOptions
                if audioTrack.isAc3
                {
                    let firstPacket = packetLayout.packets[0]
                    var header: [7] u8
                    try source.seek(firstPacket.sourceOffset)
                    let headerSlice = Swag.makeSlice(ref header[0], header.count)
                    try source.readExact(headerSlice)
                    options.speakerMask = packetSpeakerMask(.Ac3, headerSlice)
                    if Swag.countOnes(options.speakerMask) != audioTrack.channelCount
                    {
                        fail InvalidFormatError{"MP4 AC-3 packet layout does not match its channel count"}
                    }
                }

                if not try audioTrack.placeSound(source, layout.movieTimescale, movieOrigin, ref packetLayout, ref options)
                {
                    continue
                }

                if audioTrack.isMpegAudio and audioTrack.timescale != audioTrack.sampleRate
                {
                    fail UnsupportedFormatError{"MP4 MPEG audio tracks with a non-sample-rate clock are unsupported"}
                }

                let decoder = audioTrack.isAc3 ? PacketDecoder.ac3() : audioTrack.isAlac ? PacketDecoder.alac() :
                              (audioTrack.isMpegAudio ? audioTrack.mpegDecoder() : PacketDecoder.aacLc())
                let sound = try SoundFile.openPacketStream(path, decoder, audioTrack.sampleRate, audioTrack.channelCount, packetLayout.frameCount, packetLayout.packets.toSlice(), audioTrack.aacConfig.toSlice(), options)
                .soundTracks.add(#move sound)
                .container.soundTracks.add(audioTrack.infoIndex)
            }
        }

        .nextIndex = 0
        if layout.hasVideo
        {
            .info.frameRate          = try layout.track.frameRate()
            .info.frameCount         = .presentationTimes.count
            .info.sampleAspectWidth  = layout.track.pixelAspectWidth
            .info.sampleAspectHeight = layout.track.pixelAspectHeight
            .info.displayRotationQuarterTurns = layout.track.displayRotationQuarterTurns
            if not .info.frameCount and layout.track.handler == PictureHandlerId
            {
                fail InvalidFormatError{"HEIF picture track has no displayable samples"}
            }

            switch
            {
            case layout.track.isVp9:    .info.codecName = "VP9"
            case layout.track.isAv1:    .info.codecName = "AV1"
            case layout.track.isVc1:    .info.codecName = "VC-1"
            case layout.track.isHevc:   .info.codecName = "H.265 / HEVC"
            case layout.track.isAvc:    .info.codecName = "H.264 / AVC"
            case layout.track.isJpeg:   .info.codecName = "Motion JPEG"
            case layout.track.isProRes: .info.codecName = unwrap ProRes.codecName(layout.track.codec)
            case layout.track.isDnxhd:  .info.codecName = "Avid DNxHD"
            default: .info.codecName = "MPEG-4 Part 2"
            }

            if layout.track.isCodedVideo()
            {
                var syncFlags: Array!{u8}
                syncFlags.resize(frames.count)
                if layout.track.syncSamples.count
                {
                    for sample in layout.track.syncSamples where cast(u64, sample) < syncFlags.count
                    {
                        syncFlags[cast(u64, sample)] = 1
                    }
                }
                else
                {
                    for ref flag in syncFlags
                    {
                        deref flag = 1
                    }
                }

                if syncFlags.count
                {
                    syncFlags[0] = 1
                }

                var samples: Array!{SampleEntry}
                samples.reserve(frames.count)
                for frame, index in frames
                {
                    // Each group states its sets again when they change along the track.
                    let startsSets = layout.track.sampleSets.count and
                                     (syncFlags[index] or frame.description != frames[index - 1].description)
                    samples.add(SampleEntry{
                        offset: frame.offset,
                        size: frame.size,
                        presentationTime: times[index],
                        isSync: syncFlags[index] != 0,
                        fieldOffset: frame.fieldOffset,
                        fieldSize: frame.fieldSize,
                        parameterSets: startsSets ? frame.description + 1 : 0})
                }

                if layout.track.isMpeg2
                {
                    try readMpeg2Setup(source, samples.toSlice(), ref layout.track.videoConfig)
                }
                else if layout.track.isProRes
                {
                    try readFrameSetup(source, samples.toSlice(), ProRes.MaxSetupSize, ref layout.track.videoConfig)
                }
                else if layout.track.isDnxhd
                {
                    try readFrameSetup(source, samples.toSlice(), Dnxhd.MaxSetupSize, ref layout.track.videoConfig)
                }
                else if (layout.track.isAvc or layout.track.isHevc) and samples.count
                {
                    try completeConfiguration(source, samples[0], layout.track.pictureKind(), ref layout.track.videoConfig)
                }

                .isCoded = true
                try openPictures(ref .video, ref layout.track, samples.toSlice())
                .info.width  = .video.width()
                .info.height = .video.height()
                if layout.track.isMpeg2
                {
                    .info.codecName = Mpeg2.codecName(.video.mpeg2.decoder.sequence.isMpeg1)
                }
                else if layout.track.isDnxhd
                {
                    .info.codecName = .video.dnxhd.codecName()
                }

                if layout.track.isAvc
                {
                    .info.avcColor = .video.avc.initialColor
                }

                let display = .video.displaySize(.info.width, .info.height, layout.track.pixelAspectWidth, layout.track.pixelAspectHeight)
                .info.displayWidth  = display.width
                .info.displayHeight = display.height
            }
            else
            {
                .frames      = #move frames
                .info.width  = layout.track.width
                .info.height = layout.track.height
                let display = pictureDisplaySize(.info.width, .info.height, layout.track.pixelAspectWidth, layout.track.pixelAspectHeight)
                .info.displayWidth  = display.width
                .info.displayHeight = display.height
            }

            if .hasMovieFrameDiagnostics and
               not layout.hasFragments and
               layout.track.hasSyncSampleTable
            {
                .hasSourceSyncSamples = true
                .sourceSyncSamples    = #move layout.track.syncSamples
            }
        }
        else
        {
            if .soundTracks.isEmpty()
            {
                if layout.lacksDecoder
                {
                    try layout.refusePictures()
                }

                fail UnsupportedFormatError{"MP4 file has no playable audio samples"}
            }

            switch .soundTracks[0].sampleEncoding()
            {
            case .AacLc:
                .info.codecName = "AAC-LC audio"
                if layout.audioTracks[0].isHeAac
                {
                    .info.codecName = "HE-AAC audio"
                }

            case .Ac3:
                .info.codecName = "AC-3 audio"

            default:
                .info.codecName = "MPEG audio"
            }
        }

        if not .skipsText
        {
            .openDescriptions(source, ref layout, videoOrigin)
        }

        return .info
    }

    mtd impl syncFrameAt(index: u64)->u64
    {
        if not .isCoded
        {
            return index
        }

        if .editedPictureRanks.count
        {
            return .editedSyncFrameAt(index)
        }

        return .video.syncRankAt(index)
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .info.frameCount
        {
            fail BadParameterError{"MP4 frame index exceeds the stream frame count"}
        }

        if .isCoded
        {
            .video.seekTo(.pictureRank(index))
        }
        else
        {
            .nextIndex = .pictureRank(index)
        }
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail
    {
        if .isCoded
        {
            try .video.decodeNext(source, target)
            return
        }

        let current = .nextIndex
        if current >= .frames.count
        {
            fail InvalidFormatError{"MP4 stream has no frame at this position"}
        }

        .nextIndex = NoFrameIndex

        let frame = .frames[current]
        if .payload.count != frame.size
        {
            // The file read fills the whole payload; leave reused bytes uninitialized until then.
            .payload.grow(frame.size)
            .payload.count = frame.size
        }

        try source.seek(frame.offset)
        try source.readExact(.payload.toSlice())

        try Jpg.decodeRgbInto(target, .payload.toSlice(), .info.width, .info.height)
        .nextIndex = current + 1
    }
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .isCoded

    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        if not .isCoded
        {
            fail UnsupportedFormatError{"MP4 track does not decode to planar pictures"}
        }

        try .video.decodeNextPlanes(source, target)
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

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64
    {
        if index >= .presentationTimes.count or not .presentationTimescale
        {
            return 0
        }

        return cast(f64, .presentationTimes[index]) / cast(f64, .presentationTimescale)
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        if .presentationTimes.isEmpty() or not .presentationTimescale
        {
            return 0
        }

        if seconds < 0
        {
            return 0
        }

        if seconds * cast(f64, .presentationTimescale) >= cast(f64, .presentationEndTime)
        {
            return .info.frameCount
        }

        let ticks = cast(s64, (seconds * cast(f64, .presentationTimescale)))
        var low   = 0_u64
        var high  = .presentationTimes.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .presentationTimes[middle] <= ticks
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

impl IFrameDiagnostics for Decoder
{
    mtd const impl frameDiagnostics(index: u64)->FrameDiagnostics
    {
        if not .hasMovieFrameDiagnostics or
           index >= .presentationTimes.count or
           not .presentationTimescale
        {
            return {}
        }

        let ticks      = .presentationTimes[index]
        let rank       = .pictureRank(index)
        let mediaTicks = .editedMediaTimes.count ? .editedMediaTimes[rank] : ticks + .presentationOrigin
        var result     = FrameDiagnostics{
            playback: {ticks, .presentationTimescale},
            media: {mediaTicks, .presentationTimescale}}

        if .hasSourceSyncSamples
        {
            let sample = .isCoded ? .video.sampleIndexAtRank(rank) : cast(u32, rank)
            result.syncSample = Slice.containsSorted(.sourceSyncSamples.toSlice(), sample) ? .Sync : .NonSync
        }

        return result
    }
}
