//! Format: ISO Base Media File Format (MP4/M4V/MOV) decoder component.
//! Supported: Classic sample-table files containing Motion JPEG, MPEG-1, MPEG-2, MPEG-4 Part 2, H.264, H.265, VP9, AV1, ProRes, DNxHD, or VC-1 video, AAC-LC, HE-AAC, AC-3, E-AC-3, DTS, ALAC, FLAC, Opus, Vorbis, or MPEG Layer II or III audio, and `tx3g`, `wvtt`, `stpp` or `c608` timed text, closed captions of the pictures, and audio-only files. Sound opens alone when no picture codec is supported. The same tracks are read from movie fragments, whose samples may follow classic tables.
//! Not supported: Classic tracks with more than 1,048,576 samples, picture edits at another rate than the movie, movie fragments that go back in time, encrypted media, unsupported sample-entry versions, picture codecs other than Motion JPEG/MPEG-1/MPEG-2/MPEG-4 Part 2/H.264/H.265/VP9/AV1/ProRes/DNxHD/VC-1, and audio codecs other than AAC-LC, HE-AAC, AC-3, E-AC-3, DTS, ALAC, FLAC, Opus, Vorbis, or MPEG Layers II and III.
//! Role: This file reads the pictures and the text of the tracks, whose boxes and sound std/audio reads, and owns track selection, timestamps, and top-level decoding.
//
#global namespace Mp4

using Core, Core.Errors, Pixel, Audio, Audio.Mp4, Swag

const PictureHandlerId   = fourCc('p'_u32, 'i'_u32, 'c'_u32, 't'_u32)
const VideoHandlerId     = fourCc('v'_u32, 'i'_u32, 'd'_u32, 'e'_u32)
const PixelAspectRatioId = fourCc('p'_u32, 'a'_u32, 's'_u32, 'p'_u32)
const ColorInformationId = fourCc('c'_u32, 'o'_u32, 'l'_u32, 'r'_u32)
const NclxColorId        = fourCc('n'_u32, 'c'_u32, 'l'_u32, 'x'_u32)
const NclcColorId        = fourCc('n'_u32, 'c'_u32, 'l'_u32, 'c'_u32)
const Mpeg4VisualId      = fourCc('m'_u32, 'p'_u32, '4'_u32, 'v'_u32)

const AvcConfigId  = fourCc('a'_u32, 'v'_u32, 'c'_u32, 'C'_u32)
const HevcConfigId = fourCc('h'_u32, 'v'_u32, 'c'_u32, 'C'_u32)
const Vp9CodecId   = fourCc('v'_u32, 'p'_u32, '0'_u32, '9'_u32)
const Av1CodecId   = fourCc('a'_u32, 'v'_u32, '0'_u32, '1'_u32)
const Vc1CodecId   = fourCc('v'_u32, 'c'_u32, '-'_u32, '1'_u32)
const Vc1ConfigId  = fourCc('d'_u32, 'v'_u32, 'c'_u32, '1'_u32)
const VpConfigId   = fourCc('v'_u32, 'p'_u32, 'c'_u32, 'C'_u32)
const Av1ConfigId  = fourCc('a'_u32, 'v'_u32, '1'_u32, 'C'_u32)

// What a sample entry states about the light of its pictures.
const MasteringDisplayId     = fourCc('m'_u32, 'd'_u32, 'c'_u32, 'v'_u32)
const ContentLightId         = fourCc('c'_u32, 'l'_u32, 'l'_u32, 'i'_u32)
const WebmMasteringDisplayId = fourCc('S'_u32, 'm'_u32, 'D'_u32, 'm'_u32)
const WebmContentLightId     = fourCc('C'_u32, 'o'_u32, 'L'_u32, 'L'_u32)
const LightBoxIds            = [MasteringDisplayId, ContentLightId, WebmMasteringDisplayId, WebmContentLightId]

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
const NoFrameIndex         = Swag.U64.Max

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

// One ISO descriptor nested in an `esds` box.
private struct Descriptor
{
    tag: u8
    end: u64
}

// One track, with what the pictures and the text of a movie need beside what every track has.
struct Track
{
    using base: Audio.Mp4.Track     // What the container states of any track, and its sound.

    width:             s32
    height:            s32
    videoConfig:       Array!{u8}     // The decoder configuration of a coded track: `avcC`, `hvcC`, `vpcC`, or the headers of its pictures.
    pixelAspectWidth:  u32
    pixelAspectHeight: u32
    displayRotationQuarterTurns: u32
    colorDescription:  IsoBmffColorDescription
    mastering:         MasteringDisplay
    contentLight:      ContentLight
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
    editBoxOffset:     u64
    readsAuxiliary:    bool     // The samples of an auxiliary track, such as the opacity of pictures, are read too.

    properties:      TrackProperties
    infoIndex:       u32     // Entry of the track in the container description.
    textKind:        TimedTextKind
    headerWidth:     u32     // Dimensions the track header states, in whole pixels.
    headerHeight:    u32
    subpictureSetup: Array!{u8}     // Palette of a DVD subtitle track, as its descriptor stores it.

    laterDescriptions: Array!{SampleDescription}     // The sample entries of a picture track after the first one.
    sampleSets:        Array!{Array!{u8}}            // Parameter sets of each entry when the samples use several.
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

// What walking the movie metadata found.
internal struct Layout
{
    using base: Movie     // What the movie says for all of its tracks.

    track:            Track
    audioTracks:      Array!{Track}
    textTracks:       Array!{Track}
    textSampleCount:  u64     // Samples of every kept text track together.
    chapterStarts:    Array!{ChapterStart}     // The chapter list of the movie header.
    trackInfos:       Array!{TrackInfo}
    chapterTrackIds:  Array!{u32}     // Text tracks that other tracks name as their chapters.
    hasVideo:         bool
    unsupportedCodec: u32
    lacksDecoder:     bool     // The movie has pictures in `unsupportedCodec` alone, and sound to play.
    fileType:         IsoBmffFileType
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
    for _ in 4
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
    mtd const findAudioTrack(trackId: u32)->u64
    {
        for index in .audioTracks.count where .audioTracks[index].id == trackId
        {
            return index
        }

        return Swag.U64.Max
    }

    // Walks the top-level boxes and keeps the first supported video track plus playable audio.
    mtd parse(source: *ByteSource) fail
    {
        try .parseBoxes(source, me)
        try .describeFileType(source)
        if not .hasVideo and .audioTracks.isEmpty()
        {
            fail UnsupportedFormatError{"MP4 file has no playable video or audio track"}
        }

        try .checkPictureTrack()
    }

    // Describes the file type for diagnostics, which a malformed one leaves empty.
    private mtd describeFileType(source: *ByteSource) fail
    {
        if .fileTypeBox.kind
        {
            try source.seek(.fileTypeBox.data)
            .fileType = catch readFileType(source, .fileTypeBox.end) orelse {}
        }
    }

    // Reads what the movie box declares, without its fragments or anything after it.
    mtd parseTrackList(source: *ByteSource) fail
    {
        while source.position() < source.size()
        {
            let box = try readBox(source, source.size())
            if box.kind == FileTypeId
            {
                try .parseFileType(source, box)
            }
            else if box.kind == MovieId
            {
                let tracks: IMovieTracks = me
                try tracks.parseMovie(ref .base, source, box.end)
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
}

impl IMovieTracks for Layout
{
    mtd impl parseMovie(movie: *Movie, source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == TrackId
            {
                var candidate: Track
                candidate.hasSignedOffsets = movie.isQuickTime
                try candidate.parse(source, box.end)
                try candidate.completeTables(source.size())
                if candidate.hasTooManySamples and
                   candidate.isDecodedSound()
                {
                    fail UnsupportedFormatError{"MP4 sample count exceeds the supported range"}
                }

                movie.trackIds.add(candidate.id)
                .describeTrack(ref candidate)
                if candidate.handler == VideoHandlerId or candidate.handler == PictureHandlerId
                {
                    .hasVideo = true
                    let isDecoded = candidate.hasDescription and (candidate.isJpeg or candidate.isCodedVideo())
                    .markPlayable(ref candidate, isDecoded)
                    if isDecoded and not .track.hasDescription
                    {
                        .track = #move candidate
                        .track.hasPictures = true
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
            else
            {
                try movie.parseMovieBox(source, box)
            }

            try source.seek(box.end)
        }
    }

    mtd impl findTrack(trackId: u32)->maybe *Audio.Mp4.Track
    {
        if .track.id == trackId and .track.hasDescription
        {
            return ref .track.base
        }

        for ref track in .audioTracks where track.id == trackId
        {
            return ref track.base
        }

        for ref track in .textTracks where track.id == trackId
        {
            return ref track.base
        }

        return null
    }

    mtd impl startFragments(source: *ByteSource) fail
    {
        try .checkPictureTrack()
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

    mtd impl hasFragmentSamples()->bool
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

    mtd impl trimToSource(sourceSize: u64) fail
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
}

impl ITrackReader for Track
{
    mtd impl readChild(source: *ByteSource, parent: u32, box: Box) fail
    {
        const SingleEditSize = 44_u64
        let boxStart = box.data - BoxHeaderSize
        let boxSize  = box.end - boxStart
        if parent == TrackId or parent == MediaId
        {
            try .properties.observe(source, box)
        }

        switch box.kind
        {
        case TrackHeaderId where parent == TrackId:
            try .parseTrackHeader(source, box.end)
            return

        case ParsedFreeBoxId where parent == TrackId and boxSize == SingleEditSize:
            let childSize = try source.readBigEndian!{u32}()
            let childKind = try source.readBigEndian!{u32}()
            if childSize == SingleEditSize - BoxHeaderSize and childKind == ParsedEditListId
            {
                .editBoxOffset = boxStart
            }

        case SampleDescriptionId where parent == SampleTableId:
            try .parseSampleDescription(source, box.end)
            return

        case MediaInfoId where parent == MediaId:
            if .isTextHandler()
            {
                // Text accompanies the pictures: one that cannot be indexed is not offered.
                catch .readChildren(source, parent, box)
                {
                    .textKind = .None
                }

                return
            }

            if .handler != VideoHandlerId and
               .handler != PictureHandlerId and
               .handler != AudioHandlerId and
               not .readsAuxiliary
            {
                return
            }
        }

        try .readChildren(source, parent, box)
        if parent == TrackId and
           box.kind == ParsedEditContainerId and
           .hasSingleEdit and
           boxSize == SingleEditSize
        {
            .editBoxOffset = boxStart
        }
    }
}

impl Track
{
    // Reads a box that every kind of track has, and what a container holds.
    mtd readChildren(source: *ByteSource, parent: u32, box: Box) fail
    {
        if try .readBox(source, parent, box)
        {
            try readTrackBoxes(source, box.kind, box.end, me)
        }
    }

    // Reads the media hierarchy of one track.
    mtd parse(source: *ByteSource, end: u64) fail
    {
        try readTrackBoxes(source, TrackId, end, me)
    }

    mtd parseTrackHeader(source: *ByteSource, end: u64) fail
    {
        let version = try .parseTrackId(source, end)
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

    mtd parseSampleDescription(source: *ByteSource, end: u64) fail
    {
        if .handler == AudioHandlerId
        {
            try .parseSoundDescription(source, end)
            return
        }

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
        .descriptionCount = count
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
            .isHevc       = try .parseCodecConfiguration(source, entry, HevcConfigId)
            .hidesUntimed = .isHevc and .handler == PictureHandlerId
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
        else if Slice.contains(LightBoxIds, child.kind)
        {
            // The boxes of WebM writers start with a version and flags.
            const MaximumSize = 28_u64
            let size = child.end - child.data
            if size > MaximumSize
            {
                return
            }

            var bytes: [MaximumSize] u8
            try source.readExact(bytes[until size])
            switch child.kind
            {
            case MasteringDisplayId:                    .mastering = readMasteringDisplay(bytes[until size])
            case ContentLightId:                        .contentLight = readContentLight(bytes[until size])
            case WebmMasteringDisplayId where size > 4: .mastering = readFixedMasteringDisplay(bytes[4 until size])
            case WebmContentLightId where size > 4:     .contentLight = readContentLight(bytes[4 until size])
            }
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
            for _ in entry.sampleCount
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
}

impl Track {}

// Reads ISO-BMFF files carrying Motion JPEG, H.264, H.265, VP9, or AV1 video samples.
//
// Opening expands classic sample tables or movie fragments into one direct
// offset-and-size entry per frame. A partial final fragment is ignored after earlier fragments
// have completed. Frame payloads remain in the source and are read only when requested.
// A Motion JPEG sample is a key frame, so seeking costs one table lookup; a coded
// stream seeks by decoding forward from the nearest sync sample, and its frames are returned
// in display order whatever order the file stores them in.
//
// Sound tracks are exposed as packetized std/audio streams. Their payload remains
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
        pictureCaptions:       Array!{Subtitle.Track}     // Captions of the pictures, until the other text is read.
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

// Names the sound of a file without pictures.
private func soundCodecName(encoding: SoundFileEncoding, isHeAac: bool)->string
{
    switch encoding
    {
    case .AacLc:  return isHeAac ? "HE-AAC audio" : "AAC-LC audio"
    case .Ac3:    return "AC-3 audio"
    case .Eac3:   return "E-AC-3 audio"
    case .Alac:   return "ALAC audio"
    case .Flac:   return "FLAC audio"
    case .Opus:   return "Opus audio"
    case .Vorbis: return "Vorbis audio"
    case .Dts:    return "DTS audio"
    default:      return "MPEG audio"
    }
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
        var frames:     Array!{FrameEntry}
        var times:      Array!{s64}
        var presentationEndTime = Swag.S64.Min
        var videoOrigin         = 0_s64
        var structures: Array!{u8}     // Which field each sample of an H.265 track holds.
        if layout.hasVideo
        {
            .info.isoBmffColor = layout.track.colorDescription
            .info.color        = try declaredColor(ref layout.track)
            frames             = try layout.track.buildFrames(source.size())
            try layout.track.selectDescriptions(frames.toSlice())
            times = try layout.track.sampleTimes()
            presentationEndTime = try layout.track.samplePresentationEnd(times.toSlice())
            if layout.track.isAvc
            {
                try layout.track.joinFields(source, ref frames, ref times)
            }
            else if layout.track.isHevc
            {
                structures = try layout.track.readFieldStructures(source, frames.toSlice())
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

                let pairs = Hevc.pairFields(order.toSlice(), structures.toSlice())
                for pair in pairs
                {
                    .presentationTimes.add(times[order[pair.rank]])
                }

                for sample in order where pairs.isEmpty()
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

                var refusal: Swag.Error
                var {isOpen, sound} = catch audioTrack.openSound(source, layout.movieTimescale, movieOrigin) into refusal orelse {false, {}}
                if not refusal.isEmpty()
                {
                    // Pictures play without a sound that cannot be indexed. Alone, that sound is all there is.
                    if not layout.hasVideo
                    {
                        fail refusal.value()
                    }

                    layout.markPlayable(audioTrack, false)
                }

                if not isOpen
                {
                    continue
                }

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
                if not structures.isEmpty()
                {
                    .video.hevc.setStructures(structures.toSlice())
                    .info.frameRate = try Hevc.frameRateOfFields(.info.frameRate)
                }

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

                if not .skipsText
                {
                    // A damaged sample is reported when its picture is decoded.
                    catch .readPictureCaptions(source, ref layout.track, samples.toSlice()) {}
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

            .info.codecName = soundCodecName(.soundTracks[0].sampleEncoding(), layout.audioTracks[0].isHeAac)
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
            .payload.resizeUninitialized(frame.size)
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

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail
    {
        if not .isCoded
        {
            fail UnsupportedFormatError{"MP4 track does not decode to planar pictures"}
        }

        try .video.decodeNextDeep(source, target)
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
