//! Format: Matroska/EBML container decoder component.
//! Supported: H.264, H.265, MPEG-1, MPEG-2, MPEG-4 Part 2, RealVideo 4, ProRes, VP8 version 0 through 3, VP9 and AV1 picture tracks, the last three with undisplayed key and prediction pictures, including Xiph, fixed, and EBML lacing with declared timestamps; AAC-LC, HE-AAC, AC-3, independent E-AC-3, DTS Core, FLAC, Layers II and III, Vorbis, or Opus audio; UTF-8 or ASS/SSA subtitle tracks, and PGS, VobSub, or DVB subtitle pictures, with cues, codec delay, and discard padding.
//! Not supported: Other picture codecs, laced video without declared timing, DVB teletext subtitles, invisible pictures of the other codecs, dependent E-AC-3 substreams, encrypted tracks, and writing Matroska.
//! Role: This file owns tracks, clusters, cues, timestamps, progressive indexing, and media dispatch.
//
#global namespace Matroska

using Core, Core.Errors, Pixel, Audio

internal const VideoTrackType    = 1_u64
internal const AudioTrackType    = 2_u64
internal const SubtitleTrackType = 17_u64

private const AvcCodecId          = "V_MPEG4/ISO/AVC"
private const HevcCodecId         = "V_MPEGH/ISO/HEVC"
private const AacCodecId          = "A_AAC"
private const Ac3CodecId          = "A_AC3"
private const Eac3CodecId         = "A_EAC3"
private const DtsCodecId          = "A_DTS"
private const FlacCodecId         = "A_FLAC"
private const Mp3CodecId          = "A_MPEG/L3"
private const Mp2CodecId          = "A_MPEG/L2"
private const VorbisCodecId       = "A_VORBIS"
internal const OpusCodecId        = "A_OPUS"
private const Mpeg4CodecId        = "V_MPEG4/ISO/ASP"
private const Mpeg2CodecId        = "V_MPEG2"
private const Mpeg1CodecId        = "V_MPEG1"
private const RealVideoCodecId    = "V_REAL/RV40"
private const ProResCodecId       = "V_PRORES"
private const Vp8CodecId          = "V_VP8"
private const Vp9CodecId          = "V_VP9"
private const Av1CodecId          = "V_AV1"
private const VfwCodecId          = "V_MS/VFW/FOURCC"
private const Utf8SubtitleCodecId = "S_TEXT/UTF8"
private const AssSubtitleCodecId  = "S_TEXT/ASS"
private const SsaSubtitleCodecId  = "S_TEXT/SSA"

// WebVTT as Matroska specifies it, with the settings and the name of a cue beside its text, and as WebM
// does, with both in front of the text.
private const WebVttSubtitleCodecId     = "S_TEXT/WEBVTT"
private const WebmWebVttSubtitleCodecId = "D_WEBVTT/SUBTITLES"
private const WebmWebVttCaptionCodecId  = "D_WEBVTT/CAPTIONS"

private const PgsSubtitleCodecId    = "S_HDMV/PGS"
private const VobSubSubtitleCodecId = "S_VOBSUB"
private const DvbSubtitleCodecId    = "S_DVBSUB"

// Compression algorithm zero of the container.
private const ZlibAlgorithm = 0_u64

// An Opus decoder produces 48 kHz whatever rate the track states it was encoded from.
private const OpusOutputRate = 48_000.0

// A sound block that starts this much later than the sound before it ends leaves a gap, filled
// with silence so later sound stays on its timestamps. Smaller differences are timestamp rounding.
private const AudioGapNanoseconds = 100_000_000.0

// The same limit once the container has asked for samples to be left out: the time they took stays
// in the timestamps of the sound after them.
private const TrimmedGapNanoseconds = 2_000_000.0

// The longest silence one gap packet stands for, so a long gap never needs one large buffer.
private const AudioGapPacketFrames = 4096_u64

private struct SubtitleSample
{
    offset:       u64
    size:         u64
    startSeconds: f64
    endSeconds:   f64
    extraOffset:  u64     // Settings and name of a WebVTT cue, stored beside its text.
    extraSize:    u64
}

// The one compression a stored frame can carry that this reader undoes, clause 12.3 of the
// Matroska specification: the bytes every frame began with, taken off and stated once.
private const HeaderStrippingAlgorithm = 3_u64
private const DefaultTimestampScale    = 1_000_000_u64
private const NoTrack                  = Swag.U64.Max
private const NoOffset                 = Swag.U64.Max

private func packetBits(bytes: [..] const u8, offset: u64, bitPosition, count: u32)->u32
{
    var result: u32
    for bit in count
    {
        let position = cast(u64, bitPosition) + bit
        result = (result << 1) | ((cast(u32, bytes[offset + (position >> 3)]) >> cast(u32, (7 - (position & 7)))) & 1)
    }

    return result
}

internal func dolbySpeakerMask(acmod: u32, lfeon: bool)->u32
{
    const Masks: [8] u32 = [0x0003, 0x0004, 0x0003, 0x0007, 0x0103, 0x0107, 0x0033, 0x0037]
    return Masks[acmod] | (lfeon ? 0x0008 : 0)
}

private func dtsPacketBits(bytes: [..] const u8, bitPosition, count: u32, littleEndianWords, packed14: bool)->u32
{
    var result: u32
    for bit in count
    {
        let position = cast(u64, bitPosition) + bit
        result <<= 1
        if packed14
        {
            let byte = position / 14 * 2
            let word = littleEndianWords ? cast(u32, bytes[byte]) | (cast(u32, bytes[byte + 1]) << 8) : (cast(u32, bytes[byte]) << 8) | cast(u32, bytes[byte + 1])
            result |= (word >> cast(u32, (13 - position % 14))) & 1
        }
        else
        {
            let byte = (position >> 3) ^ (littleEndianWords ? 1 : 0)
            result |= (cast(u32, bytes[byte]) >> cast(u32, (7 - (position & 7)))) & 1
        }
    }

    return result
}

internal func dtsSpeakerMask(packet: [..] const u8)->u32 fail
{
    if packet.count < 11
    {
        fail InvalidFormatError{"Matroska DTS packet header is truncated"}
    }

    let bigEndian16    = packet[0] == 0x7F and packet[1] == 0xFE and packet[2] == 0x80 and packet[3] == 0x01
    let littleEndian16 = packet[0] == 0xFE and packet[1] == 0x7F and packet[2] == 0x01 and packet[3] == 0x80
    let bigEndian14    = packet[0] == 0x1F and packet[1] == 0xFF and packet[2] == 0xE8 and packet[3] == 0x00
    let littleEndian14 = packet[0] == 0xFF and packet[1] == 0x1F and packet[2] == 0x00 and packet[3] == 0xE8
    if not bigEndian16 and not littleEndian16 and not bigEndian14 and not littleEndian14
    {
        fail InvalidFormatError{"Matroska DTS packet has no core sync word"}
    }

    let packed14 = bigEndian14 or littleEndian14
    if packed14 and packet.count < 16
    {
        fail InvalidFormatError{"Matroska DTS packet header is truncated"}
    }

    let littleEndian = littleEndian16 or littleEndian14
    let mode         = dtsPacketBits(packet, 60, 6, littleEndian, packed14)
    let lfe          = dtsPacketBits(packet, 85, 2, littleEndian, packed14)
    const Masks: [10] u32 = [0x0004, 0x0003, 0x0003, 0x0003, 0x0003, 0x0007, 0x0103, 0x0107, 0x0033, 0x0037]
    if mode >= Masks.count or lfe == 3
    {
        fail InvalidFormatError{"Matroska DTS packet states an invalid channel arrangement"}
    }

    return Masks[mode] | (lfe ? 0x0008 : 0)
}

// Container root resolved once from the EBML header.
private struct Container
{
    cursor:  Cursor
    segment: Element
}

// Absolute locations advertised by the segment seek head.
private struct MetadataTargets
{
    info:   u64 = NoOffset
    tracks: u64 = NoOffset
    cues:   u64 = NoOffset
}

// One random-access point from the compact Matroska Cues element.
private struct CueEntry
{
    timestamp:     u64
    clusterOffset: u64
}

// One Matroska track and the compact packet index collected for it.
internal struct Track
{
    number:                u64
    kind:                  u64
    name:                  String
    language:              String
    codecId:               String
    codecPrivate:          Array!{u8}
    setup:                 Array!{u8}     // Setup headers a legacy track states in its stream, not in the container.
    defaultDuration:       u64
    codecDelay:            u64
    seekPreRoll:           u64
    width:                 s32
    height:                s32
    displayWidth:          u64     // What the track states it is shown at, in the unit below.
    displayHeight:         u64
    displayUnit:           u64     // 0 is pixels, 3 is a bare ratio; everything else is unusable here.
    sampleRate:            f64  = 8_000
    channels:              u32  = 1
    bitsPerSample:         u32
    isEnabled:             bool = true
    isDefault:             bool = true
    isForced:              bool
    uid:                   u64            // Identity the track keeps when it is copied into another file.
    hasEncodings:          bool           // The track states an encoding this reader does not undo.
    isZlib:                bool           // It is the compression of every frame, which pictures and subtitles undo.
    headerStrip:           Array!{u8}     // Bytes a writer took off the front of every frame.
    videoSamples:          Array!{SampleEntry}
    fields:                H264.FieldPairing     // Recognizes the blocks that hold one field of an H.264 frame.
    knowsFields:           bool
    joinsFields:           bool            // Two blocks were joined into one picture.
    waitingField:          SampleEntry     // A first field, held back until the block with the other one.
    hasWaitingField:       bool
    matrixCoefficients:    u16  = UnspecifiedMatrix     // H.273 code the track declares for its pictures.
    undisplayed:           Array!{SampleEntry}          // Packets that show no picture, in decode order.
    pendingUndisplayed:    u32     // Those not yet followed by a displayed picture.
    pendingUndisplayedKey: bool
    realVideoClock:        RealVideo.Clock
    audioPackets:          Array!{SoundPacket}
    subtitleSamples:       Array!{SubtitleSample}
    durationProbe:         Audio.PacketDurationProbe     // Measures audio packets once the first arrives.
    hasProbe:              bool
    audioFrameCount:       u64
    hasOmittedSound:       bool     // Whether samples were left out since the last filled gap.
    audioStart:            s64
    hasAudioStart:         bool
}

private impl Track
{
    // Whether packets of this codec state themselves if they are keys and if they show a picture.
    mtd const hasUndisplayedPackets()->bool => .codecId == Vp8CodecId or .codecId == Vp9CodecId or .codecId == Av1CodecId

    // The undisplayed packets that a displayed picture already follows.
    mtd const attachedUndisplayed()->[..] const SampleEntry
        => .undisplayed.toSlice()[until .undisplayed.count - cast(u64, .pendingUndisplayed)]

    // Joins the two fields of an H.264 frame stored as two blocks. Returns whether `sample`, the
    // next one in decoding order, belongs to a picture that is not complete without it.
    mtd takeField(bytes: [..] const u8, sample: SampleEntry)->bool fail
    {
        if not .knowsFields
        {
            try .fields.configure(.codecPrivate.toSlice())
            .knowsFields = true
        }

        if not .fields.codesFields()
        {
            return false
        }

        var source  = ByteSource.openMemory(bytes)
        let content = .fields.readSample(ref source, sample, .headerStrip.toSlice())
        if content == .SecondField
        {
            .waitingField.fieldOffset = sample.offset
            .waitingField.fieldSize   = sample.size
            .joinsFields = true
            .flushField()
            return true
        }

        .flushField()
        if content == .FirstField
        {
            .waitingField    = sample
            .hasWaitingField = true
        }

        return .hasWaitingField
    }

    // Indexes the picture held back by [[takeField]], whether or not it got its second field.
    mtd flushField()
    {
        if .hasWaitingField
        {
            .videoSamples.add(.waitingField)
            .hasWaitingField = false
        }
    }

    // Returns how long a picture lasts when `observed` is what its timestamps show on average.
    //
    // `DefaultDuration` is that of one block. When fields have their own, it is half a picture, or
    // an average over fields and frames that says nothing about either.
    mtd const pictureDuration(observed: u64)->u64
    {
        if not .defaultDuration
        {
            return observed
        }

        if not .joinsFields or not observed
        {
            return .defaultDuration
        }

        // Timestamps rounded to milliseconds stay well within this distance of the exact duration.
        let tolerance = observed / 50
        for blocks in 1 to 2
        {
            let duration = .defaultDuration * cast(u64, blocks)
            if duration + tolerance >= observed and duration <= observed + tolerance
            {
                return duration
            }
        }

        return observed
    }

    // Adds the silence between the end of the sound indexed so far and a block starting at
    // `timestamp`, when the two are further apart than rounding explains.
    //
    // Sound packets play back to back, so without it every gap in a track shifts the sound after
    // it earlier on the timeline, and a track with regular gaps ends long before the picture.
    mtd fillAudioGap(timestamp: s64) fail
    {
        let rate = .decodedSampleRate()
        let end  = cast(f64, .audioStart) + cast(f64, .audioFrameCount) * 1_000_000_000.0 / rate
        let gap  = cast(f64, timestamp) - end
        if gap <= (.hasOmittedSound ? TrimmedGapNanoseconds : AudioGapNanoseconds)
        {
            return
        }

        .hasOmittedSound = false
        var frames = cast(u64, Math.round(gap * rate / 1_000_000_000.0))
        if .audioFrameCount > Swag.U64.Max - frames
        {
            fail OverflowError{"Matroska audio packet table is too large"}
        }

        .audioFrameCount += frames
        while frames
        {
            let part = Math.min(frames, AudioGapPacketFrames)
            .audioPackets.add(SoundPacket{0, 0, cast(u32, part)})
            frames -= part
        }
    }

    // Returns the size the pictures of this track are shown at, or nothing when it is their own.
    //
    // A track states the two sizes separately, and their ratio is what matters: a display size
    // equal to the stored one, or missing, means square samples. Unit 0 states pixels and unit 3
    // states a bare ratio; the physical units are not something a window can act on.
    internal mtd const displaySize(width, height: s32)->{ width, height: s32 }
    {
        if .displayUnit != 0 and .displayUnit != 3
        {
            return {width: 0, height: 0}
        }

        if not .displayWidth or not .displayHeight or width <= 0 or height <= 0
        {
            return {width: 0, height: 0}
        }

        // StreamInfo uses signed dimensions, so larger container values cannot be represented.
        // Bounding them here also keeps each ratio product within u64 before comparing.
        if .displayWidth > Swag.S32.Max or .displayHeight > Swag.S32.Max
        {
            return {width: 0, height: 0}
        }

        let shownWidth  = .displayWidth * cast(u64, height)
        let shownHeight = .displayHeight * cast(u64, width)
        if shownWidth == shownHeight
        {
            return {width: 0, height: 0}
        }

        // The taller of the two axes keeps its stored resolution, so a picture is only ever
        // stretched: shrinking one instead would throw away samples the stream carries.
        if shownWidth > shownHeight
        {
            let scaledWidth = (cast(u64, height) * .displayWidth + .displayHeight / 2) / .displayHeight
            if scaledWidth > Swag.S32.Max
            {
                return {width: 0, height: 0}
            }

            return {width: cast(s32, scaledWidth), height: height}
        }

        let scaledHeight = (cast(u64, width) * .displayHeight + .displayWidth / 2) / .displayWidth
        if scaledHeight > Swag.S32.Max
        {
            return {width: 0, height: 0}
        }

        return {width: width, height: cast(s32, scaledHeight)}
    }

    // Recognized explicit display geometry takes priority over codec pixel aspect, including an
    // explicit 1:1 geometry that happens to match the coded dimensions.
    internal mtd const hasDisplaySize()->bool => (.displayUnit == 0 or .displayUnit == 3) and .displayWidth and .displayHeight

    mtd const isPlayableVideo()->bool
    {
        if not .isEnabled or (.hasEncodings and not .isZlib) or .kind != VideoTrackType
        {
            return false
        }

        if .codecId == AvcCodecId or
           .codecId == HevcCodecId or
           .codecId == Mpeg4CodecId or
           .codecId == RealVideoCodecId
        {
            return not .codecPrivate.isEmpty()
        }

        return .hasUndisplayedPackets() or .isMpeg2() or .isVfwMpeg4() or .proResName() != null
    }

    mtd const isHevcVideo()->bool => .codecId == HevcCodecId

    // Whether the track names MPEG-2 video, or MPEG-1, which the same decoder reads.
    mtd const isMpeg2()->bool => .codecId == Mpeg2CodecId or .codecId == Mpeg1CodecId

    // The profile of a ProRes track, which its private data names as QuickTime does. Null for any
    // other track, ProRes RAW included.
    mtd const proResName()->maybe string
    {
        if .codecId != ProResCodecId or .codecPrivate.count < 4
        {
            return null
        }

        return ProRes.codecName(Math.make32(.codecPrivate[0], .codecPrivate[1], .codecPrivate[2], .codecPrivate[3]))
    }

    mtd const isPlayableSubtitle()->bool => .isEnabled and
                                            (not .hasEncodings or .isZlib) and
                                            .kind == SubtitleTrackType and
                                            (.codecId == Utf8SubtitleCodecId or
                                             .codecId == AssSubtitleCodecId or
                                             .codecId == SsaSubtitleCodecId or
                                             .isWebVtt())

    mtd const isWebVtt()->bool     => .codecId == WebVttSubtitleCodecId or .isWebmWebVtt()
    mtd const isWebmWebVtt()->bool => .codecId == WebmWebVttSubtitleCodecId or .codecId == WebmWebVttCaptionCodecId

    mtd const isPictureSubtitle()->bool => .isEnabled and
                                           (not .hasEncodings or .isZlib) and
                                           .kind == SubtitleTrackType and
                                           (.codecId == PgsSubtitleCodecId or
                                            .codecId == VobSubSubtitleCodecId or
                                            .codecId == DvbSubtitleCodecId)

    // Whether this module decodes the track, whatever it carries.
    internal mtd const isPlayable()->bool
    {
        return .isPlayableVideo() or .isPlayableAudio() or .isPlayableSubtitle() or .isPictureSubtitle()
    }

    mtd const pictureSubtitleFormat()->Subtitle.PictureFormat
    {
        return .codecId == PgsSubtitleCodecId ? .Pgs : (.codecId == VobSubSubtitleCodecId ? .VobSub : .Dvb)
    }

    mtd const subtitleFormat()->Subtitle.Format
    {
        if .isWebVtt()
        {
            return .WebVtt
        }

        return .codecId == AssSubtitleCodecId or .codecId == SsaSubtitleCodecId ? .SubStationAlpha : .MatroskaText
    }

    // Whether a Video for Windows header names a codec this decoder reads.
    mtd const isVfwMpeg4()->bool
    {
        if .codecId != VfwCodecId or .codecPrivate.count < Video.BitmapInfoHeaderSize
        {
            return false
        }

        return Video.isMpeg4FourCc(Video.bitmapCompression(.codecPrivate.toSlice()))
    }

    // The setup headers of a picture track, wherever the file states them.
    mtd const videoConfiguration()->[..] const u8
    {
        if .codecId != VfwCodecId
        {
            return .needsInlineSetup() ? .setup.toSlice() : .codecPrivate.toSlice()
        }

        if .codecPrivate.count > Video.BitmapInfoHeaderSize
        {
            return .codecPrivate.toSlice()[Video.BitmapInfoHeaderSize until .codecPrivate.count]
        }

        // A bitmap header that names the codec and nothing more leaves the layer to the stream.
        return .setup.toSlice()
    }

    // Whether the setup headers have to be taken from the first sample.
    mtd const needsInlineSetup()->bool => (.codecId == VfwCodecId and .codecPrivate.count <= Video.BitmapInfoHeaderSize) or
                                          (.isMpeg2() and .codecPrivate.isEmpty()) or
                                          .codecId == ProResCodecId

    // Which coded picture format this track names.
    mtd const pictureKind()->PictureKind
    {
        if .codecId == Vp8CodecId
        {
            return PictureKind.Vp8
        }

        if .codecId == Vp9CodecId
        {
            return PictureKind.Vp9
        }

        if .codecId == Av1CodecId
        {
            return PictureKind.Av1
        }

        if .codecId == RealVideoCodecId
        {
            return PictureKind.RealVideo
        }

        if .codecId == HevcCodecId
        {
            return PictureKind.Hevc
        }

        if .isMpeg2()
        {
            return PictureKind.Mpeg2
        }

        if .codecId == ProResCodecId
        {
            return PictureKind.ProRes
        }

        if .codecId == Mpeg4CodecId or .codecId == VfwCodecId
        {
            return PictureKind.Mpeg4
        }

        return PictureKind.Avc
    }

    mtd const soundEncoding()->SoundFileEncoding
    {
        if .codecId == AacCodecId
        {
            return .AacLc
        }

        if .codecId == Ac3CodecId
        {
            return .Ac3
        }

        if .codecId == Eac3CodecId
        {
            return .Eac3
        }

        if .codecId == DtsCodecId
        {
            return .Dts
        }

        if .codecId == FlacCodecId
        {
            return .Flac
        }

        if .codecId == Mp3CodecId
        {
            return .Mp3
        }

        if .codecId == Mp2CodecId
        {
            return .Mp2
        }

        if .codecId == VorbisCodecId
        {
            return .Vorbis
        }

        if .codecId == OpusCodecId
        {
            return .Opus
        }

        return .Unknown
    }

    // The rate the decoded samples come out at, which for Opus is not the one the track states.
    mtd const decodedSampleRate()->f64 => .soundEncoding() == .Opus ? OpusOutputRate : .sampleRate

    mtd const isPlayableAudio()->bool
    {
        let encoding = .soundEncoding()
        if not .isEnabled or .hasEncodings or .kind != AudioTrackType or encoding == .Unknown
        {
            return false
        }

        if .sampleRate <= 0 or .sampleRate > cast(f64, Swag.U32.Max) or not .channels or .channels > 8
        {
            return false
        }

        return not Audio.packetEncodingNeedsConfig(encoding) or not .codecPrivate.isEmpty()
    }

    mtd const leadingTrimFrames()->u64 fail
    {
        if not .codecDelay
        {
            return 0
        }

        let frames = cast(f64, .codecDelay) * .decodedSampleRate() / 1_000_000_000.0
        if frames > cast(f64, Swag.U32.Max)
        {
            fail UnsupportedFormatError{"Matroska audio codec delay exceeds the supported range"}
        }

        return cast(u64, Math.round(frames))
    }

    // Leaves out the samples a block declares as padding: at the end of the block for a positive
    // duration, and at its beginning for a negative one. A duration longer than one packet goes on
    // into the next ones of the block, which starts at packet `first`.
    mtd applyDiscardPadding(first: u64, nanoseconds: s64)
    {
        let count  = .audioPackets.count - first
        let stated = Math.abs(cast(f64, nanoseconds)) * .decodedSampleRate() / 1_000_000_000.0
        var frames = cast(u64, Math.min(Math.round(stated), cast(f64, Swag.U32.Max)))
        for step in count
        {
            let packet = ref .audioPackets[first + (nanoseconds < 0 ? step : count - 1 - step)]
            let part   = cast(u32, Math.min(frames, cast(u64, packet.sampleFrameCount)))
            if nanoseconds < 0
            {
                packet.omittedBefore = part
            }
            else
            {
                packet.omittedAfter = part
            }

            packet.sampleFrameCount -= part
            .audioFrameCount        -= part
            frames -= part
            .hasOmittedSound        = .hasOmittedSound or part != 0
        }
    }

    mtd const speakerMask(bytes: [..] const u8)->u32 fail
    {
        let encoding = .soundEncoding()

        // AAC states its channel configuration in the decoder setup, and FLAC in its stream
        // information; Dolby and DTS hide it in the first packet.
        if encoding == .Dts
        {
            let packet = .audioPackets[0]
            if packet.sourceOffset > bytes.count or packet.byteSize > bytes.count - packet.sourceOffset
            {
                fail InvalidFormatError{"Matroska DTS audio packet is truncated"}
            }

            return try dtsSpeakerMask(bytes[packet.sourceOffset until packet.sourceOffset + packet.byteSize])
        }

        if encoding != .Ac3 and encoding != .Eac3
        {
            return 0
        }

        let packet = .audioPackets[0]
        if packet.sourceOffset > bytes.count or packet.byteSize > bytes.count - packet.sourceOffset
        {
            fail InvalidFormatError{"Matroska Dolby audio packet is truncated"}
        }

        if encoding == .Eac3
        {
            if packet.byteSize < 5
            {
                fail InvalidFormatError{"Matroska E-AC-3 packet header is truncated"}
            }

            let acmod = packetBits(bytes, packet.sourceOffset, 36, 3)
            let lfeon = packetBits(bytes, packet.sourceOffset, 39, 1) != 0
            return dolbySpeakerMask(acmod, lfeon)
        }

        if packet.byteSize < 7
        {
            fail InvalidFormatError{"Matroska AC-3 packet header is truncated"}
        }

        let acmod       = packetBits(bytes, packet.sourceOffset, 48, 3)
        var lfePosition = 51_u32
        if acmod & 1 and acmod != 1
        {
            lfePosition += 2
        }

        if acmod & 4
        {
            lfePosition += 2
        }

        if acmod == 2
        {
            lfePosition += 2
        }

        let lfeon = packetBits(bytes, packet.sourceOffset, lfePosition, 1) != 0
        return dolbySpeakerMask(acmod, lfeon)
    }
}

// Matroska metadata retained while the mapped stream is indexed.
internal struct Layout
{
    timestampScale:          u64  = DefaultTimestampScale
    durationTicks:           f64
    tracks:                  Array!{Track}
    clusters:                Array!{Element}
    clusterOffsets:          Array!{u64}
    isCut:                   bool        // The stream can end inside an element.
    lateChapters:            Element     // The first lists the walk over the clusters met, if any.
    lateAttachments:         Element
    clusterScanPosition:     u64     // End of the verified Segment-level element walk.
    audioTracks:             Array!{u64}
    subtitleTracks:          Array!{u64}
    pictureSubtitleTracks:   Array!{u64}
    selectedVideo:           u64  = NoTrack
    laceSizes:               Array!{u64}
    segment:                 Element
    scanPosition:            u64
    indexComplete:           bool
    indexPictures:           bool = true
    lastClusterTimestamp:    s64
    hasClusterTimestamp:     bool
    videoChunkEnds:          Array!{u64}
    restoredPacket:          Array!{u8}     // One packet with its stripped header put back, while it is classified.
    cues:                    Array!{CueEntry}
    releasedThrough:         u64      // File offset below which the walk has handed its pages back.
    stopAtSync:              bool     // Whether a cluster is read only up to its first clean picture, for a key picture read alone.
    audioOnly:               bool     // The segment has playable sound and no playable picture; `selectedVideo` is an empty stand-in.
    unavailablePictureCodec: String
    hasTrackTable:           bool     // Every declared track is in `tracks`.
}

// How far behind the walk the mapped pages are handed back, and in what steps.
//
// A walk reads the whole film, and every page it touches stays charged to the process until it
// is released. The decoder reads its payloads from the clusters just behind the index, so those
// stay; everything further back is only the memory the process would otherwise seem to hold.
private const ScanReleaseKeepBytes = 64 * 1024 * 1024_u64

// How a seek without a cue table places itself: how far it looks for the next cluster from an
// estimated offset, how many estimates it makes, and how much earlier than the target each one
// aims, as a fraction of the duration, so a cluster found just after the estimate still precedes
// the target.
private const ClusterSearchWindow   = 32 * 1024 * 1024_u64
private const ClusterSearchAttempts = 8
private const ClusterSearchLead     = 0.01

// How many clusters past a cue a key picture read alone looks for its clean picture.
private const KeyPictureClusters   = 4
private const ScanReleaseStepBytes = 16 * 1024 * 1024_u64

private impl Layout
{
    // Closes an unknown-size Cluster at the next Segment child rather than consuming the whole
    // Segment. Cluster payloads are ordinary EBML children, so their declared sizes are skipped
    // before testing the next identifier; bytes inside a Block cannot look like a boundary.
    mtd boundUnknownCluster(cursor: *Cursor, cluster: Element, segmentEnd: u64)->Element fail
    {
        if cluster.id != ClusterId or not cluster.isUnknown
        {
            return cluster
        }

        var position = cluster.data
        while position < segmentEnd
        {
            try cursor.seek(position)
            if cursor.atEnd(segmentEnd)
            {
                return Element{cluster.id, cluster.data, position, true}
            }

            let child = try cursor.readElement(segmentEnd)
            if child.id == SeekHeadId or
               child.id == InfoId or
               child.id == TracksId or
               child.id == ClusterId or
               child.id == CuesId or
               child.id == AttachmentsId or
               child.id == ChaptersId or
               child.id == TagsId
            {
                return Element{cluster.id, cluster.data, position, true}
            }

            if child.isUnknown
            {
                fail InvalidFormatError{"Matroska Cluster contains an unknown-size child"}
            }

            position = child.end
        }

        return Element{cluster.id, cluster.data, segmentEnd, true}
    }

    // Reads a Segment child and resolves an unknown-size Cluster to its next level-one sibling.
    mtd readSegmentElement(cursor: *Cursor, segment: Element)->Element fail
    {
        let element = try cursor.readElement(segment.end)
        return try .boundUnknownCluster(cursor, element, segment.end)
    }

    // Parses the EBML hierarchy and indexes block payloads without reading them.
    mtd parse(bytes: [..] const u8, cancelled: maybe *u32 = null, indexPictures: bool = true)->bool fail
    {
        .indexPictures = indexPictures
        var container = try .openContainer(bytes)
        .segment = container.segment
        if not (try .parseSegment(ref container.cursor, container.segment, cancelled))
        {
            return false
        }

        for cluster in .clusters
        {
            if cancelled and Atomic.get(cancelled)
            {
                return false
            }

            if not (try .parseCluster(ref container.cursor, cluster, cancelled))
            {
                return false
            }
        }

        let video = ref .tracks[.selectedVideo]
        if not .audioOnly
        {
            video.flushField()
        }

        if indexPictures and not .audioOnly and video.videoSamples.isEmpty()
        {
            fail InvalidFormatError{"Matroska video track has no blocks"}
        }

        return true
    }

    // Reads only the bounded metadata needed to choose and configure a decoder.
    mtd parseMetadata(bytes: [..] const u8, readCues = true) fail
    {
        var container = try .openContainer(bytes)
        let cursor    = ref container.cursor
        let segment   = container.segment
        .segment      = segment
        .scanPosition = segment.data
        var targets:   MetadataTargets
        var hasTracks: bool

        try cursor.seek(segment.data)
        while not cursor.atEnd(segment.end) and not hasTracks
        {
            let element = try cursor.readElement(segment.end)
            switch element.id
            {
            case SeekHeadId:
                targets = try .parseSeekHead(cursor, element, segment)
                if targets.info != NoOffset
                {
                    try .parseMetadataElement(cursor, targets.info, InfoId, segment)
                }

                if targets.tracks != NoOffset
                {
                    try .parseMetadataElement(cursor, targets.tracks, TracksId, segment)
                    try .selectTracks()
                    hasTracks = true
                }

                // The cue table is an index, not content. A file whose tail never made it to disk
                // still holds every picture it wrote, and is played by reading through it rather
                // than by seeking, so a cue table that is not there is not a reason to refuse it.
                if readCues and hasTracks and targets.cues != NoOffset
                {
                    let mark = cursor.position
                    catch .parseMetadataElement(cursor, targets.cues, CuesId, segment)
                    {
                        .cues.clear()
                        try cursor.seek(mark)
                    }
                }

            case InfoId:
                try .parseInfo(cursor, element)

            case TracksId:
                try .parseTracks(cursor, element)
                try .selectTracks()
                hasTracks = true

            case CuesId:
                if hasTracks
                {
                    try .parseCues(cursor, element)
                }

            case ClusterId:
                fail InvalidFormatError{"Matroska metadata is not indexed before media data"}
            }

            try cursor.seek(element.end)
        }

        if not hasTracks
        {
            fail InvalidFormatError{"Matroska segment has no track metadata"}
        }

        if .selectedVideo == NoTrack
        {
            try .selectTracks()
        }
    }

    // Hands back the pages the walk has left far enough behind; see [[ScanReleaseKeepBytes]].
    mtd releaseScanned(bytes: [..] const u8)
    {
        if .releasedThrough > .scanPosition
        {
            .releasedThrough = .scanPosition
        }

        if .scanPosition < .releasedThrough + ScanReleaseKeepBytes + ScanReleaseStepBytes
        {
            return
        }

        let end = Math.min(.scanPosition - ScanReleaseKeepBytes, bytes.count)
        File.MappedRegion.releasePages(bytes[.releasedThrough until end])
        .releasedThrough = end
    }

    // Keeps a list met behind the first cluster, which a file without a seek table announces nowhere.
    mtd noteList(element: Element)
    {
        switch element.id
        {
        case ChaptersId where not .lateChapters.id:       .lateChapters = element
        case AttachmentsId where not .lateAttachments.id: .lateAttachments = element
        }
    }

    // Extends the block index by complete clusters until `sampleCount` pictures are available.
    mtd indexUntil(bytes: [..] const u8, sampleCount: u64, cancelled: maybe *u32 = null, paused: maybe *u32 = null)->bool fail
    {
        if .indexComplete
        {
            return true
        }

        var cursor = .openCursor(bytes)
        try cursor.seek(.scanPosition)
        while not cursor.atEnd(.segment.end) and .tracks[.selectedVideo].videoSamples.count < sampleCount
        {
            while paused and Atomic.get(paused)
            {
                if cancelled and Atomic.get(cancelled)
                {
                    return false
                }

                Threading.Thread.sleep(1_ms)
            }

            if cancelled and Atomic.get(cancelled)
            {
                return false
            }

            let element = try .readSegmentElement(ref cursor, .segment)
            .noteList(element)
            if element.id == ClusterId and not (try .parseCluster(ref cursor, element, cancelled, paused))
            {
                return false
            }

            .scanPosition = element.end
            .releaseScanned(bytes)
            try cursor.seek(element.end)
        }

        // The walk is done when there is nothing left to read, which is not always where the
        // segment says it ends: a file whose tail never made it to disk stops earlier, and a
        // reader that waits for the declared end waits forever.
        if cursor.atEnd(.segment.end)
        {
            .scanPosition  = .segment.end
            .indexComplete = true
            .tracks[.selectedVideo].flushField()
            if .indexPictures and not .tracks[.selectedVideo].videoSamples.count
            {
                fail InvalidFormatError{"Matroska video track has no blocks"}
            }
        }

        return true
    }

    // Reports whether every playable sound track is indexed through `timestampNanoseconds`.
    //
    // A file whose sound this module cannot read has nothing to index and nothing to wait for, so
    // the answer is yes. Answering no there made the window scan walk the whole file looking for
    // packets that were never going to appear: a seek in a fourteen-gigabyte film whose only
    // tracks are unsupported never returned.
    internal mtd const hasAudioThrough(timestampNanoseconds: s64)->bool
    {
        if .audioTracks.isEmpty()
        {
            return true
        }

        for trackIndex in .audioTracks
        {
            let track = ref .tracks[trackIndex]
            if not track.hasAudioStart or not track.audioFrameCount
            {
                return false
            }

            let duration = cast(f64, track.audioFrameCount) * 1_000_000_000.0 / track.decodedSampleRate()
            if cast(f64, track.audioStart) + duration <= cast(f64, timestampNanoseconds)
            {
                return false
            }
        }

        return true
    }

    mtd const hasMediaThrough(timestampNanoseconds: s64)->bool
    {
        if not .hasAudioThrough(timestampNanoseconds)
        {
            return false
        }

        if .subtitleTracks.isEmpty() and .pictureSubtitleTracks.isEmpty()
        {
            return true
        }

        return .hasClusterTimestamp and .lastClusterTimestamp >= timestampNanoseconds
    }

    // Returns whether tracks play beside the pictures.
    mtd const hasTimedTracks()->bool => .audioTracks.count or .subtitleTracks.count or .pictureSubtitleTracks.count

    // Extends a sound and timed-text window until every playable track reaches the timestamp.
    mtd indexAudioThrough(bytes: [..] const u8, timestampNanoseconds: s64, cancelled: maybe *u32 = null, paused: maybe *u32 = null)->bool fail
    {
        if .indexComplete or .hasMediaThrough(timestampNanoseconds)
        {
            return true
        }

        var cursor = .openCursor(bytes)
        try cursor.seek(.scanPosition)
        while not cursor.atEnd(.segment.end) and not .hasMediaThrough(timestampNanoseconds)
        {
            while paused and Atomic.get(paused)
            {
                if cancelled and Atomic.get(cancelled)
                {
                    return false
                }

                Threading.Thread.sleep(1_ms)
            }

            if cancelled and Atomic.get(cancelled)
            {
                return false
            }

            let element = try .readSegmentElement(ref cursor, .segment)
            .noteList(element)
            if element.id == ClusterId and not (try .parseCluster(ref cursor, element, cancelled, paused))
            {
                return false
            }

            .scanPosition = element.end
            .releaseScanned(bytes)
            try cursor.seek(element.end)
        }

        if cursor.atEnd(.segment.end)
        {
            .scanPosition  = .segment.end
            .indexComplete = true
        }

        return true
    }

    // Keeps the requested picture plus one complete following cluster indexed.
    //
    // The following cluster is the H.264 reorder queue: pictures stored just beyond a cluster
    // boundary may still be presented before its tail. Its size comes from the container rather
    // than from a time or frame-count heuristic.
    mtd indexWindow(bytes: [..] const u8, sampleIndex: u64, cancelled: maybe *u32 = null)->bool fail
    {
        if .tracks[.selectedVideo].videoSamples.count <= sampleIndex
        {
            if sampleIndex == Swag.U64.Max
            {
                fail OverflowError{"Matroska frame index exceeds the supported range"}
            }

            if not (try .indexUntil(bytes, sampleIndex + 1, cancelled))
            {
                return false
            }
        }

        while not .indexComplete
        {
            var followingClusters = 0_u32
            for chunkEnd in .videoChunkEnds where chunkEnd > sampleIndex
            {
                followingClusters += 1
            }

            if followingClusters >= 2
            {
                break
            }

            let count = .tracks[.selectedVideo].videoSamples.count
            if count == Swag.U64.Max
            {
                fail OverflowError{"Matroska video sample table is too large"}
            }

            if not (try .indexUntil(bytes, count + 1, cancelled))
            {
                return false
            }
        }

        return true
    }

    // Discards packet locations from the old playback window and resumes at a cue cluster.
    mtd resetMediaAt(clusterOffset: u64) fail
    {
        if clusterOffset < .segment.data or clusterOffset >= .segment.end
        {
            fail InvalidFormatError{"Matroska cue position exceeds the segment"}
        }

        for ref track in .tracks
        {
            track.videoSamples.clear()
            track.fields.restart()
            track.hasWaitingField = false
            track.undisplayed.clear()
            track.pendingUndisplayed    = 0
            track.pendingUndisplayedKey = false
            track.realVideoClock        = {}
            track.audioPackets.clear()
            track.subtitleSamples.clear()
            track.hasOmittedSound = false
            track.audioFrameCount = 0
            track.audioStart      = 0
            track.hasAudioStart   = false
        }

        .videoChunkEnds.clear()
        .scanPosition         = clusterOffset
        .indexComplete        = false
        .lastClusterTimestamp = 0
        .hasClusterTimestamp  = false
    }

    // Finds a cluster that starts at or before `timestampNanoseconds`, in a file without a cue table.
    //
    // Walking from the first cluster reads every picture before the target, which for the end of a
    // film across a network share is the whole film. The duration and the segment size place an
    // estimate instead, the next cluster is found by its identifier, and the estimate moves back
    // while that cluster starts after the target. Indexing then walks forward from it as it walks
    // from a cue, so the seek lands on the same picture; only the reading before it shrinks. Returns
    // the start of the segment when no cluster qualifies.
    internal mtd clusterBefore(bytes: [..] const u8, timestampNanoseconds: u64, cancelled: maybe *u32 = null)->u64 fail
    {
        let start    = .segment.data
        let end      = Math.min(.segment.end, bytes.count)
        let duration = .durationTicks * cast(f64, .timestampScale)
        if duration <= 0 or end <= start
        {
            return start
        }

        let target   = Math.min(cast(f64, timestampNanoseconds), duration)
        var fraction = target / duration - ClusterSearchLead
        for ClusterSearchAttempts
        {
            if fraction <= 0
            {
                break
            }

            let guess = start + cast(u64, fraction * cast(f64, end - start))
            let found = .nextClusterFrom(bytes, guess, end)
            if found.offset == NoOffset
            {
                // Nothing within reach, which is the unwritten tail of a file cut short.
                fraction -= ClusterSearchLead * 4
                continue
            }

            if not (try .hasTopLevelClusterAt(bytes, found.offset, cancelled))
            {
                return try .verifiedClusterBefore(bytes, timestampNanoseconds)
            }

            let foundNanoseconds = cast(f64, found.timestamp) * cast(f64, .timestampScale)
            if foundNanoseconds <= target
            {
                return found.offset
            }

            fraction -= (foundNanoseconds - target) / duration + ClusterSearchLead
        }

        return start
    }

    // Verifies a Cluster boundary by walking Segment-level headers as far as the candidate.
    // The verified prefix survives packet-window seeks. A known-size Cluster is skipped in
    // one step, so picture payloads never supply a candidate boundary.
    internal mtd hasTopLevelClusterAt(bytes: [..] const u8, offset: u64, cancelled: maybe *u32 = null)->bool fail
    {
        if offset < .segment.data or offset >= .segment.end
        {
            return false
        }

        if offset >= .clusterScanPosition
        {
            var cursor = .openCursor(bytes)
            try cursor.seek(Math.max(.clusterScanPosition, .segment.data))
            while cursor.position <= offset and not cursor.atEnd(.segment.end)
            {
                if cancelled and Atomic.get(cancelled)
                {
                    fail BadParameterError{"video reader operation was cancelled"}
                }

                let position = cursor.position
                let element  = try .readSegmentElement(ref cursor, .segment)
                if element.id == ClusterId
                {
                    .clusters.add(element)
                    .clusterOffsets.add(position)
                }

                .clusterScanPosition = element.end
                try cursor.seek(element.end)
            }
        }

        var low  = 0_u64
        var high = .clusterOffsets.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let found  = .clusterOffsets[middle]
            if found == offset
            {
                return true
            }

            if found < offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return false
    }

    // Returns the latest verified cluster whose timestamp does not exceed the target.
    mtd verifiedClusterBefore(bytes: [..] const u8, timestampNanoseconds: u64)->u64 fail
    {
        let target = timestampNanoseconds / .timestampScale
        var index  = .clusters.count
        while index
        {
            index -= 1
            var cursor = .openCursor(bytes)
            let time   = try .clusterTimestamp(ref cursor, .clusters[index])
            if time <= target
            {
                return .clusterOffsets[index]
            }
        }

        return .segment.data
    }

    // Reads a cluster timestamp from its bounded children; Matroska does not require it first.
    mtd clusterTimestamp(cursor: *Cursor, cluster: Element)->u64 fail
    {
        try cursor.seek(cluster.data)
        while cursor.position < cluster.end
        {
            let element = try cursor.readElement(cluster.end)
            if element.id == ClusterTimestampId
            {
                return try cursor.readUnsigned(element)
            }

            try cursor.seek(element.end)
        }

        fail InvalidFormatError{"Matroska cluster has no timestamp"}
    }

    // Returns the first cluster at or after `from`, within [[ClusterSearchWindow]], with its timestamp.
    mtd nextClusterFrom(bytes: [..] const u8, from, end: u64)->{offset: u64, timestamp: u64}
    {
        let limit    = Math.min(end, from + ClusterSearchWindow)
        var position = from
        while position + 4 <= limit
        {
            if bytes[position] == 0x1F and
               bytes[position + 1] == 0x43 and
               bytes[position + 2] == 0xB6 and
               bytes[position + 3] == 0x75
            {
                let timestamp = catch .clusterTimestampAt(bytes, position)
                {
                    position += 1
                    continue
                }

                return {position, timestamp}
            }

            position += 1
        }

        return {NoOffset, 0}
    }

    // Reads the timestamp of the cluster at `offset`, failing when the bytes there are not one.
    mtd clusterTimestampAt(bytes: [..] const u8, offset: u64)->u64 fail
    {
        var cursor = .openCursor(bytes)
        try cursor.seek(offset)
        let cluster = try cursor.readElement(.segment.end)
        if cluster.id != ClusterId
        {
            fail InvalidFormatError{"Matroska cluster expected"}
        }

        let first = try cursor.readElement(cluster.end)
        if first.id != ClusterTimestampId
        {
            fail InvalidFormatError{"Matroska cluster timestamp expected"}
        }

        return try cursor.readUnsigned(first)
    }

    // Finds the last cue not later than `timestampNanoseconds`.
    mtd const cueAtOrBefore(timestampNanoseconds: u64)->maybe *const CueEntry
    {
        if .cues.isEmpty()
        {
            return null
        }

        let timestamp = timestampNanoseconds / .timestampScale
        var low       = 0_u64
        var high      = .cues.count
        while low + 1 < high
        {
            let middle = low + (high - low) / 2
            if .cues[middle].timestamp <= timestamp
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return .cues[low].timestamp <= timestamp ? ref .cues[low] : null
    }

    // Finds the first random-access point not earlier than `timestampNanoseconds`.
    mtd const cueAtOrAfter(timestampNanoseconds: u64)->maybe *const CueEntry
    {
        if .cues.isEmpty()
        {
            return null
        }

        var timestamp = timestampNanoseconds / .timestampScale
        if timestampNanoseconds % .timestampScale
        {
            timestamp += 1
        }

        var low  = 0_u64
        var high = .cues.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .cues[middle].timestamp < timestamp
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low < .cues.count ? ref .cues[low] : null
    }

    // Returns the end of the complete cluster containing `sampleCount` pictures.
    mtd const videoWindowEnd(sampleCount: u64)->u64
    {
        for count in .videoChunkEnds where count >= sampleCount
        {
            return count
        }

        return .tracks[.selectedVideo].videoSamples.count
    }

    // Reads elements of the segment, whose last one may be incomplete.
    mtd const openCursor(bytes: [..] const u8)->Cursor => Cursor{bytes: bytes, isCut: .isCut}

    mtd openContainer(bytes: [..] const u8, prefix = false)->Container fail
    {
        var result: #returntype = Container{Cursor.open(bytes), {}}
        if not bytes.count
        {
            fail InvalidFormatError{"Matroska stream is empty"}
        }

        let header = try result.cursor.readElement(bytes.count)
        if header.id != EbmlId or (prefix and header.isUnknown)
        {
            fail InvalidFormatError{"Matroska stream has no EBML header"}
        }

        try .parseHeader(ref result.cursor, header)
        try result.cursor.seek(header.end)

        var hasSegment: bool
        while result.cursor.position < bytes.count
        {
            let element = try result.cursor.readElement(bytes.count, allowCutSegment: true)
            if element.id == SegmentId
            {
                // A recording that stopped, or a download, can end before its segment does.
                .isCut              = not prefix and element.isUnknown
                result.cursor.isCut = .isCut
                result.segment      = element
                hasSegment          = true
                break
            }

            try result.cursor.seek(element.end)
        }

        if not hasSegment
        {
            fail InvalidFormatError{"Matroska stream has no segment"}
        }

        return result
    }

    mtd parseSeekHead(cursor: *Cursor, seekHead, segment: Element)->MetadataTargets fail
    {
        var result: #returntype
        try cursor.seek(seekHead.data)
        while cursor.position < seekHead.end
        {
            let element = try cursor.readElement(seekHead.end)
            if element.id == SeekId
            {
                var targetId, relative:     u64
                var hasTarget, hasPosition: bool
                try cursor.seek(element.data)
                while cursor.position < element.end
                {
                    let field = try cursor.readElement(element.end)
                    switch field.id
                    {
                    case SeekTargetId:
                        targetId  = try cursor.readUnsigned(field)
                        hasTarget = true

                    case SeekPositionId:
                        relative    = try cursor.readUnsigned(field)
                        hasPosition = true
                    }

                    try cursor.seek(field.end)
                }

                if hasTarget and hasPosition
                {
                    if relative > segment.end - segment.data
                    {
                        // What a cut stream lost cannot be read, and is not needed to play the rest.
                        if .isCut
                        {
                            try cursor.seek(element.end)
                            continue
                        }

                        fail InvalidFormatError{"Matroska seek position exceeds the segment"}
                    }

                    let absolute = segment.data + relative
                    if targetId == InfoId
                    {
                        result.info = absolute
                    }
                    else if targetId == TracksId
                    {
                        result.tracks = absolute
                    }
                    else if targetId == CuesId
                    {
                        result.cues = absolute
                    }
                }
            }

            try cursor.seek(element.end)
        }

        return result
    }

    #[Swag.Propagate]
    mtd parseMetadataElement(cursor: *Cursor, offset: u64, expectedId: u32, segment: Element) fail
    {
        cursor.seek(offset)
        let element = cursor.readElement(segment.end)
        if element.id != expectedId
        {
            fail InvalidFormatError{"Matroska seek entry points to the wrong element"}
        }

        if expectedId == InfoId
        {
            .parseInfo(cursor, element)
        }
        else if expectedId == TracksId
        {
            .parseTracks(cursor, element)
        }
        else
        {
            .parseCues(cursor, element)
        }
    }

    mtd parseHeader(cursor: *Cursor, header: Element) fail
    {
        var docType: String
        try cursor.seek(header.data)
        while cursor.position < header.end
        {
            let element = try cursor.readElement(header.end)
            if element.id == DocTypeId
            {
                docType = try cursor.readString(element)
            }

            try cursor.seek(element.end)
        }

        if docType != "matroska" and docType != "webm"
        {
            fail InvalidFormatError{"EBML document type is not Matroska or WebM"}
        }
    }

    // Records clusters in the first pass so tracks may legally follow media data.
    mtd parseSegment(cursor: *Cursor, segment: Element, cancelled: maybe *u32 = null)->bool fail
    {
        try cursor.seek(segment.data)
        while not cursor.atEnd(segment.end)
        {
            if cancelled and Atomic.get(cancelled)
            {
                return false
            }

            let offset  = cursor.position
            let element = try .readSegmentElement(cursor, segment)
            .noteList(element)
            switch element.id
            {
            case InfoId:
                try .parseInfo(cursor, element)

            case TracksId:
                try .parseTracks(cursor, element)
                try .selectTracks()

            case ClusterId:
                .clusters.add(element)
                .clusterOffsets.add(offset)
            }

            try cursor.seek(element.end)
        }

        .clusterScanPosition = segment.end
        if .selectedVideo == NoTrack
        {
            try .selectTracks()
        }

        return true
    }

    mtd parseInfo(cursor: *Cursor, info: Element) fail
    {
        try cursor.seek(info.data)
        while cursor.position < info.end
        {
            let element = try cursor.readElement(info.end)
            switch element.id
            {
            case TimestampScaleId: .timestampScale = try cursor.readUnsigned(element)
            case DurationId:       .durationTicks = try cursor.readFloat(element)
            }

            try cursor.seek(element.end)
        }

        try .validateInfoTiming()
    }

    // Reject declared durations that cannot fit the nanosecond timeline used for seeking.
    internal mtd validateInfoTiming() fail
    {
        if not .timestampScale or .timestampScale > cast(u64, Swag.S64.Max)
        {
            fail InvalidFormatError{"Matroska timestamp scale exceeds the supported range"}
        }

        if not Math.isFinite(.durationTicks) or .durationTicks < 0
        {
            fail InvalidFormatError{"Matroska duration is not finite and non-negative"}
        }

        if .durationTicks > 0 and .durationTicks >= cast(f64, Swag.U64.Max) / cast(f64, .timestampScale)
        {
            fail InvalidFormatError{"Matroska duration exceeds the supported timestamp range"}
        }
    }

    mtd parseTracks(cursor: *Cursor, tracks: Element) fail
    {
        try cursor.seek(tracks.data)
        while cursor.position < tracks.end
        {
            let element = try cursor.readElement(tracks.end)
            if element.id == TrackEntryId
            {
                var track: Track
                try .parseTrack(cursor, element, ref track)
                for existing in .tracks where existing.number == track.number
                {
                    fail InvalidFormatError{"Matroska track number is already declared"}
                }

                .tracks.add(#move track)
            }

            try cursor.seek(element.end)
        }
    }

    // Reads only cue timestamps and cluster offsets for the selected picture track.
    #[Swag.Propagate]
    mtd parseCues(cursor: *Cursor, cues: Element) fail
    {
        cursor.seek(cues.data)
        while cursor.position < cues.end
        {
            let element = cursor.readElement(cues.end)
            if element.id == CuePointId
            {
                .parseCuePoint(cursor, element)
            }

            cursor.seek(element.end)
        }
    }

    mtd parseCuePoint(cursor: *Cursor, point: Element) fail
    {
        var timestamp:    u64
        var hasTimestamp: bool
        var clusterOffset = NoOffset
        try cursor.seek(point.data)
        while cursor.position < point.end
        {
            let element = try cursor.readElement(point.end)
            switch element.id
            {
            case CueTimeId:
                timestamp    = try cursor.readUnsigned(element)
                hasTimestamp = true

            case CueTrackPositionsId:
                let offset = try .parseCueTrackPosition(cursor, element)
                if offset != NoOffset
                {
                    clusterOffset = offset
                }
            }

            try cursor.seek(element.end)
        }

        if not hasTimestamp or clusterOffset == NoOffset
        {
            return
        }

        if not .cues.isEmpty() and timestamp < .cues[.cues.count - 1].timestamp
        {
            fail InvalidFormatError{"Matroska cue timestamps are not ordered"}
        }

        .cues.add({timestamp, clusterOffset})
    }

    mtd parseCueTrackPosition(cursor: *Cursor, position: Element)->u64 fail
    {
        var track, relative:       u64
        var hasTrack, hasPosition: bool
        try cursor.seek(position.data)
        while cursor.position < position.end
        {
            let element = try cursor.readElement(position.end)
            switch element.id
            {
            case CueTrackId:
                track    = try cursor.readUnsigned(element)
                hasTrack = true

            case CueClusterPositionId:
                relative    = try cursor.readUnsigned(element)
                hasPosition = true
            }

            try cursor.seek(element.end)
        }

        if not hasTrack or not hasPosition or track != .tracks[.selectedVideo].number
        {
            return NoOffset
        }

        if relative > .segment.end - .segment.data
        {
            fail InvalidFormatError{"Matroska cue position exceeds the segment"}
        }

        return .segment.data + relative
    }

    #[Swag.Propagate]
    mtd parseTrack(cursor: *Cursor, entry: Element, track: *Track) fail
    {
        cursor.seek(entry.data)
        while cursor.position < entry.end
        {
            let element = cursor.readElement(entry.end)
            switch element.id
            {
            case TrackNumberId:              track.number = cursor.readUnsigned(element)
            case TrackTypeId:                track.kind = cursor.readUnsigned(element)
            case TrackUidId:                 track.uid = cursor.readUnsigned(element)
            case FlagEnabledId:              track.isEnabled = cursor.readUnsigned(element) != 0
            case FlagDefaultId:              track.isDefault = cursor.readUnsigned(element) != 0
            case FlagForcedId:               track.isForced = cursor.readUnsigned(element) != 0
            case DefaultDurationId:          track.defaultDuration = cursor.readUnsigned(element)
            case NameId:                     track.name = cursor.readString(element)
            case LanguageId, LanguageIetfId: track.language = cursor.readString(element)
            case CodecIdId:                  track.codecId = cursor.readString(element)
            case CodecPrivateId:             track.codecPrivate = cursor.readBytes(element)
            case CodecDelayId:               track.codecDelay = cursor.readUnsigned(element)
            case SeekPreRollId:              track.seekPreRoll = cursor.readUnsigned(element)
            case ContentEncodingsId:         .parseContentEncodings(cursor, element, track)
            case VideoId:                    .parseVideo(cursor, element, track)
            case AudioId:                    .parseAudio(cursor, element, track)
            }

            cursor.seek(element.end)
        }

        if not track.number
        {
            fail InvalidFormatError{"Matroska track has no positive track number"}
        }

        if track.codecId.isEmpty()
        {
            fail InvalidFormatError{"Matroska track has no codec identifier"}
        }

        // Packets are timed with the coded channels of HE-AAC, which writers describe or not.
        if track.soundEncoding() == .AacLc
        {
            var unread: ByteSource
            let format = catch Audio.aacFormat(track.codecPrivate.toSlice(), ref unread, []) orelse {}
            if format.coreSampleRate
            {
                track.sampleRate = format.coreSampleRate
                track.channels   = format.coreChannels
            }
        }
    }

    // Reads what was done to the frames of a track before they were stored.
    //
    // The one thing done to them that this reader undoes is header stripping: a writer that knows
    // every frame of a track begins with the same bytes stores them once and takes them off, which
    // is what mkvmerge does by default to several codecs. Anything else — a compressed or an
    // encrypted track — is recorded as an encoding this reader cannot undo, and the track is not
    // offered rather than offered wrong. Pictures and subtitles are the exception: writers compress
    // them with zlib. Pictures are restored when they are decoded, and subtitles, whose packets are
    // few, when the index reads them.
    mtd parseContentEncodings(cursor: *Cursor, encodings: Element, track: *Track) fail
    {
        var count = 0_u32
        while not cursor.atEnd(encodings.end)
        {
            let element = try cursor.readElement(encodings.end)
            if element.id == ContentEncodingId
            {
                count += 1
                if count > 1 or not try .parseContentEncoding(cursor, element, track)
                {
                    track.hasEncodings = true
                    track.isZlib       = track.isZlib and count == 1
                }
            }

            try cursor.seek(element.end)
        }

        if not count
        {
            track.hasEncodings = true
        }
    }

    // Reads one encoding and answers whether it is one this reader undoes.
    mtd parseContentEncoding(cursor: *Cursor, encoding: Element, track: *Track)->bool fail
    {
        var encodingScope = 1_u64
        var kind          = 0_u64
        var algorithm     = Swag.U64.Max
        var stripped: Array!{u8}
        while not cursor.atEnd(encoding.end)
        {
            let element = try cursor.readElement(encoding.end)
            switch element.id
            {
            case ContentEncodingScopeId:
                encodingScope = try cursor.readUnsigned(element)

            case ContentEncodingTypeId:
                kind = try cursor.readUnsigned(element)

            case ContentCompressionId:

                // A compression that names no algorithm is zlib.
                algorithm = ZlibAlgorithm
                while not cursor.atEnd(element.end)
                {
                    let field = try cursor.readElement(element.end)
                    switch field.id
                    {
                    case ContentCompAlgoId:     algorithm = try cursor.readUnsigned(field)
                    case ContentCompSettingsId: stripped = try cursor.readBytes(field)
                    }

                    try cursor.seek(field.end)
                }
            }

            try cursor.seek(element.end)
        }

        // Scope one is the frames themselves; the other scopes describe what was done to the
        // private data or to a later encoding, and neither is a thing this reader undoes.
        if encodingScope != 1 or kind != 0 or algorithm != HeaderStrippingAlgorithm
        {
            track.isZlib = encodingScope == 1 and kind == 0 and algorithm == ZlibAlgorithm
            return false
        }

        track.headerStrip = #move stripped
        return true
    }

    mtd parseVideo(cursor: *Cursor, video: Element, track: *Track) fail
    {
        try cursor.seek(video.data)
        while cursor.position < video.end
        {
            let element = try cursor.readElement(video.end)
            switch element.id
            {
            case PixelWidthId:
                let width = try cursor.readUnsigned(element)
                if width > cast(u64, Swag.S32.Max)
                {
                    fail InvalidFormatError{"Matroska video width exceeds the supported range"}
                }

                track.width = cast(s32, width)

            case PixelHeightId:
                let height = try cursor.readUnsigned(element)
                if height > cast(u64, Swag.S32.Max)
                {
                    fail InvalidFormatError{"Matroska video height exceeds the supported range"}
                }

                track.height = cast(s32, height)

            case DisplayWidthId:
                track.displayWidth = try cursor.readUnsigned(element)

            case DisplayHeightId:
                track.displayHeight = try cursor.readUnsigned(element)

            case DisplayUnitId:
                track.displayUnit = try cursor.readUnsigned(element)

            case ColourId:
                try .parseColour(cursor, element, track)
            }

            try cursor.seek(element.end)
        }
    }

    // Reads the matrix a track declares for pictures whose own headers leave it out.
    mtd parseColour(cursor: *Cursor, colour: Element, track: *Track) fail
    {
        try cursor.seek(colour.data)
        while cursor.position < colour.end
        {
            let element = try cursor.readElement(colour.end)
            if element.id == MatrixCoefficientsId
            {
                let matrix = try cursor.readUnsigned(element)
                track.matrixCoefficients = matrix <= Swag.U8.Max ? cast(u16, matrix) : UnspecifiedMatrix
            }

            try cursor.seek(element.end)
        }
    }

    mtd parseAudio(cursor: *Cursor, audio: Element, track: *Track) fail
    {
        try cursor.seek(audio.data)
        while cursor.position < audio.end
        {
            let element = try cursor.readElement(audio.end)
            switch element.id
            {
            case SamplingFrequencyId, OutputSamplingFreqId:
                track.sampleRate = try cursor.readFloat(element)

            case ChannelsId:
                let channels = try cursor.readUnsigned(element)
                if channels > Swag.U32.Max
                {
                    fail InvalidFormatError{"Matroska audio channel count exceeds the supported range"}
                }

                track.channels = cast(u32, channels)

            case BitDepthId:
                let bits = try cursor.readUnsigned(element)
                if bits > Swag.U32.Max
                {
                    fail InvalidFormatError{"Matroska audio bit depth exceeds the supported range"}
                }

                track.bitsPerSample = cast(u32, bits)
            }

            try cursor.seek(element.end)
        }
    }

    // Chooses one default picture track and every playable sound and subtitle track.
    mtd selectTracks() fail
    {
        .hasTrackTable = true
        var firstVideoCodec: String
        for track, index in .tracks where track.kind == VideoTrackType and track.isEnabled
        {
            if firstVideoCodec.isEmpty()
            {
                firstVideoCodec = String.from(track.codecId.toString())
            }

            if not track.isPlayableVideo()
            {
                continue
            }

            if .selectedVideo == NoTrack or (track.isDefault and not .tracks[.selectedVideo].isDefault)
            {
                .selectedVideo = index
            }
        }

        if .selectedVideo == NoTrack
        {
            var hasSound = false
            for track in .tracks where track.isPlayableAudio()
            {
                hasSound = true
                break
            }

            if not hasSound
            {
                if not firstVideoCodec.isEmpty()
                {
                    fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support Matroska codec '%'", firstVideoCodec.toString()))}
                }

                fail InvalidFormatError{"Matroska segment has no enabled video track"}
            }

            // The cluster index still has a picture slot to count, but no block names its number.
            var standIn: Track
            standIn.kind      = VideoTrackType
            standIn.number    = Swag.U64.Max
            standIn.isEnabled = true
            .selectedVideo    = .tracks.count
            .tracks.add(#move standIn)
            .audioOnly = true
            .unavailablePictureCodec = #move firstVideoCodec
        }

        // Put the default track first so existing callers keep a useful zero index.
        for wantDefault in [true, false]
        {
            for track, index in .tracks where track.isPlayableAudio() and track.isDefault == wantDefault
            {
                .audioTracks.add(index)
            }

            for track, index in .tracks where track.isPlayableSubtitle() and track.isDefault == wantDefault
            {
                .subtitleTracks.add(index)
            }

            for track, index in .tracks where track.isPictureSubtitle() and track.isDefault == wantDefault
            {
                .pictureSubtitleTracks.add(index)
            }
        }
    }

    // Indexes a cluster in one forward pass.
    //
    // Muxers normally put Timestamp before the first block, so packets are indexed as their
    // headers are encountered. Matroska does not require that order: blocks seen first are kept
    // as tiny element descriptors until Timestamp arrives. This avoids the old full preliminary
    // pass over every block header and the repeated cursor jumps it imposed on a mapped file.
    mtd parseCluster(cursor: *Cursor, cluster: Element, cancelled: maybe *u32 = null, paused: maybe *u32 = null)->bool fail
    {
        let firstVideoSample = .tracks[.selectedVideo].videoSamples.count
        var clusterTimestamp = 0_u64
        var hasTimestamp: bool
        var pending:      Array!{Element}
        try cursor.seek(cluster.data)
        while cursor.position < cluster.end
        {
            while paused and Atomic.get(paused)
            {
                if cancelled and Atomic.get(cancelled)
                {
                    return false
                }

                Threading.Thread.sleep(1_ms)
            }

            if cancelled and Atomic.get(cancelled)
            {
                return false
            }

            // Damage in one cluster loses the blocks after it, and the next cluster starts afresh.
            var damage: Swag.Error
            let element = catch cursor.readElement(cluster.end) into damage orelse {}
            if damage.value() != null
            {
                break
            }

            if element.id == ClusterTimestampId
            {
                clusterTimestamp = try cursor.readUnsigned(element)
                hasTimestamp     = true
                for queued in pending
                {
                    if cancelled and Atomic.get(cancelled)
                    {
                        return false
                    }

                    if queued.id == SimpleBlockId
                    {
                        try .indexBlock(cursor, queued, clusterTimestamp, true, 0)
                    }
                    else
                    {
                        try .parseBlockGroup(cursor, queued, clusterTimestamp)
                    }
                }

                pending.clear()
            }
            else if element.id == SimpleBlockId or element.id == BlockGroupId
            {
                if not hasTimestamp
                {
                    pending.add(element)
                }
                else if element.id == SimpleBlockId
                {
                    try .indexBlock(cursor, element, clusterTimestamp, true, 0)
                }
                else
                {
                    try .parseBlockGroup(cursor, element, clusterTimestamp)
                }
            }

            try cursor.seek(element.end)

            // A key picture read alone needs nothing past it: the rest of the cluster is the
            // megabyte the read was meant to avoid.
            if .stopAtSync
            {
                let samples = ref .tracks[.selectedVideo].videoSamples
                if samples.count > firstVideoSample and samples.back().startsDecodableGroup()
                {
                    break
                }
            }
        }

        // Preserve the existing zero-timestamp interpretation for a cluster that omits the
        // schema's mandatory Timestamp element.
        for queued in pending
        {
            if cancelled and Atomic.get(cancelled)
            {
                return false
            }

            if queued.id == SimpleBlockId
            {
                try .indexBlock(cursor, queued, clusterTimestamp, true, 0)
            }
            else
            {
                try .parseBlockGroup(cursor, queued, clusterTimestamp)
            }
        }

        let videoSampleCount = .tracks[.selectedVideo].videoSamples.count
        if videoSampleCount > firstVideoSample
        {
            .videoChunkEnds.add(videoSampleCount)
        }

        .lastClusterTimestamp = try .timestampNanoseconds(clusterTimestamp, 0)
        .hasClusterTimestamp  = true
        return true
    }

    mtd parseBlockGroup(cursor: *Cursor, group: Element, clusterTimestamp: u64) fail
    {
        var block:      Element
        var blockDuration  = 0_u64
        var discardPadding = 0_s64
        var hasBlock, hasReference: bool
        var additional: Element
        try cursor.seek(group.data)
        while cursor.position < group.end
        {
            let element = try cursor.readElement(group.end)
            switch element.id
            {
            case BlockId:
                block    = element
                hasBlock = true

            case ReferenceBlockId:
                hasReference = true

            case BlockDurationId:
                blockDuration = try cursor.readUnsigned(element)

            case DiscardPaddingId:
                discardPadding = try cursor.readSigned(element)

            case BlockAdditionsId:
                additional = try readAdditional(cursor, element)
            }

            try cursor.seek(element.end)
        }

        if hasBlock
        {
            try .indexBlock(cursor, block, clusterTimestamp, not hasReference, blockDuration, discardPadding, additional)
        }
    }

    // Returns the data beside a block whose meaning its codec defines, or an empty element.
    func readAdditional(cursor: *Cursor, additions: Element)->Element fail
    {
        const CodecDefined = 1_u64
        try cursor.seek(additions.data)
        while cursor.position < additions.end
        {
            let more = try cursor.readElement(additions.end)
            if more.id == BlockMoreId
            {
                var result: Element
                var kind = CodecDefined
                try cursor.seek(more.data)
                while cursor.position < more.end
                {
                    let element = try cursor.readElement(more.end)
                    if element.id == BlockAdditionalId
                    {
                        result = element
                    }
                    else if element.id == BlockAddIdId
                    {
                        kind = try cursor.readUnsigned(element)
                    }

                    try cursor.seek(element.end)
                }

                if kind == CodecDefined
                {
                    return result
                }
            }

            try cursor.seek(more.end)
        }

        return {}
    }

    // Converts a cluster-relative timestamp to signed nanoseconds with overflow checks.
    mtd timestampNanoseconds(clusterTimestamp: u64, relative: s16)->s64 fail
    {
        if clusterTimestamp > cast(u64, Swag.S64.Max)
        {
            fail InvalidFormatError{"Matroska cluster timestamp exceeds the supported range"}
        }

        let clusterTicks = cast(s64, clusterTimestamp)
        if relative > 0 and clusterTicks > Swag.S64.Max - relative
        {
            fail InvalidFormatError{"Matroska block timestamp exceeds the supported range"}
        }

        let ticks = clusterTicks + relative
        if ticks > 0 and ticks > Swag.S64.Max / cast(s64, .timestampScale)
        {
            fail InvalidFormatError{"Matroska block timestamp exceeds the supported range"}
        }

        if ticks < 0 and ticks < Swag.S64.Min / cast(s64, .timestampScale)
        {
            fail InvalidFormatError{"Matroska block timestamp exceeds the supported range"}
        }

        return ticks * cast(s64, .timestampScale)
    }

    // Reads the lacing header and retains one byte size per payload.
    mtd parseLaces(cursor: *Cursor, end: u64, mode: u8)->u64 fail
    {
        .laceSizes.clear()
        if mode == 0
        {
            if cursor.position >= end
            {
                fail InvalidFormatError{"Matroska block has no payload"}
            }

            .laceSizes.add(end - cursor.position)
            return cursor.position
        }

        let count = cast(u32, (try cursor.readByte(end))) + 1
        if count < 2
        {
            fail InvalidFormatError{"Matroska lacing needs at least two payloads"}
        }

        switch mode
        {
        case 1:
            var known = 0_u64
            for count - 1
            {
                var size = 0_u64
                while true
                {
                    let part = try cursor.readByte(end)
                    size += part
                    if part != 255
                    {
                        break
                    }
                }

                .laceSizes.add(size)
                if known > Swag.U64.Max - size
                {
                    fail InvalidFormatError{"Matroska Xiph lace size exceeds the supported range"}
                }

                known += size
            }

            if known >= end - cursor.position
            {
                fail InvalidFormatError{"Matroska Xiph lacing exceeds its block payload"}
            }

            .laceSizes.add(end - cursor.position - known)

        case 2:
            let remaining = end - cursor.position
            if remaining % count
            {
                fail InvalidFormatError{"Matroska fixed lacing does not divide its block payload"}
            }

            let size = remaining / count
            if not size
            {
                fail InvalidFormatError{"Matroska fixed lace has no payload"}
            }

            for count
            {
                .laceSizes.add(size)
            }

        case 3:
            let first = try cursor.readVintValue(end)
            if not first.value
            {
                fail InvalidFormatError{"Matroska EBML lace has no payload"}
            }

            .laceSizes.add(first.value)
            var known    = first.value
            var previous = cast(s64, first.value)
            for 1 until count - 1
            {
                let delta = try cursor.readSignedVint(end)
                if (delta > 0 and previous > Swag.S64.Max - delta) or (delta < 0 and previous < Swag.S64.Min - delta)
                {
                    fail InvalidFormatError{"Matroska EBML lace size exceeds the supported range"}
                }

                let size = previous + delta
                if size <= 0
                {
                    fail InvalidFormatError{"Matroska EBML lace has no payload"}
                }

                .laceSizes.add(cast(u64, size))
                let unsignedSize = cast(u64, size)
                if known > Swag.U64.Max - unsignedSize
                {
                    fail InvalidFormatError{"Matroska EBML lace size exceeds the supported range"}
                }

                known    += unsignedSize
                previous = size
            }

            if known >= end - cursor.position
            {
                fail InvalidFormatError{"Matroska EBML lacing exceeds its block payload"}
            }

            .laceSizes.add(end - cursor.position - known)

        default:
            fail InvalidFormatError{"Matroska block uses an unknown lacing mode"}
        }

        return cursor.position
    }

    // Reads from a stored VP8, VP9 or AV1 packet whether it is a key and whether it shows a picture.
    mtd classifyPacket(stored: [..] const u8, track: *const Track)->PacketSummary fail
    {
        let isAv1 = track.codecId == Av1CodecId
        if isAv1 or track.codecId == Vp9CodecId
        {
            var packet = stored
            if not track.headerStrip.isEmpty()
            {
                // Sizes within a packet count its stripped start.
                .restoredPacket.clear()
                .restoredPacket.add(track.headerStrip.toSlice())
                .restoredPacket.add(stored)
                packet = .restoredPacket.toSlice()
            }

            return isAv1 ? Av1.summarizePacket(packet) : Vp9.summarizePacket(packet)
        }

        if track.headerStrip.isEmpty() and not stored.count
        {
            fail InvalidFormatError{"Matroska VP8 packet has no frame tag"}
        }

        let tag = track.headerStrip.count ? track.headerStrip[0] : stored[0]
        return {showsPicture: (tag & 0x10) != 0, startsWithKey: (tag & 1) == 0}
    }

    // Indexes one block belonging to the selected picture, sound, or subtitle tracks.
    mtd indexBlock(cursor: *Cursor, block: Element, clusterTimestamp: u64, keyFromContainer: bool, blockDurationTicks: u64, discardPadding: s64 = 0, additional: Element = {}) fail
    {
        try cursor.seek(block.data)
        let trackNumber = try cursor.readVintValue(block.end).value
        if block.end - cursor.position < 3
        {
            fail InvalidFormatError{"Matroska block header is truncated"}
        }

        let timeBits = (cast(u16, (try cursor.readByte(block.end))) << 8) | (try cursor.readByte(block.end))
        let relative = cast #bit (s16, timeBits)
        let flags    = try cursor.readByte(block.end)

        var trackIndex = NoTrack
        var isVideo, isSubtitle, isPictureSubtitle: bool
        if .tracks[.selectedVideo].number == trackNumber
        {
            trackIndex = .selectedVideo
            isVideo    = true
        }
        else
        {
            for index in .audioTracks where .tracks[index].number == trackNumber
            {
                trackIndex = index
                break
            }

            if trackIndex == NoTrack
            {
                for index in .subtitleTracks where .tracks[index].number == trackNumber
                {
                    trackIndex = index
                    isSubtitle = true
                    break
                }

                for index in .pictureSubtitleTracks where .tracks[index].number == trackNumber
                {
                    trackIndex        = index
                    isPictureSubtitle = true
                    break
                }
            }
        }

        if trackIndex == NoTrack
        {
            return
        }

        if isVideo and not .indexPictures
        {
            return
        }

        let lacing = (flags >> 1) & 3
        if isVideo and flags & 0x08 and not .tracks[trackIndex].hasUndisplayedPackets()
        {
            fail UnsupportedFormatError{"video decoder does not support invisible Matroska pictures"}
        }

        let payload = try .parseLaces(cursor, block.end, lacing)
        let track   = ref .tracks[trackIndex]
        if isVideo
        {
            let isSync         = keyFromContainer and (block.id != SimpleBlockId or flags & 0x80 != 0)
            let firstTimestamp = try .timestampNanoseconds(clusterTimestamp, relative)
            var totalDuration  = 0_u64
            if blockDurationTicks
            {
                if blockDurationTicks > Swag.U64.Max / .timestampScale
                {
                    fail InvalidFormatError{"Matroska laced video block duration exceeds the supported range"}
                }

                totalDuration = blockDurationTicks * .timestampScale
            }
            else if track.defaultDuration
            {
                if track.defaultDuration > Swag.U64.Max / cast(u64, .laceSizes.count)
                {
                    fail InvalidFormatError{"Matroska laced video default duration exceeds the supported range"}
                }

                totalDuration = track.defaultDuration * cast(u64, .laceSizes.count)
            }
            else if .laceSizes.count > 1
            {
                fail UnsupportedFormatError{"laced Matroska video needs DefaultDuration or BlockDuration timestamps"}
            }

            if .laceSizes.count > 1 and totalDuration < .laceSizes.count
            {
                fail InvalidFormatError{"Matroska laced video block duration is too short for its frames"}
            }

            var frameOffset = payload
            for size, index in .laceSizes
            {
                var timestamp = firstTimestamp
                if index
                {
                    var offset: u64
                    if blockDurationTicks
                    {
                        // Divide the whole block duration cumulatively so rounding cannot
                        // accumulate across the laced frames.
                        let count = cast(u64, .laceSizes.count)
                        offset = totalDuration / count * index + totalDuration % count * index / count
                    }
                    else
                    {
                        offset = track.defaultDuration * index
                    }

                    if offset > cast(u64, Swag.S64.Max) or timestamp > Swag.S64.Max - cast(s64, offset)
                    {
                        fail InvalidFormatError{"Matroska laced video timestamp exceeds the supported range"}
                    }

                    timestamp += cast(s64, offset)
                }

                // Some codecs state in the packet what the index needs, and others only their setup.
                var stored = cursor.bytes[frameOffset until frameOffset + size]
                var inflated: Array!{u8}
                if track.isZlib and
                   (track.codecId == RealVideoCodecId or
                    track.hasUndisplayedPackets() or
                    (track.videoSamples.isEmpty() and track.needsInlineSetup()))
                {
                    inflated = try inflateFrame(stored)
                    stored   = inflated.toSlice()
                }

                if track.codecId == RealVideoCodecId
                {
                    timestamp = try track.realVideoClock.presentationTime(stored, track.headerStrip.toSlice(), timestamp)
                }

                // The container random-access flag describes the first lace. VP8, VP9 and AV1 packets
                // have their own, including in independently coded laces.
                var sample = SampleEntry{frameOffset, size, timestamp, isSync and index == 0, isDeflated: track.isZlib}
                if track.hasUndisplayedPackets()
                {
                    let packet = try .classifyPacket(stored, track)
                    sample.isSync = packet.startsWithKey
                    if not packet.showsPicture or (flags & 0x08)
                    {
                        if track.pendingUndisplayed == Swag.U32.Max
                        {
                            fail OverflowError{"Matroska reference packet index is too large"}
                        }

                        track.undisplayed.add(sample)
                        track.pendingUndisplayed    += 1
                        track.pendingUndisplayedKey = track.pendingUndisplayedKey or sample.isSync
                        frameOffset += size
                        continue
                    }

                    sample.undisplayedBefore    = track.pendingUndisplayed
                    sample.undisplayedKeyBefore = track.pendingUndisplayedKey
                    track.pendingUndisplayed    = 0
                    track.pendingUndisplayedKey = false
                }

                if track.codecId == AvcCodecId and (try track.takeField(cursor.bytes, sample))
                {
                    frameOffset += size
                    continue
                }

                track.videoSamples.add(sample)
                if track.videoSamples.count == 1 and track.needsInlineSetup()
                {
                    if track.isMpeg2()
                    {
                        // Any bytes the track strips belong to the headers this looks for.
                        track.setup.add(track.headerStrip.toSlice())
                        track.setup.add(stored)
                        track.setup.resize(Mpeg2.setupHeaders(track.setup.toSlice()).count)
                    }
                    else if track.codecId == ProResCodecId
                    {
                        track.setup.add(track.headerStrip.toSlice())
                        track.setup.add(stored[until Math.min(stored.count, ProRes.MaxSetupSize)])
                    }
                    else
                    {
                        track.setup.add(Video.inlineSetupHeaders(stored))
                    }
                }

                frameOffset += size
            }

            return
        }

        if isPictureSubtitle
        {
            // A block without a duration says nothing: the pictures tell when they end.
            let start    = cast(f64, try .timestampNanoseconds(clusterTimestamp, relative)) / 1_000_000_000.0
            let duration = cast(f64, blockDurationTicks) * cast(f64, .timestampScale) / 1_000_000_000.0
            var offset   = payload
            for size in .laceSizes
            {
                track.subtitleSamples.add(SubtitleSample{offset, size, start, start + duration})
                offset += size
            }

            return
        }

        if isSubtitle
        {
            let timestamp = try .timestampNanoseconds(clusterTimestamp, relative)
            let declared  = blockDurationTicks ? cast(f64, blockDurationTicks) * cast(f64, .timestampScale) : cast(f64, track.defaultDuration)
            let duration  = declared > 0 ? declared / 1_000_000_000.0 : 5.0
            let part      = duration / cast(f64, .laceSizes.count)
            var offset    = payload
            for size, index in .laceSizes
            {
                let start = cast(f64, timestamp) / 1_000_000_000.0 + cast(f64, index) * part
                track.subtitleSamples.add(SubtitleSample{offset, size, start, start + part, additional.data, additional.end - additional.data})
                offset += size
            }

            return
        }

        // The timestamp is the one of the first sample of the block, before any is left out.
        let declared  = try .timestampNanoseconds(clusterTimestamp, relative)
        let timestamp = declared - Math.min(discardPadding, 0)
        track.hasOmittedSound = track.hasOmittedSound or discardPadding < 0
        if not track.hasAudioStart
        {
            track.audioStart    = timestamp
            track.hasAudioStart = true
        }
        else
        {
            try track.fillAudioGap(timestamp)
        }

        if not track.hasProbe
        {
            try track.durationProbe.initialize(track.soundEncoding(), track.codecPrivate.toSlice())
            track.hasProbe = true
        }

        let firstPacket = track.audioPackets.count
        var offset      = payload
        for size in .laceSizes
        {
            if size > Swag.U32.Max
            {
                fail InvalidFormatError{"Matroska audio packet exceeds the supported size"}
            }

            let frameCount = try .audioPacketFrames(cursor.bytes, offset, size, track)
            track.audioPackets.add(SoundPacket{offset, cast(u32, size), frameCount})
            if track.audioFrameCount > Swag.U64.Max - frameCount
            {
                fail OverflowError{"Matroska audio packet table is too large"}
            }

            track.audioFrameCount += frameCount
            offset += size
        }

        track.applyDiscardPadding(firstPacket, discardPadding)
    }

    mtd audioPacketFrames(bytes: [..] const u8, offset, size: u64, track: *Track)->u32 fail
    {
        if offset > bytes.count or size > bytes.count - offset
        {
            fail InvalidFormatError{"Matroska audio packet is truncated"}
        }

        return try track.durationProbe.frames(bytes[offset until offset + size])
    }
}

// Reduces a nanosecond frame duration into the public 32-bit rate representation.
private func frameRateFromDuration(durationNanoseconds: u64)->FrameRate fail
{
    if not durationNanoseconds
    {
        fail InvalidFormatError{"Matroska video track has no frame duration"}
    }

    var numerator   = 1_000_000_000_u64
    var denominator = durationNanoseconds
    var a           = numerator
    var b           = denominator
    while b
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

    // Sub-quarter-frame-per-second media is represented at whole-second precision.
    return try FrameRate.create(1, cast(u32, Math.min(Math.max(durationNanoseconds / 1_000_000_000, 1), cast(u64, Swag.U32.Max))))
}

private const SoundIndexIdle    = 0_u32
private const SoundIndexRunning = 1_u32
private const SoundIndexReady   = 2_u32
private const SoundIndexFailed  = 3_u32

// How much sound one bounded window carries, and how close the picture may come to its end.
//
// The complete packet tables are built by a background walk of the whole file, which on a large
// film held on a network share takes minutes. Until they arrive the sound is whatever window the
// last seek published, so a window that ends while the picture is still playing is silence. These
// two decide how long a window lasts and how early the next one is built.
private const SoundSeekRunAheadNanoseconds  = 60_000_000_000_s64
private const SoundWindowRefreshNanoseconds = 20_000_000_000_s64
private const SoundWindowRetryNanoseconds   = 5_000_000_000_s64

// How far ahead of the indexed window a picture can be asked for and still be reached by
// walking the index rather than by restarting the reader at a cue. Two thousand pictures is
// about eighty seconds of film, which covers every skip playback makes to catch up and
// leaves a real seek to what a reader asks for by hand.
private const ForwardWalkSamples          = 2000_u64
private const SoundSeekPreRollNanoseconds = 1_000_000_000_u64
private const SoundSeekPreRollSeconds     = 1.0

#[Swag.NoCopy]
internal struct PublishedSound
{
    tracks:    Array!{SoundFile}
    subtitles: Array!{Subtitle.Track}
    pictures:  Array!{Subtitle.PictureTrack}
}

#[Swag.NoCopy]
internal struct FileIndex
{
    #[Swag.Owns]
    progressive:      maybe *Layout
    region:           File.MappedRegion
    path:             String
    soundTracks:      Array!{SoundFile}
    subtitleTracks:   Array!{Subtitle.Track}
    pictureSubtitles: Array!{Subtitle.PictureTrack}
    soundIndex:       Swag.Task         // The complete sound packet scan.
    windowBuild:      Swag.Task         // The sound window build in flight, if any.
    soundWorker:      Swag.Executor     // Runs the scan at a low priority, beside the picture.
    windowWorker:     Swag.Executor     // Runs window builds, so one never waits for the scan.
    windowTarget:     u64               // Latest timestamp a published sound window must cover.
    seekSounds:       Array!{*PublishedSound}
    soundLock:        Swag.Mutex
    cancel:           u32
    soundPause:       u32
    soundStatus:      u32
    soundStage:       u32
    currentSeekSound: u64
    seekSoundEnd:     s64      // Where the published window stops carrying sound.
    originKnown:      bool     // A cold key preview read the first displayed timestamp.
    originLock:       Swag.Mutex
    hasPictureOrigin: bool
    lateContainer:    ContainerInfo     // The description with the lists found behind the clusters.
    hasLateLists:     u32     // It is complete, and does not change any more.
    pictureOrigin:    s64     // Segment time of the first picture, where the timeline of the reader starts.
}

private impl Layout
{
    // Returns the segment time of the earliest picture indexed so far.
    mtd const firstPictureTime()->s64
    {
        if .audioOnly
        {
            return 0
        }

        var first = Swag.S64.Max
        for ref sample in .tracks[.selectedVideo].videoSamples
        {
            first = Math.min(first, sample.presentationTime)
        }

        return first == Swag.S64.Max ? 0 : first
    }
}

// Returns the segment time at which the timeline of the reader starts, which is that of its first
// picture. Sound, text and chapters are placed against it.
//
// The first caller reads the clusters that opening the first picture reads too.
private func pictureOrigin(index: *FileIndex)->s64 fail
{
    Sync.scopedLock(ref index.originLock)
    if not index.hasPictureOrigin
    {
        var layout: Layout
        let bytes = index.region.bytes()
        try layout.parseMetadata(bytes)
        if not layout.audioOnly and not (try layout.indexWindow(bytes, 0, ref index.cancel))
        {
            fail BadParameterError{"video reader operation was cancelled"}
        }

        index.pictureOrigin    = layout.firstPictureTime()
        index.hasPictureOrigin = true
    }

    return index.pictureOrigin
}

internal func publishFullSound(index: *FileIndex, tracks: *Array!{SoundFile}, subtitles: *Array!{Subtitle.Track}, pictures: *Array!{Subtitle.PictureTrack})
{
    Sync.scopedLock(ref index.soundLock)
    index.soundTracks      = #move deref tracks
    index.subtitleTracks   = #move deref subtitles
    index.pictureSubtitles = #move deref pictures
    Atomic.exchange(ref index.soundStage, 1)
    if not Atomic.get(ref index.soundPause)
    {
        Atomic.exchange(ref index.currentSeekSound, 0)
    }
}

// Selecting a new position invalidates a window still being built for an earlier one.
internal func selectSoundWindow(index: *FileIndex, timestampNanoseconds: u64)
{
    Sync.scopedLock(ref index.soundLock)
    Atomic.exchange(ref index.windowTarget, timestampNanoseconds)
}

internal func publishSeekSound(index: *FileIndex, tracks: *Array!{SoundFile}, subtitles: *Array!{Subtitle.Track}, pictures: *Array!{Subtitle.PictureTrack}, timestampNanoseconds: u64, coverEndHint: s64)
{
    // The window ends where its shortest sound track does, or at the text scan horizon when it
    // carries subtitles alone.
    var coverEnd = coverEndHint
    for sound in tracks
    {
        let end = index.pictureOrigin + cast(s64, Math.round((sound.timelineStartSeconds() + sound.durationInSeconds()) * 1_000_000_000.0))
        coverEnd = Math.min(coverEnd, end)
    }

    Sync.scopedLock(ref index.soundLock)

    // Opening and run-ahead work may finish after a synchronous seek. Only the latest position
    // can replace its sound, and a completed full index already covers every position once the
    // foreground decoder has resumed it.
    if timestampNanoseconds != Atomic.get(ref index.windowTarget) or (Atomic.get(ref index.soundStage) and not Atomic.get(ref index.soundPause))
    {
        return
    }

    let published = Memory.new!{PublishedSound}()
    published.tracks    = #move deref tracks
    published.subtitles = #move deref subtitles
    published.pictures  = #move deref pictures

    index.seekSounds.add(published)
    Atomic.exchange(ref index.seekSoundEnd, coverEnd)
    Atomic.exchange(ref index.currentSeekSound, cast(u64, published))
}

private impl FileIndex
{
    mtd opDrop()
    {
        Atomic.exchange(ref .cancel, 1)
        .windowWorker.close()
        .soundWorker.close()
        for sound in .seekSounds
        {
            Memory.delete(sound)
        }

        if .progressive
        {
            Memory.delete(.progressive)
        }
    }
}

// `origin` is the segment time the timeline of the reader starts at. Sound from before it is not heard.
private func buildSoundTracks(path: string, bytes: [..] const u8, layout: *Layout, origin: s64, result: *Array!{SoundFile}) fail
{
    result.reserve(layout.audioTracks.count)
    for trackIndex in layout.audioTracks
    {
        let track = ref layout.tracks[trackIndex]
        if track.audioPackets.isEmpty()
        {
            continue
        }

        var timelineStart = cast(f64, track.audioStart - origin) / 1_000_000_000.0
        var leadingTrim   = 0_u64
        if timelineStart <= 0
        {
            // The codec delay comes on top of the time before the first picture. A block that states
            // a time before the segment can already count it.
            const Second = 1_000_000_000.0
            let rate      = track.decodedSampleRate()
            let isEarly   = track.audioStart < 0
            let beforeAll = isEarly ? Math.ceil(cast(f64, -track.audioStart) * rate / Second) : 0.0
            let skipped   = Math.ceil(cast(f64, origin - Math.max(track.audioStart, 0)) * rate / Second)
            let unheard   = Math.max(cast(f64, try track.leadingTrimFrames()), beforeAll) + skipped
            if unheard > cast(f64, Swag.U32.Max)
            {
                fail UnsupportedFormatError{"Matroska audio lead-in exceeds the supported trim range"}
            }

            // A track that ends before the first picture keeps its place in the list, and is silent.
            leadingTrim   = Math.min(cast(u64, Math.max(unheard, 0)), Math.max(track.audioFrameCount, 1) - 1)
            timelineStart = isEarly ? Math.max(timelineStart + cast(f64, leadingTrim) / rate, 0) : 0
        }

        let options = PacketStreamOptions{leadingTrimFrames: leadingTrim, speakerMask: try track.speakerMask(bytes), timelineStartSeconds: timelineStart, displayName: track.name.toString(), language: track.language.toString()}
        let sound   = try SoundFile.openPacketStream(path, track.soundEncoding(), cast(u32, Math.round(track.decodedSampleRate())), track.channels, track.audioFrameCount, track.audioPackets.toSlice(), track.codecPrivate.toSlice(), options)
        result.add(#move sound)
    }
}

private func buildSubtitleTracks(bytes: [..] const u8, layout: *Layout, origin: s64, result: *Array!{Subtitle.Track}) fail
{
    let originSeconds = cast(f64, origin) / 1_000_000_000.0
    result.reserve(layout.subtitleTracks.count)
    for trackIndex in layout.subtitleTracks
    {
        let source = ref layout.tracks[trackIndex]
        var track  = Subtitle.Track.create(source.name.toString(), source.language.toString(), source.subtitleFormat())
        for sample in source.subtitleSamples
        {
            if sample.offset > bytes.count or sample.size > bytes.count - sample.offset
            {
                fail InvalidFormatError{"Matroska subtitle packet is truncated"}
            }

            let stored  = bytes[sample.offset until sample.offset + sample.size]
            let payload = catch Subtitle.restorePacket(stored, source.headerStrip.toSlice(), source.isZlib) orelse {}
            if sample.endSeconds > originSeconds
            {
                let start = Math.max(sample.startSeconds - originSeconds, 0)
                let end   = sample.endSeconds - originSeconds
                let text  = cast(string, payload.toSlice())
                if source.isWebVtt()
                {
                    addWebVttCue(ref track, start, end, text, cast(string, bytes[sample.extraOffset until sample.extraOffset + sample.extraSize]), source.isWebmWebVtt())
                }
                else
                {
                    track.addEncodedCue(start, end, text)
                }
            }
        }

        track.sortCues()
        result.add(#move track)
    }
}

// Adds a WebVTT cue. WebM puts its name and its settings on two lines before the text, and Matroska
// puts the settings, then the name, in `extra`.
private func addWebVttCue(track: *Subtitle.Track, start, end: f64, payload, extra: string, isWebm: bool)
{
    let {line: first, rest: afterFirst} = splitLine(isWebm ? payload : extra)
    let {line: second, rest} = splitLine(afterFirst)
    if isWebm
    {
        track.addWebVttCue(start, end, rest, first, second)
    }
    else
    {
        track.addWebVttCue(start, end, payload, second, first)
    }
}

// Returns the first line of `text`, without its end, and what follows it.
private func splitLine(text: string)->{ line, rest: string }
{
    let length = text.count
    for index in length where text[index] == '\n'
    {
        let isWide = index and text[index - 1] == '\r'
        return {text[until isWide ? index - 1 : index], text[index + 1 until length]}
    }

    return {text, ""}
}

// Lists the cues of the subtitle tracks that hold pictures. `path` is empty for a stream in memory,
// whose packets are then copied.
private func buildPictureSubtitles(path: string, bytes: [..] const u8, layout: *Layout, origin: s64, result: *Array!{Subtitle.PictureTrack}) fail
{
    let originSeconds = cast(f64, origin) / 1_000_000_000.0
    result.reserve(layout.pictureSubtitleTracks.count)
    for trackIndex in layout.pictureSubtitleTracks
    {
        let source = ref layout.tracks[trackIndex]
        var track: Subtitle.PictureTrack
        track.name     = source.name
        track.language = source.language
        track.format   = source.pictureSubtitleFormat()
        track.setup    = source.codecPrivate
        track.prefix   = source.headerStrip
        track.isZlib   = source.isZlib
        track.path     = path
        for sample in source.subtitleSamples
        {
            if sample.offset > bytes.count or sample.size > bytes.count - sample.offset
            {
                fail InvalidFormatError{"Matroska subtitle packet is truncated"}
            }

            // One damaged packet costs its own picture, not the track.
            let stored   = bytes[sample.offset until sample.offset + sample.size]
            let payload  = catch Subtitle.restorePacket(stored, source.headerStrip.toSlice(), source.isZlib) orelse {}
            let duration = sample.endSeconds - sample.startSeconds
            discard track.addPacket(payload.toSlice(), sample.offset, sample.size, sample.startSeconds - originSeconds, duration)
        }

        track.closeCues()
        result.add(#move track)
    }
}

// Publishes a bounded packet window around one media-timeline position.
private func buildSoundWindow(index: *FileIndex, timestampNanoseconds: u64) fail
{
    var layout: Layout
    let bytes = index.region.bytes()
    try layout.parseMetadata(bytes)
    layout.indexPictures = false

    let cueTimestamp = timestampNanoseconds > SoundSeekPreRollNanoseconds ? timestampNanoseconds - SoundSeekPreRollNanoseconds : 0
    let cue = layout.cueAtOrBefore(cueTimestamp)
    try layout.resetMediaAt(cue ? cue.clusterOffset : layout.segment.data)

    // The run-ahead applies at the start of the file too: a window built without it holds only
    // whatever one cluster happened to carry, which is about two seconds of sound.
    let requestedEnd = timestampNanoseconds > cast(u64, Swag.S64.Max) - cast(u64, SoundSeekRunAheadNanoseconds) ? Swag.S64.Max : cast(s64, timestampNanoseconds) + SoundSeekRunAheadNanoseconds
    if not (try layout.indexAudioThrough(bytes, requestedEnd, ref index.cancel))
    {
        fail BadParameterError{"video reader operation was cancelled"}
    }

    let origin = try pictureOrigin(index)
    var tracks: Array!{SoundFile}
    try buildSoundTracks(index.path.toString(), bytes, ref layout, origin, ref tracks)
    if tracks.count != layout.audioTracks.count
    {
        fail InvalidFormatError{"Matroska audio window has no packets"}
    }

    let seconds = cast(f64, cast(s64, timestampNanoseconds) - origin) / 1_000_000_000.0
    for sound in tracks
    {
        let local = seconds - sound.timelineStartSeconds()
        if local < -SoundSeekPreRollSeconds or local >= sound.durationInSeconds()
        {
            fail InvalidFormatError{"Matroska audio window does not cover its requested timestamp"}
        }
    }

    var subtitles: Array!{Subtitle.Track}
    try buildSubtitleTracks(bytes, ref layout, origin, ref subtitles)
    var pictures: Array!{Subtitle.PictureTrack}
    try buildPictureSubtitles(index.path.toString(), bytes, ref layout, origin, ref pictures)
    publishSeekSound(index, ref tracks, ref subtitles, ref pictures, timestampNanoseconds, requestedEnd)
}

// Builds complete packet tables while the opening and seek windows remain playable.
private func buildSoundIndex(index: *FileIndex) fail
{
    var layout: Layout
    let bytes = index.region.bytes()
    try layout.parseMetadata(bytes)
    layout.indexPictures = false
    if not (try layout.indexUntil(bytes, 1, ref index.cancel, ref index.soundPause))
    {
        fail BadParameterError{"video reader operation was cancelled"}
    }

    let origin = try pictureOrigin(index)
    var tracks: Array!{SoundFile}
    try buildSoundTracks(index.path.toString(), bytes, ref layout, origin, ref tracks)
    var subtitles: Array!{Subtitle.Track}
    try buildSubtitleTracks(bytes, ref layout, origin, ref subtitles)
    var pictures: Array!{Subtitle.PictureTrack}
    try buildPictureSubtitles(index.path.toString(), bytes, ref layout, origin, ref pictures)
    publishFullSound(index, ref tracks, ref subtitles, ref pictures)

    if layout.lateChapters.id or layout.lateAttachments.id
    {
        index.lateContainer = layout.describeContainer(bytes)
        index.lateContainer.shiftChapters(cast(f64, origin) / 1_000_000_000.0)
        Atomic.exchange(ref index.hasLateLists, 1)
    }
}

// Reads Matroska files carrying supported picture tracks and AAC, AC-3, E-AC-3, DTS Core,
// FLAC, or MPEG Layer II or III sound tracks.
//
// Opening reads seek, track, and cue metadata plus the first audio-bearing cluster. Decoding
// advances one demux cursor through complete clusters on demand. Time-based key seeks use cue
// clusters. Frame-rank seeks count the displayed pictures from the first cluster when VP8, VP9 or AV1
// packets may show none. A low-priority scanner still builds complete sound packet tables in the background. Compressed payloads remain
// in the file throughout.
#[Swag.ReflectPublic]
struct Decoder
{
    internal
    {
        info:  StreamInfo
        video: PictureStream
        #[Swag.Owns]
        fileIndex:                   maybe *FileIndex
        presentationOrigin:          s64
        durationSeconds:             f64
        streamSampleCount:           u64
        streamUndisplayedCount:      u64
        windowBaseRank:              u64
        windowFirstRank:             u64     // First picture of the window that decodes without what precedes it.
        streamOpen:                  bool
        memoryComplete:              bool
        resumeSoundIndexAfterDecode: bool
        soundWindowAttempt:          s64     // Earliest picture time the next window extension may be built at.
        memorySubtitleTracks:        Array!{Subtitle.Track}
        memoryPictureSubtitles:      Array!{Subtitle.PictureTrack}
        container:                   ContainerInfo
        sawVideoSync:                bool     // A sample the container marks as a clean decode point was seen.
        syncScanAt:                  u64      // How far the search for one has read.
        keyWindow:                   bool     // The window holds a key picture read alone, which the next frame seek replaces.
        pictureOnly:                 bool     // The reader exposes no sound or subtitle track, so none is indexed.
        variableVideoTiming:         bool     // Indexed picture ranks cannot be estimated from one frame rate.
        codesFields:                 bool     // An H.264 picture can be stored as two blocks.
        countsPictures:              bool     // Packets without a picture make ranks countable from the first cluster alone.
    }
}

private impl Decoder
{
    // VP8, VP9 and AV1 tracks state their coded dimensions in the container.
    mtd configurePacketMetadata(track: *const Track) fail
    {
        const Names = ["VP8", "VP9", "AV1"]
        let kind         = track.pictureKind()
        let name         = Names[kind == PictureKind.Vp8 ? 0 : (kind == PictureKind.Vp9 ? 1 : 2)]
        let maxDimension = kind == PictureKind.Vp8 ? 0x3FFF_s32 : 0x1_0000_s32
        if track.width <= 0 or
           track.height <= 0 or
           track.width > maxDimension or
           track.height > maxDimension
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("Matroska % track has invalid coded dimensions", name))}
        }

        if kind == PictureKind.Vp9
        {
            try Vp9.readCodecFeatures(track.codecPrivate.toSlice()).checkSupported()
        }

        let display = track.displaySize(track.width, track.height)
        .info.codecName     = name
        .info.width         = track.width
        .info.height        = track.height
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
    }

    mtd configureMetadata(layout: *Layout) fail
    {
        var video        = ref layout.tracks[layout.selectedVideo]
        var aspectWidth  = 1_u32
        var aspectHeight = 1_u32
        if video.needsInlineSetup() and video.setup.isEmpty()
        {
            // A track that carries its layer in the stream needs one sample read before it can
            // answer anything about itself.
            discard try layout.indexUntil(.fileIndex!.region.bytes(), 1)
            video = ref layout.tracks[layout.selectedVideo]
        }

        if video.hasUndisplayedPackets()
        {
            try .configurePacketMetadata(video)
        }
        else if video.pictureKind() == PictureKind.RealVideo
        {
            .info.codecName = "RealVideo 4"
            let size = try RealVideo.configurationSize(video.videoConfiguration())
            .info.width  = size.width
            .info.height = size.height
        }
        else if video.pictureKind() == PictureKind.Mpeg2
        {
            var probe: Mpeg2.Decoder
            try probe.configure(video.videoConfiguration())
            .info.codecName = Mpeg2.codecName(probe.sequence.isMpeg1)
            .info.width     = cast(s32, probe.sequence.width)
            .info.height    = cast(s32, probe.sequence.height)

            let aspect = probe.sequence.sampleAspect()
            aspectWidth  = aspect.width
            aspectHeight = aspect.height
        }
        else if let name = video.proResName()
        {
            var header: ProRes.FrameHeader
            discard try header.read(ProRes.frameContent(video.videoConfiguration()))
            .info.codecName = name
            .info.width     = cast(s32, header.width)
            .info.height    = cast(s32, header.height)
        }
        else if video.pictureKind() == PictureKind.Mpeg4
        {
            .info.codecName = "MPEG-4 Part 2"

            // The setup headers state the geometry outright.
            var probe: Mpeg4.Decoder
            try probe.configure(video.videoConfiguration())
            .info.width  = cast(s32, probe.layer.width)
            .info.height = cast(s32, probe.layer.height)
            aspectWidth  = probe.layer.sampleAspectWidth
            aspectHeight = probe.layer.sampleAspectHeight
        }
        else if video.isHevcVideo()
        {
            .info.codecName = "H.265 / HEVC"

            // The stream answers its own geometry, so the parameter sets are read once here and
            // once more when the sample table exists.
            var probe: Hevc.HevcStream
            var empty: Array!{SampleEntry}
            empty.add({0, 0, 0, true})
            try probe.open(video.codecPrivate.toSlice(), #move empty)
            .info.width  = probe.width
            .info.height = probe.height
            aspectWidth  = probe.sampleAspectWidth
            aspectHeight = probe.sampleAspectHeight
        }
        else
        {
            .info.codecName = "H.264 / AVC"
            var probe: H264.Decoder
            probe.containerWidth  = video.width
            probe.containerHeight = video.height
            try probe.configure(video.codecPrivate.toSlice())
            let sps = probe.firstSps()
            if not sps
            {
                fail InvalidFormatError{"H.264 decoder configuration has no sequence parameter set"}
            }

            .info.width  = sps.width()
            .info.height = sps.height()
            aspectWidth  = sps.sampleAspectWidth
            aspectHeight = sps.sampleAspectHeight
            .codesFields = not sps.frameMbsOnly
        }

        let display = video.displaySize(.info.width, .info.height)
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
        if not video.hasDisplaySize()
        {
            let codecDisplay = pictureDisplaySize(.info.width, .info.height, aspectWidth, aspectHeight)
            .info.displayWidth  = codecDisplay.width
            .info.displayHeight = codecDisplay.height
        }

        if video.defaultDuration
        {
            .info.frameRate = try frameRateFromDuration(video.defaultDuration)
        }

        if layout.durationTicks > 0
        {
            .durationSeconds = layout.durationTicks * cast(f64, layout.timestampScale) / 1_000_000_000.0
        }
    }

    mtd openMemory(layout: *Layout) fail
    {
        let video = ref layout.tracks[layout.selectedVideo]
        if video.videoSamples.count > Swag.U32.Max
        {
            fail OverflowError{"Matroska video sample table is too large"}
        }

        if video.hasUndisplayedPackets()
        {
            try .configurePacketMetadata(video)
        }

        .info.frameCount = video.videoSamples.count
        try .video.open(video.pictureKind(), video.videoConfiguration(), video.videoSamples.toSlice(), video.headerStrip.toSlice(), video.width, video.height, video.attachedUndisplayed(), video.matrixCoefficients)
        .streamOpen             = true
        .streamSampleCount      = .info.frameCount
        .streamUndisplayedCount = video.attachedUndisplayed().count
        .presentationOrigin     = .video.presentationTimeAtRank(0)
        let lastTimestamp = .video.presentationTimeAtRank(.info.frameCount - 1)
        let timestampSpan = cast(u64, (lastTimestamp - .presentationOrigin))
        let observed      = .info.frameCount > 1 ? Math.max(timestampSpan / (.info.frameCount - 1), 1) : 0
        .info.frameRate = try frameRateFromDuration(video.pictureDuration(observed))
        let period = cast(f64, .info.frameRate.denominator()) / cast(f64, .info.frameRate.numerator())
        .durationSeconds = cast(f64, .info.frameCount) * period
        if .streamUndisplayedCount
        {
            .durationSeconds = Math.max(.durationSeconds, cast(f64, timestampSpan) / 1_000_000_000.0 + period)
        }

        .memoryComplete = true
    }

    mtd appendAvailableFrames(track: *const Track) fail
    {
        let samples = track.videoSamples.toSlice()
        if samples.count <= .streamSampleCount
        {
            return
        }

        let added       = samples[.streamSampleCount until samples.count]
        let undisplayed = track.attachedUndisplayed()
        let references  = undisplayed[.streamUndisplayedCount until undisplayed.count]
        if not .streamOpen
        {
            try .video.open(track.pictureKind(), track.videoConfiguration(), added, track.headerStrip.toSlice(), track.width, track.height, references, track.matrixCoefficients)
            .streamOpen         = true
            .presentationOrigin = .video.presentationTimeAtRank(0)
        }
        else
        {
            try .video.appendFrames(added, references)
        }

        .streamSampleCount      = samples.count
        .streamUndisplayedCount = undisplayed.count
        .noteUndisplayedPackets()
    }

    mtd replaceAvailableFrames(track: *const Track) fail
    {
        let samples     = track.videoSamples.toSlice()
        let undisplayed = track.attachedUndisplayed()
        if not .streamOpen
        {
            try .video.open(track.pictureKind(), track.videoConfiguration(), samples, track.headerStrip.toSlice(), track.width, track.height, undisplayed, track.matrixCoefficients)
            .streamOpen = true
        }
        else
        {
            try .video.replaceFrames(samples, undisplayed)
        }

        .streamSampleCount      = samples.count
        .streamUndisplayedCount = undisplayed.count
        .noteUndisplayedPackets()
    }

    // Decides whether a rank must be counted from the first cluster.
    //
    // VP8 stores its undisplayed pictures as packets of their own. VP9 writers join them to the
    // following displayed picture, so ranks stay as regular as those of any other codec until a
    // packet without a picture is seen.
    mtd noteUndisplayedPackets()
    {
        .countsPictures = .countsPictures or .video.kind == PictureKind.Vp8 or .streamUndisplayedCount != 0
    }

    mtd targetTimestamp(index: u64)->s64
    {
        let rate = .info.frameRate
        if not rate.isValid()
        {
            return .presentationOrigin
        }

        let offset = cast(f64, index) * cast(f64, rate.denominator()) * 1_000_000_000.0 / cast(f64, rate.numerator())
        if offset >= cast(f64, Swag.S64.Max) - cast(f64, .presentationOrigin)
        {
            return Swag.S64.Max
        }

        return .presentationOrigin + cast(s64, Math.round(offset))
    }

    mtd startSoundIndex() fail
    {
        let fileIndex = .fileIndex
        if not fileIndex or Atomic.get(ref fileIndex.soundStatus) != SoundIndexIdle
        {
            return
        }

        if not fileIndex.progressive!.hasTimedTracks()
        {
            Atomic.exchange(ref fileIndex.soundStatus, SoundIndexReady)
            return
        }

        let index: *FileIndex = fileIndex
        Atomic.exchange(ref index.soundStatus, SoundIndexRunning)
        index.soundWorker.start(.Background)
        index.soundIndex.submit(func|index|()
        {
            var indexErrorOutcome: Swag.Error
            catch buildSoundIndex(index) into indexErrorOutcome
            let indexError = indexErrorOutcome.value()
            Atomic.exchange(ref index.soundStatus, indexError != null ? SoundIndexFailed : SoundIndexReady)
        },
                                executor: ref index.soundWorker)
    }

    // Restarts the single demux cursor on the key cluster advertised by Cues.
    mtd seekWindow(index: u64) fail
    {
        .keyWindow       = false
        .windowFirstRank = 0
        let fileIndex = unwrap .fileIndex
        Atomic.exchange(ref fileIndex.soundPause, 1)
        .resumeSoundIndexAfterDecode = true
        let layout = unwrap fileIndex.progressive
        let bytes  = fileIndex.region.bytes()
        let target = .targetTimestamp(index)
        .soundWindowAttempt = 0

        // A container whose sound this module cannot read has no window to build; asking for one
        // walked the whole file looking for packets that were never going to appear.
        if target >= 0 and
           not .pictureOnly and
           layout.hasTimedTracks()
        {
            selectSoundWindow(fileIndex, cast(u64, target))
            discard catch buildSoundWindow(fileIndex, cast(u64, target))
        }

        if .variableVideoTiming or .countsPictures
        {
            // Cues give timestamps and byte offsets. Undisplayed packets leave gaps between
            // them, so a presentation rank then requires counting from the first cluster.
            try layout.resetMediaAt(layout.segment.data)
            if not (try layout.indexWindow(bytes, index, ref fileIndex.cancel))
            {
                fail BadParameterError{"video reader operation was cancelled"}
            }

            let video = ref layout.tracks[layout.selectedVideo]
            try .replaceAvailableFrames(video)
            if .countsPictures
            {
                .presentationOrigin = .video.presentationTimeAtRank(0)
            }

            .windowBaseRank = 0
            return
        }

        // Writers also list the pictures that start a gradual refresh. The one before the position is
        // only a start when its refresh is complete there, and otherwise an earlier one is.
        var cueLimit = target
        while true
        {
            let cue = target >= 0 ? layout.cueAtOrBefore(cast(u64, cueLimit)) : null
            if cue
            {
                try layout.resetMediaAt(cue.clusterOffset)
            }
            else if target > 0 and layout.cues.isEmpty()
            {
                try layout.resetMediaAt(layout.clusterBefore(bytes, cast(u64, target)))
            }
            else
            {
                try layout.resetMediaAt(layout.segment.data)
            }

            var reachedTarget: bool
            while not layout.indexComplete and not reachedTarget
            {
                let video = ref layout.tracks[layout.selectedVideo]
                let count = video.videoSamples.count
                if count == Swag.U64.Max
                {
                    fail OverflowError{"Matroska video sample table is too large"}
                }

                if not (try layout.indexUntil(bytes, count + 1, ref fileIndex.cancel))
                {
                    fail BadParameterError{"video reader operation was cancelled"}
                }

                for sample in video.videoSamples where sample.presentationTime >= target
                {
                    reachedTarget = true
                    break
                }
            }

            let video = ref layout.tracks[layout.selectedVideo]
            if video.videoSamples.isEmpty()
            {
                fail BadParameterError{"Matroska frame index exceeds the stream frame count"}
            }

            // Complete one following cluster before handing packets to H.264 so B-picture reorder
            // across the target cluster boundary is already represented.
            if not layout.indexComplete
            {
                let count = video.videoSamples.count
                if not (try layout.indexUntil(bytes, count + 1, ref fileIndex.cancel))
                {
                    fail BadParameterError{"video reader operation was cancelled"}
                }
            }

            try .replaceAvailableFrames(video)
            var localRank = 0_u64
            while localRank < .streamSampleCount and .video.presentationTimeAtRank(localRank) < target
            {
                localRank += 1
            }

            if localRank >= .streamSampleCount
            {
                fail BadParameterError{"Matroska frame index exceeds the stream frame count"}
            }

            .windowBaseRank = index >= localRank ? index - localRank : 0
            if not cue
            {
                return
            }

            var media = ByteSource.openMemory(bytes)
            let first = try .video.firstRankOfWindow(ref media)
            let start = cast(s64, cue.timestamp * layout.timestampScale)
            if localRank >= first or start <= 0
            {
                .windowFirstRank = Math.min(first, localRank)
                return
            }

            cueLimit = start - 1
        }
    }

    mtd ensureFrames(index: u64) fail
    {
        if .memoryComplete
        {
            if index >= .info.frameCount
            {
                fail BadParameterError{"Matroska frame index exceeds the stream frame count"}
            }

            return
        }

        let fileIndex = unwrap .fileIndex
        if Atomic.get(ref fileIndex.cancel)
        {
            fail BadParameterError{"video reader operation was cancelled"}
        }

        let layout = unwrap fileIndex.progressive
        let bytes  = fileIndex.region.bytes()
        if not .streamOpen
        {
            if not (try layout.indexWindow(bytes, 0, ref fileIndex.cancel))
            {
                fail BadParameterError{"video reader operation was cancelled"}
            }

            let video = ref layout.tracks[layout.selectedVideo]
            try .appendAvailableFrames(video)
            if not .streamOpen
            {
                fail InvalidFormatError{"Matroska video track has no blocks"}
            }

            .presentationOrigin = .video.presentationTimeAtRank(0)
            .refineFrameRate()
        }

        // A picture ahead of the window is reached by walking the index forward, which is
        // what the walk is already positioned for: restarting the reader at a cue instead
        // rebuilds the sound window, forgets every packet location the window holds, and
        // indexes the same clusters again. That restart costs between a quarter of a second
        // and two on a film read across a network share, and playback asks for it every time
        // it skips ahead to recover, which is precisely when it has no time to spare.
        // A jump longer than what the walk would cover, and every jump backwards, still
        // restarts at the nearest cue.
        let ahead      = index >= .windowBaseRank ? index - .windowBaseRank : Swag.U64.Max
        let exactRanks = .countsPictures and .windowBaseRank == 0
        if .keyWindow or
           ahead == Swag.U64.Max or
           ahead < .windowFirstRank or
           (not exactRanks and ahead > .streamSampleCount + ForwardWalkSamples)
        {
            try .seekWindow(index)
        }
        else
        {
            let localIndex = ahead
            if not (try layout.indexWindow(bytes, localIndex, ref fileIndex.cancel))
            {
                fail BadParameterError{"video reader operation was cancelled"}
            }

            let video = ref layout.tracks[layout.selectedVideo]
            try .appendAvailableFrames(video)
        }

        if index < .windowBaseRank or index - .windowBaseRank >= .streamSampleCount
        {
            fail BadParameterError{"Matroska frame index exceeds the stream frame count"}
        }

        if layout.indexComplete and not .windowBaseRank
        {
            .info.frameCount = .streamSampleCount
        }
    }

    // Returns the time between two pictures of the window that no other picture comes between.
    //
    // A window that ends inside a reordered group misses pictures, which inflates `average`. The
    // shortest distance is free of those gaps. It only gives way to the average when rounding to
    // milliseconds explains the difference.
    mtd shortestSpacing(average: u64)->u64
    {
        var shortest = average
        for rank in 1 until .streamSampleCount
        {
            let spacing = .video.presentationTimeAtRank(rank) - .video.presentationTimeAtRank(rank - 1)
            if spacing > 0
            {
                shortest = Math.min(shortest, cast(u64, spacing))
            }
        }

        const RoundingNanoseconds = 1_000_000_u64
        return average - shortest <= RoundingNanoseconds ? average : shortest
    }

    // Replaces a declared frame duration the pictures themselves contradict.
    //
    // `DefaultDuration` is what a track states about itself, and a muxer can state anything: one
    // film of a real library declares one millisecond, which reads as a thousand pictures a
    // second and puts the playback clock a thousand times past where the picture is. The times
    // the pictures actually carry are the answer, and by here the first window of them is
    // indexed. They are believed only when they disagree with the declaration by half again,
    // which no rounding of a real rate ever does.
    mtd refineFrameRate()
    {
        if .streamSampleCount < 2
        {
            return
        }

        let span = cast(u64, (.video.presentationTimeAtRank(.streamSampleCount - 1) - .presentationOrigin))
        if not span
        {
            return
        }

        var observed = Math.max(span / (.streamSampleCount - 1), 1)
        let layout   = unwrap .fileIndex!.progressive
        let track    = ref layout.tracks[layout.selectedVideo]
        if track.joinsFields and track.defaultDuration
        {
            observed        = track.pictureDuration(.shortestSpacing(observed))
            .info.frameRate = catch frameRateFromDuration(observed) orelse {}
        }

        let declared  = .info.frameRate.isValid() ? cast(u64, Math.round(1_000_000_000.0 * cast(f64, .info.frameRate.denominator()) / cast(f64, .info.frameRate.numerator()))) : 0
        let reference = declared ? declared : observed
        for rank in 1 until .streamSampleCount
        {
            let previous = cast(f64, .video.presentationTimeAtRank(rank - 1))
            let current  = cast(f64, .video.presentationTimeAtRank(rank))
            let duration = current - previous
            if duration <= 0 or Math.abs(duration - cast(f64, reference)) > cast(f64, reference) * 0.5
            {
                .variableVideoTiming = true
                break
            }
        }

        if declared and observed * 2 < declared * 3 and declared * 2 < observed * 3
        {
            return
        }

        .info.frameRate = catch frameRateFromDuration(observed) orelse {}
    }

    // Converts an absolute container timestamp to the first display rank not earlier than it.
    mtd const frameAtTimestamp(timestampNanoseconds: f64)->u64
    {
        let rate = .info.frameRate
        if not rate.isValid()
        {
            return 0
        }

        let seconds = Math.max((timestampNanoseconds - cast(f64, .presentationOrigin)) / 1_000_000_000.0, 0)
        return cast(u64, Math.ceil(seconds * cast(f64, rate.numerator()) / cast(f64, rate.denominator())))
    }

    // Keeps the bounded sound window ahead of the picture being decoded.
    //
    // A window covers a fixed run of sound from where it was built. Playing past its end is
    // silence until the background walk publishes the complete tables, which is minutes on a
    // large file; building the next window as the picture approaches the end of this one is what
    // keeps the sound running in between.
    mtd extendSoundWindow(index: u64)
    {
        let fileIndex = .fileIndex
        if not fileIndex or not fileIndex.progressive!.hasTimedTracks()
        {
            return
        }

        if not Atomic.get(ref fileIndex.currentSeekSound)
        {
            return
        }

        let target = .targetTimestamp(index)
        if target < 0 or target < .soundWindowAttempt
        {
            return
        }

        if target + SoundWindowRefreshNanoseconds < Atomic.get(ref fileIndex.seekSoundEnd)
        {
            return
        }

        // A window that cannot be built is not retried on the next picture: the walk that would
        // fix it is already running, and asking again every frame would stall every one of them.
        .soundWindowAttempt = target + SoundWindowRetryNanoseconds
        .requestSoundWindow(fileIndex, cast(u64, target))
    }

    // Asks the worker for a window covering `target`, and returns without waiting for it.
    //
    // The walk reads every cluster between the last cue and the position asked for, which is one
    // to two seconds on a large film read across a network share. Done on the thread that decodes,
    // that is the run-ahead queue emptied and a picture skipped; the player already knows how to
    // show a picture whose sound has not arrived yet, so the walk runs on its own worker instead.
    //
    // One build at a time: a second request while one is in flight is dropped, and the picture
    // that wanted it asks again once its retry delay has passed.
    mtd requestSoundWindow(index: *FileIndex, target: u64)
    {
        if index.windowBuild.isPending()
        {
            return
        }

        selectSoundWindow(index, target)
        if not index.windowWorker.isStarted()
        {
            index.windowWorker.start()
        }

        // A synchronous seek may have moved the target since: the build follows the latest one.
        index.windowBuild.submit(func|index|()
        {
            discard catch buildSoundWindow(index, Atomic.get(ref index.windowTarget))
        },
                                 executor: ref index.windowWorker)
    }

    mtd resumeSoundIndex()
    {
        if not .resumeSoundIndexAfterDecode
        {
            return
        }

        .resumeSoundIndexAfterDecode = false
        Sync.scopedLock(ref .fileIndex!.soundLock)
        Atomic.exchange(ref .fileIndex.soundPause, 0)
        if Atomic.get(ref .fileIndex.soundStage)
        {
            Atomic.exchange(ref .fileIndex.currentSeekSound, 0)
        }
    }

    mtd opDrop()
    {
        if .fileIndex
        {
            Memory.delete(.fileIndex)
            .fileIndex = null
        }
    }
}

// Describes the media available from an identified Matroska or WebM track table.
public enum TrackSupport
{
    Unknown         // The prefix did not contain a complete recognizable track table.
    Picture         // A playable picture track is available.
    Sound           // Playable sound is available and no picture can be decoded.
    Unsupported     // The track table contains neither playable pictures nor sound.
}

// Identifies supported tracks from a complete Tracks element in the first 4096 bytes of `bytes`.
// The probe never decodes packets and returns `.Unknown` when the prefix is inconclusive.
public func probeTrackSupport(bytes: [..] const u8)->TrackSupport
{
    return catch trackSupportInPrefix(bytes[until Math.min(bytes.count, 4096)]) { return .Unknown; }
}

// Reads track support when a file's track table was outside the probed prefix.
// The reader follows the container metadata and leaves media packets and cue indexes unread.
// File access or invalid container metadata report `fail`.
public func readTrackSupport(fileName: string)->TrackSupport fail
{
    var file   = try ByteSource.openFile(fileName, .ReadWrite | .Delete)
    let region = try file.mapFile()
    var layout: Layout
    try layout.parseMetadata(region.bytes(), readCues: false)
    return layout.audioOnly ? .Sound : .Picture
}

private func trackSupportInPrefix(bytes: [..] const u8)->TrackSupport fail
{
    var layout: Layout
    var container = try layout.openContainer(bytes, prefix: true)
    let cursor    = ref container.cursor
    let end       = container.segment.end
    while not cursor.atEnd(end)
    {
        let element = try cursor.readElement(end)
        if element.isUnknown
        {
            return .Unknown
        }

        if element.id == TracksId
        {
            try layout.parseTracks(cursor, element)
            var picture: bool
            for ref track in layout.tracks where track.isPlayableVideo()
            {
                if track.width > 0 and track.height > 0
                {
                    return .Picture
                }

                picture = true
            }

            // Some supported codecs supply their dimensions in a codec header. A probe cannot
            // name them as pictures from the track table alone, but must leave them to the reader.
            if picture
            {
                return .Unknown
            }

            for ref track in layout.tracks where track.isPlayableAudio()
            {
                return .Sound
            }

            return .Unsupported
        }

        try cursor.seek(element.end)
    }

    return .Unknown
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool
    {
        if bytes.count < 4 or
           bytes[0] != 0x1A or
           bytes[1] != 0x45 or
           bytes[2] != 0xDF or
           bytes[3] != 0xA3
        {
            return false
        }

        return probeTrackSupport(bytes) == .Picture
    }
}

impl IVideoContainerProbe for Decoder
{
    // The tracks lie past the prefix when long headers or attachments come first.
    mtd impl matchesContainer(bytes: [..] const u8)->bool => bytes.count >= 4 and Slice.equals(bytes[until 4], [0x1A, 0x45, 0xDF, 0xA3])
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Matroska multimedia container", ".mkv;.webm;.mka"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        let path = source.path()
        if path.count
        {
            var region = try source.mapFile()
            .fileIndex             = Memory.new!{FileIndex}()
            .fileIndex.region      = #move region
            .fileIndex.progressive = Memory.new!{Layout}()
            try .fileIndex.progressive.parseMetadata(.fileIndex.region.bytes())
            .fileIndex.path = path
            if not .pictureOnly
            {
                .container = .fileIndex.progressive.describeContainer(.fileIndex.region.bytes())
                if .container.chapters.count
                {
                    .container.shiftChapters(cast(f64, catch pictureOrigin(.fileIndex) orelse 0) / 1_000_000_000.0)
                }
            }

            if .fileIndex.progressive.audioOnly
            {
                // The sound of a file without pictures is its whole content, so its packets are
                // indexed before the reader is handed back.
                if .pictureOnly
                {
                    let codec = .fileIndex.progressive.unavailablePictureCodec.toString()
                    if codec.count
                    {
                        fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support Matroska codec '%'", codec))}
                    }

                    fail UnsupportedFormatError{"Matroska file has no picture track"}
                }

                .info.codecName = "Matroska audio"
                .info.unavailablePictureCodec = .fileIndex.progressive.unavailablePictureCodec
                try buildSoundIndex(.fileIndex)
                Atomic.exchange(ref .fileIndex.soundStatus, SoundIndexReady)
                return .info
            }

            try .configureMetadata(.fileIndex.progressive)
            if .codesFields
            {
                // The declared duration can be that of one field. Only the first blocks tell.
                try .ensureFrames(0)
            }

            // The opening window reads a minute of interleaved clusters and the complete scan reads
            // the whole file. A reader that wants pictures alone needs neither: across a network
            // share, they made one thumbnail of a film read over a hundred megabytes.
            if .pictureOnly
            {
                return .info
            }

            // The opening sound window is built beside the picture rather than before it. It
            // reads a minute of interleaved clusters, which is a second on a film read across a
            // network share, and a player has nothing to show for that second: it can present
            // its first picture as soon as the video is ready and let the sound join it, which
            // is what it already does after every seek.
            if .fileIndex.progressive.hasTimedTracks()
            {
                .requestSoundWindow(.fileIndex, 0)
            }

            try .startSoundIndex()
            return .info
        }

        // A memory source lends its whole stream at once, which is what the layout parses.
        if not source.size()
        {
            fail InvalidFormatError{"Matroska memory source has no bytes"}
        }

        try source.seek(0)
        let bytes = try source.peek(source.size())
        var layout: Layout
        discard try layout.parse(bytes)
        if layout.audioOnly
        {
            fail UnsupportedFormatError{"Matroska audio without pictures needs a file source"}
        }

        if not .pictureOnly
        {
            let origin = layout.firstPictureTime()
            .container = layout.describeContainer(bytes)
            .container.shiftChapters(cast(f64, origin) / 1_000_000_000.0)
            try buildSubtitleTracks(bytes, ref layout, origin, ref .memorySubtitleTracks)
            try buildPictureSubtitles("", bytes, ref layout, origin, ref .memoryPictureSubtitles)
        }

        try .openMemory(ref layout)
        return .info
    }

    mtd impl syncFrameAt(index: u64)->u64
    {
        let fileIndex = .fileIndex
        if index >= .windowBaseRank and index - .windowBaseRank < .streamSampleCount
        {
            let local = .video.syncRankAt(index - .windowBaseRank)
            if local < .streamSampleCount or not fileIndex or fileIndex.progressive!.indexComplete
            {
                return .windowBaseRank + local
            }
        }

        if .variableVideoTiming and fileIndex
        {
            // The cue table has timestamps but no display ranks; index from the start to answer
            // this rank exactly instead of returning a cue estimated from the average rate.
            var indexOutcome: Swag.Error
            discard catch .ensureFrames(index) into indexOutcome
            if indexOutcome.value() != null
            {
                let layout = unwrap fileIndex.progressive
                if layout.indexComplete
                {
                    return layout.tracks[layout.selectedVideo].videoSamples.count
                }

                return index
            }

            if index >= .windowBaseRank and index - .windowBaseRank < .streamSampleCount
            {
                return .windowBaseRank + .video.syncRankAt(index - .windowBaseRank)
            }

            return index
        }

        if not fileIndex
        {
            return index
        }

        let timestamp = .targetTimestamp(index)
        if timestamp < 0
        {
            return index
        }

        let layout = unwrap fileIndex.progressive

        // Without a cue table nothing says where the next clean point is, which is not the same as
        // saying none remains: answering the frame count sent every seek of such a file to its end.
        if layout.cues.isEmpty()
        {
            return index
        }

        let cue = layout.cueAtOrAfter(cast(u64, timestamp))
        if cue
        {
            let cueNanoseconds = cast(f64, cue.timestamp) * cast(f64, layout.timestampScale)
            return Math.max(index, .frameAtTimestamp(cueNanoseconds))
        }

        return .frameAtTimestamp(.durationSeconds * 1_000_000_000.0 + cast(f64, .presentationOrigin))
    }

    // Makes sure the window reaches a sample the container marks as a clean decode point.
    //
    // A container that marks nothing leaves the first sample as the only place a decode can start.
    // A window that stops short of the first mark looks exactly the same, so it is widened until
    // one shows up or the file runs out; only then is the absence of a mark a fact rather than a
    // consequence of how little has been read. A stream clipped in the middle of a group has no
    // clean start before its first mark, and starting anyway decodes slices whose references were
    // cut away with the file they came from.
    mtd ensureDecodablePoint() fail
    {
        if .memoryComplete or .sawVideoSync
        {
            return
        }

        let fileIndex = unwrap .fileIndex
        let layout    = unwrap fileIndex.progressive
        let bytes     = fileIndex.region.bytes()
        var reach     = .streamSampleCount
        while true
        {
            let samples = layout.tracks[layout.selectedVideo].videoSamples.toSlice()
            while .syncScanAt < samples.count
            {
                if samples[.syncScanAt].startsDecodableGroup()
                {
                    .sawVideoSync = true
                    return
                }

                .syncScanAt += 1
            }

            if layout.indexComplete
            {
                return
            }

            reach += 64
            if not (try layout.indexWindow(bytes, reach, ref fileIndex.cancel))
            {
                fail BadParameterError{"video reader operation was cancelled"}
            }

            try .appendAvailableFrames(ref layout.tracks[layout.selectedVideo])
        }
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if .fileIndex and Atomic.get(ref .fileIndex.soundStatus) == SoundIndexRunning
        {
            // Video reconstruction has the foreground deadline. The complete audio packet scan
            // can use every idle gap, but must not compete for a core or mapped pages while one
            // picture is being sought and decoded; the bounded sound window remains available.
            Atomic.exchange(ref .fileIndex.soundPause, 1)
            .resumeSoundIndexAfterDecode = true
        }

        defer #fail .resumeSoundIndex()
        .extendSoundWindow(index)
        try .ensureFrames(index)
        try .ensureDecodablePoint()
        .video.seekTo(index - .windowBaseRank)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail
    {
        defer .resumeSoundIndex()

        // The demuxer already owns a mapped view. Serving payloads from it avoids turning every
        // video packet separated by another track into a small seek on the original file handle.
        if .fileIndex
        {
            var media = ByteSource.openMemory(.fileIndex.region.bytes())
            try .video.decodeNext(ref media, target)
            return
        }

        try .video.decodeNext(source, target)
    }
}

impl IKeyPictureDecoder for Decoder
{
    mtd impl seekKeyPicture(_: *ByteSource, seconds: f64)->bool fail
    {
        let fileIndex = .fileIndex
        if .memoryComplete or not fileIndex
        {
            return false
        }

        let layout = unwrap fileIndex.progressive
        let bytes  = fileIndex.region.bytes()
        let video  = ref layout.tracks[layout.selectedVideo]
        if video.hasUndisplayedPackets() and not .streamOpen and not fileIndex.originKnown
        {
            // The first cue can name a key packet before the first displayed picture. Read
            // that displayed timestamp before converting the requested time to the cue timeline.
            if not (try layout.indexUntil(bytes, 1, ref fileIndex.cancel))
            {
                fail BadParameterError{"video reader operation was cancelled"}
            }

            if video.videoSamples.isEmpty()
            {
                fail InvalidFormatError{"Matroska picture track has no displayed pictures"}
            }

            .presentationOrigin   = video.videoSamples.front().presentationTime
            fileIndex.originKnown = true
        }

        let time   = cast(f64, .presentationOrigin) + Math.max(seconds, 0) * 1_000_000_000.0
        let target = cast(u64, Math.min(Math.max(time, 0), cast(f64, Swag.S64.Max)))

        // Without a cue table the cluster comes from an offset estimated from the duration, which
        // writers start on a clean picture just as they start the clusters a cue names.
        var clusterOffset = layout.segment.data
        if layout.cues.isEmpty()
        {
            clusterOffset = try layout.clusterBefore(bytes, target, ref fileIndex.cancel)
        }
        else
        {
            let cue = layout.cueAtOrBefore(target)
            if not cue
            {
                return false
            }

            if not (try layout.hasTopLevelClusterAt(bytes, cue.clusterOffset, ref fileIndex.cancel))
            {
                return false
            }

            clusterOffset = cue.clusterOffset
        }

        layout.stopAtSync = true
        defer layout.stopAtSync = false
        try layout.resetMediaAt(clusterOffset)

        // A cue names a cluster that opens on a clean picture; a few clusters of slack cover a
        // writer that put it a little further in.
        for KeyPictureClusters
        {
            if layout.indexComplete
            {
                break
            }

            if not (try layout.indexUntil(bytes, video.videoSamples.count + 1, ref fileIndex.cancel))
            {
                fail BadParameterError{"video reader operation was cancelled"}
            }

            if not video.videoSamples.isEmpty() and video.videoSamples.back().startsDecodableGroup()
            {
                break
            }
        }

        if video.videoSamples.isEmpty() or not video.videoSamples.back().startsDecodableGroup()
        {
            return false
        }

        try .replaceAvailableFrames(video)
        .keyWindow      = true
        .windowBaseRank = .frameAtTimestamp(cast(f64, video.videoSamples.back().presentationTime))

        // The start of a gradual refresh is listed like a key picture and shows nothing alone.
        var media = ByteSource.openMemory(bytes)
        if video.videoSamples.count == 1 and (try .video.firstRankOfWindow(ref media))
        {
            return false
        }

        .video.seekTo(.video.syncRankAt(0))
        return true
    }
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => true

    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        defer .resumeSoundIndex()
        if .fileIndex
        {
            var media = ByteSource.openMemory(.fileIndex.region.bytes())
            try .video.decodeNextPlanes(ref media, target)
            return
        }

        try .video.decodeNextPlanes(source, target)
    }
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32
    {
        let fileIndex = .fileIndex
        if not fileIndex
        {
            return 0
        }

        let seekSound = Atomic.get(ref fileIndex.currentSeekSound)
        if seekSound
        {
            return cast(u32, cast(*PublishedSound, seekSound).tracks.count)
        }

        return Atomic.get(ref fileIndex.soundStage) ? cast(u32, fileIndex.soundTracks.count) : 0
    }

    mtd impl audioTrack(index: u32)->maybe *const SoundFile
    {
        let fileIndex = .fileIndex
        if not fileIndex
        {
            return null
        }

        let seekSound = Atomic.get(ref fileIndex.currentSeekSound)
        if seekSound
        {
            let tracks = ref cast(*PublishedSound, seekSound).tracks
            return index < tracks.count ? ref tracks[index] : null
        }

        if not Atomic.get(ref fileIndex.soundStage)
        {
            return null
        }

        return index < fileIndex.soundTracks.count ? ref fileIndex.soundTracks[index] : null
    }
}

impl ISubtitleDecoder for Decoder
{
    mtd const impl subtitleTrackCount()->u32
    {
        let fileIndex = .fileIndex
        if not fileIndex
        {
            return cast(u32, .memorySubtitleTracks.count)
        }

        let seekSound = Atomic.get(ref fileIndex.currentSeekSound)
        if seekSound
        {
            return cast(u32, cast(*PublishedSound, seekSound).subtitles.count)
        }

        return Atomic.get(ref fileIndex.soundStage) ? cast(u32, fileIndex.subtitleTracks.count) : 0
    }

    mtd const impl subtitleTrack(index: u32)->maybe *const Subtitle.Track
    {
        let fileIndex = .fileIndex
        if not fileIndex
        {
            return index < .memorySubtitleTracks.count ? ref .memorySubtitleTracks[index] : null
        }

        let seekSound = Atomic.get(ref fileIndex.currentSeekSound)
        if seekSound
        {
            let tracks = ref cast(*PublishedSound, seekSound).subtitles
            return index < tracks.count ? ref tracks[index] : null
        }

        if not Atomic.get(ref fileIndex.soundStage)
        {
            return null
        }

        return index < fileIndex.subtitleTracks.count ? ref fileIndex.subtitleTracks[index] : null
    }
}

impl IPictureSubtitleDecoder for Decoder
{
    mtd const impl pictureSubtitleTrackCount()->u32
    {
        let tracks = .publishedPictureSubtitles()
        return tracks ? cast(u32, tracks.count) : 0
    }

    mtd const impl pictureSubtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack
    {
        let tracks = .publishedPictureSubtitles()
        return tracks and index < tracks.count ? ref tracks[index] : null
    }

    // Returns the last tracks the index published, or `null` before the first ones.
    private mtd const publishedPictureSubtitles()->maybe *const Array!{Subtitle.PictureTrack}
    {
        let fileIndex = .fileIndex
        if not fileIndex
        {
            return ref .memoryPictureSubtitles
        }

        let seekSound = Atomic.get(ref fileIndex.currentSeekSound)
        if seekSound
        {
            return ref cast(*PublishedSound, seekSound).pictures
        }

        return Atomic.get(ref fileIndex.soundStage) ? ref fileIndex.pictureSubtitles : null
    }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64
    {
        if index >= .windowBaseRank and index - .windowBaseRank < .streamSampleCount
        {
            return cast(f64, (.video.presentationTimeAtRank(index - .windowBaseRank) - .presentationOrigin)) / 1_000_000_000.0
        }

        let rate = .info.frameRate
        return rate.isValid() ? cast(f64, index) * cast(f64, rate.denominator()) / cast(f64, rate.numerator()) : 0
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        if seconds < 0
        {
            return 0
        }

        let count = .info.frameCount
        if count and seconds >= .durationSeconds
        {
            return count
        }

        // The average frame rate cannot identify a picture across a variable-rate gap. Once the
        // complete timeline is indexed from its beginning, select by the presentation times.
        if count and .windowBaseRank == 0 and .streamSampleCount == count
        {
            let target = cast(f64, .presentationOrigin) + seconds * 1_000_000_000.0
            var low    = 0_u64
            var high   = .streamSampleCount
            while low < high
            {
                let middle = low + (high - low) / 2
                if cast(f64, .video.presentationTimeAtRank(middle)) <= target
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

        let rate = .info.frameRate
        if not rate.isValid()
        {
            return 0
        }

        return Math.min(cast(u64, (seconds * cast(f64, rate.numerator()) / cast(f64, rate.denominator()))), count ? count : Swag.U64.Max)
    }
}

impl IDeferredDecoder for Decoder
{
    mtd impl frameCount()->u64 => .info.frameCount

    mtd impl frameRate()->FrameRate => .info.frameRate

    mtd impl durationInSeconds()->f64 => .durationSeconds

    mtd impl requestCancel()
    {
        if .fileIndex
        {
            Atomic.exchange(ref .fileIndex.cancel, 1)
        }
    }
}

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks()
    {
        .pictureOnly = true
    }
}
