//! Format: Matroska/EBML container decoder component.
//! Supported: H.264, H.265, MPEG-1, MPEG-2, MPEG-4 Part 2, RealVideo 4, ProRes, VC-1, VP8 version 0 through 3, VP9 and AV1 picture tracks, the last three with undisplayed key and prediction pictures, including Xiph, fixed, and EBML lacing with declared timestamps; AAC-LC, HE-AAC, AC-3, independent E-AC-3, DTS Core, FLAC, Layers II and III, Vorbis, or Opus audio; UTF-8 or ASS/SSA subtitle tracks, and PGS, VobSub, or DVB subtitle pictures, and the closed captions of the pictures, with cues, codec delay, and discard padding. An ordered edition plays as one timeline.
//! Not supported: Other picture codecs, laced video without declared timing, DVB teletext subtitles, invisible pictures of the other codecs, dependent E-AC-3 substreams, encrypted tracks, the ordered edition of a file without pictures, and writing Matroska.
//! Role: This file owns tracks, clusters, cues, timestamps, progressive indexing, and media dispatch.
//
#global namespace Matroska

using Core, Core.Errors, Pixel, Audio, Audio.Matroska, Swag

// The pixel module has an `Element` of its own.
internal alias Element = Audio.Matroska.Element
internal alias Cursor  = Audio.Matroska.Cursor

internal const VideoTrackType    = 1_u64
internal const SubtitleTrackType = 17_u64

private const AvcCodecId       = "V_MPEG4/ISO/AVC"
private const HevcCodecId      = "V_MPEGH/ISO/HEVC"
private const Mpeg4CodecId     = "V_MPEG4/ISO/ASP"
private const Mpeg2CodecId     = "V_MPEG2"
private const Mpeg1CodecId     = "V_MPEG1"
private const RealVideoCodecId = "V_REAL/RV40"
private const ProResCodecId    = "V_PRORES"
private const Vp8CodecId       = "V_VP8"
private const Vp9CodecId       = "V_VP9"
private const Av1CodecId       = "V_AV1"
private const VfwCodecId       = "V_MS/VFW/FOURCC"

// The elements of a picture track that state its colors.
private const ChromaSitingAcrossId  = 0x55B7_u32
private const ChromaSitingDownId    = 0x55B8_u32
private const ColourRangeId         = 0x55B9_u32
private const ColourTransferId      = 0x55BA_u32
private const ColourPrimariesId     = 0x55BB_u32
private const MaximumLevelId        = 0x55BC_u32
private const MaximumFrameAverageId = 0x55BD_u32
private const MasteringId           = 0x55D0_u32
private const FirstChromaticityId   = 0x55D1_u32     // Followed by seven others: x and y of red, green, blue and white.
private const MaximumLuminanceId    = 0x55D9_u32
private const MinimumLuminanceId    = 0x55DA_u32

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

private struct SubtitleSample
{
    offset:       u64
    size:         u64
    startSeconds: f64
    endSeconds:   f64
    extraOffset:  u64     // Settings and name of a WebVTT cue, stored beside its text.
    extraSize:    u64
}

private const NoTrack = Swag.U64.Max

// One random-access point from the compact Matroska Cues element.
private struct CueEntry
{
    timestamp:     u64
    clusterOffset: u64
}

// One Matroska track and the compact packet index collected for it.
internal struct Track
{
    using base: Audio.Matroska.Track     // What the container states of any track, and its sound.

    setup:                 Array!{u8}     // Setup headers a legacy track states in its stream, not in the container.
    width:                 s32
    height:                s32
    displayWidth:          u64     // What the track states it is shown at, in the unit below.
    displayHeight:         u64
    displayUnit:           u64     // 0 is pixels, 3 is a bare ratio; everything else is unusable here.
    vc1Sequence:           Vc1.Sequence     // What the headers of a VC-1 track state.
    videoSamples:          Array!{SampleEntry}
    fields:                H264.FieldPairing     // Recognizes the blocks that hold one field of an H.264 frame.
    knowsFields:           bool
    joinsFields:           bool            // Two blocks make one picture.
    waitingField:          SampleEntry     // A first field, held back until the block with the other one.
    hasWaitingField:       bool
    hevcFields:            Hevc.FieldReader        // Recognizes the blocks that hold one field of an H.265 frame.
    structures:            Array!{u8}              // What it says of every sample, when the pictures are fields.
    color:                 FrameColor              // What the track declares for its pictures.
    undisplayed:           Array!{SampleEntry}     // Packets that show no picture, in decode order.
    pendingUndisplayed:    u32                     // Those not yet followed by a displayed picture.
    pendingUndisplayedKey: bool
    realVideoClock:        RealVideo.Clock
    subtitleSamples:       Array!{SubtitleSample}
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

    // Keeps which field `sample`, the next one in decoding order, holds in an H.265 track.
    mtd noteField(bytes: [..] const u8, sample: SampleEntry)
    {
        if not .knowsFields
        {
            .hevcFields.configure(.codecPrivate.toSlice(), .headerStrip.toSlice())
            .knowsFields = true
            .joinsFields = .hevcFields.codesFields
        }

        if .hevcFields.codesFields
        {
            var source = ByteSource.openMemory(bytes)
            .structures.add(.hevcFields.readSample(ref source, sample))
        }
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

    // Returns the size the pictures of this track are shown at, or nothing when it is their own.
    //
    // A track states the two sizes separately, and their ratio is what matters: a display size
    // equal to the stored one, or missing, means square samples. Unit 0 states pixels and unit 3
    // states a bare ratio; the physical units are not something a window can act on.
    internal mtd const displaySize(width, height: s32)->struct { width, height: s32 }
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

        return .hasUndisplayedPackets() or .isMpeg2() or .isVfwMpeg4() or .isVc1() or .proResName() != null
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

    // Returns what keeps this module from playing the track.
    internal mtd const obstacle()->TrackObstacle
    {
        if .isPlayable()
        {
            return .None
        }

        if not .isEnabled
        {
            return .Disabled
        }

        if .hasEncodings and not .isZlib
        {
            return .Packing
        }

        const NeedSetup = [AvcCodecId, HevcCodecId, Mpeg4CodecId, RealVideoCodecId, VfwCodecId, ProResCodecId]
        for id in NeedSetup where .codecId == id and .codecPrivate.isEmpty()
        {
            return .Setup
        }

        return .Codec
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

    // Whether a Video for Windows header names VC-1 or WMV9 and holds its setup.
    mtd const isVc1()->bool
    {
        if .codecId != VfwCodecId or .codecPrivate.count <= Video.BitmapInfoHeaderSize
        {
            return false
        }

        return Video.isVc1FourCc(Video.bitmapCompression(.codecPrivate.toSlice()))
    }

    // Takes the mark of the last picture away when it refers to others. FFmpeg marks every picture of
    // VC-1 as one that a decode can start at.
    mtd confirmSync(stored: [..] const u8)
    {
        let sample = ref .videoSamples[.videoSamples.count - 1]
        if not sample.isSync or not .headerStrip.isEmpty()
        {
            return
        }

        if not .vc1Sequence.width
        {
            var probe: Vc1.PictureDecoder
            probe.containerWidth  = .width
            probe.containerHeight = .height
            catch probe.configure(.videoConfiguration())
            .vc1Sequence = probe.sequence
        }

        if .vc1Sequence.width
        {
            let summary = catch Vc1.summarizeSample(ref .vc1Sequence, stored) orelse {isSync: true}
            sample.isSync = summary.isSync
        }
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

        if .isVc1()
        {
            return PictureKind.Vc1
        }

        if .codecId == Mpeg4CodecId or .codecId == VfwCodecId
        {
            return PictureKind.Mpeg4
        }

        return PictureKind.Avc
    }
}

// Matroska metadata retained while the mapped stream is indexed.
internal struct Layout
{
    using base: Segment     // Timing and root element, and the walk down to the blocks.

    tracks:                  Array!{Track}
    clusters:                Array!{Element}
    clusterOffsets:          Array!{u64}
    lateChapters:            Element     // The first lists the walk over the clusters met, if any.
    lateAttachments:         Element
    clusterScanPosition:     u64     // End of the verified Segment-level element walk.
    audioTracks:             Array!{u64}
    subtitleTracks:          Array!{u64}
    pictureSubtitleTracks:   Array!{u64}
    selectedVideo:           u64  = NoTrack
    scanPosition:            u64
    indexComplete:           bool
    indexPictures:           bool = true
    captions:                StoredCaptions     // Collects the closed captions of the pictures, when a caller started it.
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
    // Parses the EBML hierarchy and indexes block payloads without reading them.
    mtd parse(bytes: [..] const u8, cancelled: maybe *u32 = null, indexPictures: bool = true, readsCaptions = false)->bool fail
    {
        .indexPictures = indexPictures
        var container = try .openContainer(bytes)
        .segment = container.segment
        if not (try .parseSegment(ref container.cursor, container.segment, cancelled))
        {
            return false
        }

        if readsCaptions
        {
            .startCaptions()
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
        let isForCaptions = not .indexPictures and not .hasStoredTracks()
        while not cursor.atEnd(.segment.end) and
              .tracks[.selectedVideo].videoSamples.count < sampleCount and
              not (isForCaptions and .captions.isOver)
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

    // Walks the elements left behind the index, whose content stays unread, to find lists that nothing announces.
    // Returns false when cancelled.
    mtd walkLists(bytes: [..] const u8, cancelled, paused: *u32)->bool fail
    {
        var cursor = .openCursor(bytes)
        try cursor.seek(.scanPosition)
        while not cursor.atEnd(.segment.end)
        {
            while Atomic.get(paused) and not Atomic.get(cancelled)
            {
                Threading.Thread.sleep(1_ms)
            }

            if Atomic.get(cancelled)
            {
                return false
            }

            let element = try .readSegmentElement(ref cursor, .segment)
            .noteList(element)
            .scanPosition = element.end
            .releaseScanned(bytes)
            try cursor.seek(element.end)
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

    // Returns where the media ends, in seconds from its first picture, or zero when the segment does not say.
    mtd const mediaEnd(origin: s64)->f64
    {
        return Math.max(.durationTicks * cast(f64, .timestampScale) - cast(f64, origin), 0) / 1_000_000_000.0
    }

    // Returns whether tracks play beside the pictures.
    mtd const hasTimedTracks()->bool => .hasStoredTracks() or not .captions.isOver

    // Returns whether the segment declares other tracks to play.
    mtd const hasStoredTracks()->bool => .audioTracks.count or .subtitleTracks.count or .pictureSubtitleTracks.count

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
            track.structures.clear()
            track.fields.restart()
            track.hasWaitingField = false
            track.undisplayed.clear()
            track.pendingUndisplayed    = 0
            track.pendingUndisplayedKey = false
            track.realVideoClock        = {}
            track.clearSound()
            track.subtitleSamples.clear()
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
        where ends .clusterOffsets
        where ends .clusters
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
        for _ in ClusterSearchAttempts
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
        where ends .clusterOffsets
        where ends .clusters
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

    // Reports whether the cluster position a cue names holds a cluster, reading only that cluster's
    // header and the identifier that follows it. A cue table is the index of its own file, so it
    // needs no walk from the first cluster: across a network share that walk costs seconds, and it
    // grows with the position asked. A candidate found by scanning bytes has no such origin, and
    // goes through [[hasTopLevelClusterAt]].
    internal mtd isCueCluster(bytes: [..] const u8, offset: u64)->bool
    {
        if offset < .segment.data or offset >= .segment.end
        {
            return false
        }

        var cursor = .openCursor(bytes)
        catch cursor.seek(offset) { return false }
        let cluster = catch .readSegmentElement(ref cursor, .segment) { return false }
        if cluster.id != ClusterId
        {
            return false
        }

        discard catch .clusterTimestamp(ref cursor, cluster) { return false }

        // The last cluster, or the one a truncated file stops in, has nothing behind it.
        if cluster.end >= Math.min(.segment.end, bytes.count)
        {
            return true
        }

        catch cursor.seek(cluster.end) { return false }
        let next = catch cursor.readElement(.segment.end) { return false }
        switch next.id
        {
        case ClusterId, CuesId, TagsId, ChaptersId, AttachmentsId, SeekHeadId, InfoId, TracksId, VoidId:
            return true

        default: return false
        }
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
    mtd nextClusterFrom(bytes: [..] const u8, from, end: u64)->struct {offset: u64, timestamp: u64}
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

    mtd parseTrack(cursor: *Cursor, entry: Element, track: *Track) fail
    {
        try cursor.seek(entry.data)
        while cursor.position < entry.end
        {
            let element = try cursor.readElement(entry.end)
            if element.id == VideoId
            {
                try .parseVideo(cursor, element, track)
            }
            else
            {
                try track.readField(cursor, element)
            }

            try cursor.seek(element.end)
        }

        try track.closeEntry()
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

    // Reads the colors a track declares for pictures whose own headers leave them out.
    mtd parseColour(cursor: *Cursor, colour: Element, track: *Track) fail
    {
        let color = ref track.color
        var across, down: u64
        try cursor.seek(colour.data)
        while cursor.position < colour.end
        {
            let element = try cursor.readElement(colour.end)
            switch element.id
            {
            case MatrixCoefficientsId:
                color.matrix = matrixCode(try cursor.readUnsigned(element))

            case ColourPrimariesId:
                color.primaries = colorCode(try cursor.readUnsigned(element))

            case ColourTransferId:
                color.transfer = colorCode(try cursor.readUnsigned(element))

            case ColourRangeId:
                let range = try cursor.readUnsigned(element)
                color.range = range == 1 ? .Limited : range == 2 ? .Full : .Unspecified

            case ChromaSitingAcrossId:
                across = try cursor.readUnsigned(element)

            case ChromaSitingDownId:
                down = try cursor.readUnsigned(element)

            case MaximumLevelId:
                color.contentLight.maximumLevel = cast(u32, Math.min(try cursor.readUnsigned(element), Swag.U32.Max))
                color.contentLight.isPresent    = true

            case MaximumFrameAverageId:
                color.contentLight.maximumFrameAverage = cast(u32, Math.min(try cursor.readUnsigned(element), Swag.U32.Max))
                color.contentLight.isPresent = true

            case MasteringId:
                color.mastering = try .parseMastering(cursor, element)
            }

            try cursor.seek(element.end)
        }

        // One stands for the place of the first luma sample, and two for the middle of two samples.
        if across == 1 and (down == 1 or down == 2)
        {
            color.chromaLocation = down == 1 ? .TopLeft : .Left
        }
        else if across == 2 and (down == 1 or down == 2)
        {
            color.chromaLocation = down == 1 ? .Top : .Center
        }
    }

    mtd parseMastering(cursor: *Cursor, mastering: Element)->MasteringDisplay fail
    {
        var result = MasteringDisplay{isPresent: true}
        try cursor.seek(mastering.data)
        while cursor.position < mastering.end
        {
            let element = try cursor.readElement(mastering.end)
            if element.id >= FirstChromaticityId and element.id < FirstChromaticityId + 8
            {
                let index = element.id - FirstChromaticityId
                let value = cast(f32, try cursor.readFloat(element))
                if index & 1
                {
                    result.primaries.y[index / 2] = value
                }
                else
                {
                    result.primaries.x[index / 2] = value
                }
            }
            else if element.id == MaximumLuminanceId
            {
                result.maximumLuminance = cast(f32, try cursor.readFloat(element))
            }
            else if element.id == MinimumLuminanceId
            {
                result.minimumLuminance = cast(f32, try cursor.readFloat(element))
            }

            try cursor.seek(element.end)
        }

        return result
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

    // Indexes the blocks of a cluster. Returns false when the walk was cancelled.
    mtd parseCluster(cursor: *Cursor, cluster: Element, cancelled: maybe *u32 = null, paused: maybe *u32 = null)->bool fail
    {
        let firstVideoSample = .tracks[.selectedVideo].videoSamples.count
        var indexer = BlockIndexer{me, firstVideoSample, cancelled, paused}
        let walk    = try .readCluster(cursor, cluster, ref indexer)
        if not walk.completed
        {
            return false
        }

        let videoSampleCount = .tracks[.selectedVideo].videoSamples.count
        if videoSampleCount > firstVideoSample
        {
            .videoChunkEnds.add(videoSampleCount)
        }

        .lastClusterTimestamp = try .timestampNanoseconds(walk.timestamp, 0)
        .hasClusterTimestamp  = true
        return true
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

    // Starts to collect the captions of the pictures, when their codec can carry some.
    mtd startCaptions()
    {
        if not .audioOnly
        {
            let track = ref .tracks[.selectedVideo]
            if not track.isZlib and track.headerStrip.isEmpty()
            {
                .captions.start(track.pictureKind(), track.codecPrivate.toSlice())
            }
        }
    }

    // Collects the captions of a block of pictures.
    mtd readCaptions(cursor: *Cursor, block: Block) fail
    {
        var at   = try .parseLaces(cursor, block)
        let time = cast(f64, try .timestampNanoseconds(block.clusterTimestamp, block.relative)) / 1_000_000_000.0
        for size, index in .laceSizes
        {
            .captions.accept(cursor.bytes[at until at + Math.min(size, CaptionHeadBytes)],
                             time + cast(f64, .tracks[.selectedVideo].defaultDuration) * index / 1_000_000_000.0)
            at += size
        }
    }

    // Indexes one block belonging to the selected picture, sound, or subtitle tracks.
    mtd indexBlock(cursor: *Cursor, block: *Block) fail
    {
        try Segment.readBlockHeader(cursor, block)
        let trackNumber        = block.trackNumber
        let clusterTimestamp   = block.clusterTimestamp
        let relative           = block.relative
        let flags              = block.flags
        let blockDurationTicks = block.durationTicks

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

        if isVideo and not .captions.isOver
        {
            // A damaged block concerns the pictures alone.
            let position = cursor.position
            catch .readCaptions(cursor, deref block) {}
            cursor.position = position
        }

        if isVideo and not .indexPictures
        {
            return
        }

        if isVideo and flags & 0x08 and not .tracks[trackIndex].hasUndisplayedPackets()
        {
            fail UnsupportedFormatError{"video decoder does not support invisible Matroska pictures"}
        }

        let payload = try .parseLaces(cursor, deref block)
        let track   = ref .tracks[trackIndex]
        if isVideo
        {
            let isSync         = block.isKey and (block.element.id != SimpleBlockId or flags & 0x80 != 0)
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

                if track.isHevcVideo()
                {
                    track.noteField(cursor.bytes, sample)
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

                if track.isVc1() and not track.isZlib
                {
                    track.confirmSync(stored)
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
                track.subtitleSamples.add(SubtitleSample{offset, size, start, start + part, block.additional.data, block.additional.end - block.additional.data})
                offset += size
            }

            return
        }

        try track.addSoundBlock(cursor.bytes, payload, .laceSizes.toSlice(), try .timestampNanoseconds(clusterTimestamp, relative), block.discardPadding)
    }
}

// Indexes the blocks of one cluster into a layout.
private struct BlockIndexer
{
    layout:           *Layout
    firstVideoSample: u64            // Pictures indexed before this cluster.
    cancelled:        maybe *u32     // The walk stops once this is set.
    paused:           maybe *u32     // The walk waits while this is set.
}

private impl IBlockSink for BlockIndexer
{
    mtd impl wantsMore()->bool
    {
        while .paused and Atomic.get(.paused)
        {
            if .cancelled and Atomic.get(.cancelled)
            {
                return false
            }

            Threading.Thread.sleep(1_ms)
        }

        return not .cancelled or not Atomic.get(.cancelled)
    }

    mtd impl takeBlock(cursor: *Cursor, block: Block) fail
    {
        var indexed = block
        try .layout.indexBlock(cursor, ref indexed)
    }

    // A key picture read alone needs nothing past it: the rest of the cluster is the megabyte the
    // read was meant to avoid.
    mtd impl hasEnough()->bool
    {
        let samples = ref .layout.tracks[.layout.selectedVideo].videoSamples
        return .layout.stopAtSync and
               samples.count > .firstVideoSample and
               samples.back().startsDecodableGroup()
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

private impl PublishedSound
{
    mtd const holds(sound: *const SoundFile)->bool
    {
        for ref track in .tracks where track == sound
        {
            return true
        }

        return false
    }
}

#[Swag.NoCopy]
internal struct FileIndex
{
    edition: Edition     // Order of play, set before the workers start.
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
    where index keeps pictures
    where index keeps subtitles
    where index keeps tracks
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
    where ends index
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

internal impl FileIndex
{
    // Releases the windows that a later one replaced, apart from the one that `playing` belongs to.
    mtd releaseWindows(playing: maybe *const SoundFile)
    {
        Sync.scopedLock(ref .soundLock)
        let current = Atomic.get(ref .currentSeekSound)
        for index in reversed(.seekSounds.count)
        {
            let window = .seekSounds[index]
            if cast(u64, window) == current or (playing and window.holds(playing))
            {
                continue
            }

            Memory.delete(window)
            .seekSounds.removeAt(index)
        }
    }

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
    for trackIndex in layout.audioTracks where not layout.tracks[trackIndex].audioPackets.isEmpty()
    {
        result.add(try layout.tracks[trackIndex].openSound(path, bytes, origin))
    }
}

// Adds to `result` the captions that the pictures of `parts` hold.
private func addCaptionTracks(layout: *Layout, origin: s64, parts: [..] const EditionPart, result: *Array!{Subtitle.Track})
{
    for ref track in layout.captions.decode(cast(f64, origin) / 1_000_000_000.0)
    {
        if parts.count == 1 and parts[0].storedEnd == Swag.F64.Inf
        {
            result.add(#move deref track)
            continue
        }

        var placed: Subtitle.Track
        placed.describe(track.displayName(), track.sourceFormat())
        for ref cue, index in track.cues
        {
            for part in parts
            {
                var start = cue.startSeconds
                var end   = cue.endSeconds
                if part.place(ref start, ref end)
                {
                    placed.addCue(start, end, track.cueContent(index))
                }
            }
        }

        placed.sortCues()
        result.add(#move placed)
    }
}

// Adds to `result` the cues of the text tracks that `parts` play, and creates those tracks when there is none.
private func buildSubtitleTracks(bytes: [..] const u8, layout: *Layout, origin: s64, parts: [..] const EditionPart, result: *Array!{Subtitle.Track}) fail
{
    let originSeconds = cast(f64, origin) / 1_000_000_000.0
    if result.isEmpty()
    {
        for trackIndex in layout.subtitleTracks
        {
            let source = ref layout.tracks[trackIndex]
            result.add(Subtitle.Track.create(source.name.toString(), source.language.toString(), source.subtitleFormat()))
        }
    }

    for trackIndex, entry in layout.subtitleTracks
    {
        let source = ref layout.tracks[trackIndex]
        let track  = ref result[entry]
        for sample in source.subtitleSamples
        {
            if sample.offset > bytes.count or sample.size > bytes.count - sample.offset
            {
                fail InvalidFormatError{"Matroska subtitle packet is truncated"}
            }

            let stored  = bytes[sample.offset until sample.offset + sample.size]
            let payload = catch Subtitle.restorePacket(stored, source.headerStrip.toSlice(), source.isZlib) orelse {}
            let text    = cast(string, payload.toSlice())
            for part in parts
            {
                var start = sample.startSeconds - originSeconds
                var end   = sample.endSeconds - originSeconds
                if not part.place(ref start, ref end)
                {
                    continue
                }

                if source.isWebVtt()
                {
                    addWebVttCue(track, start, end, text, cast(string, bytes[sample.extraOffset until sample.extraOffset + sample.extraSize]), source.isWebmWebVtt())
                }
                else
                {
                    track.addEncodedCue(start, end, text)
                }
            }
        }

        track.sortCues()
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
private func splitLine(text: string)->struct { line, rest: string }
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
// whose packets are then copied. `parts` and `result` are those of [[buildSubtitleTracks]].
private func buildPictureSubtitles(path: string, bytes: [..] const u8, layout: *Layout, origin: s64, parts: [..] const EditionPart, result: *Array!{Subtitle.PictureTrack}) fail
{
    let originSeconds = cast(f64, origin) / 1_000_000_000.0
    result.resize(layout.pictureSubtitleTracks.count)
    for trackIndex, entry in layout.pictureSubtitleTracks
    {
        let source = ref layout.tracks[trackIndex]
        let track  = ref result[entry]
        track.name     = source.name
        track.language = source.language
        track.format   = source.pictureSubtitleFormat()
        track.setup    = source.codecPrivate
        track.prefix   = source.headerStrip
        track.isZlib   = source.isZlib
        track.path     = path
        let firstSet = track.beginRun()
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

        for part in parts
        {
            track.addCues(firstSet, part.stored, part.storedEnd, part.start)
        }
    }
}

// Joins the sound and the subtitles of an ordered edition, over the media a layout has indexed.
private struct EditionTracks
{
    sounds:    Array!{JoinedSound}
    subtitles: Array!{Subtitle.Track}
    pictures:  Array!{Subtitle.PictureTrack}
}

private impl EditionTracks
{
    // Adds what `parts` play. `layout` has indexed all of their media.
    mtd add(index: *FileIndex, layout: *Layout, parts: [..] const EditionPart) fail
    {
        let path   = index.path.toString()
        let bytes  = index.region.bytes()
        let origin = try pictureOrigin(index)
        .sounds.resize(layout.audioTracks.count)
        for trackIndex, entry in layout.audioTracks
        {
            let track = ref layout.tracks[trackIndex]
            if track.audioPackets.isEmpty()
            {
                continue
            }

            let stored = try StoredSound.create(ref track.base, path, bytes, origin)
            for part in parts
            {
                try .sounds[entry].append(ref stored, part)
            }
        }

        try buildSubtitleTracks(bytes, layout, origin, parts, ref .subtitles)
        try buildPictureSubtitles(path, bytes, layout, origin, parts, ref .pictures)
    }

    // Opens the joined sounds. Afterwards, `layout` no longer describes the stored ones.
    mtd openSounds(index: *FileIndex, layout: *Layout)->Array!{SoundFile} fail
    {
        var result: #returntype
        for trackIndex, entry in layout.audioTracks where not .sounds[entry].packets.isEmpty()
        {
            result.add(try .sounds[entry].open(ref layout.tracks[trackIndex].base, index.path.toString(), index.region.bytes()))
        }

        return result
    }
}

// Publishes a bounded window around one position of an ordered edition, whose media can lie in several places.
internal func buildEditionWindow(index: *FileIndex, timestampNanoseconds: u64) fail
    where ends index
{
    let edition = ref index.edition
    let origin  = try pictureOrigin(index)
    let from    = Math.max(cast(f64, cast(s64, timestampNanoseconds) - origin) / 1_000_000_000.0, 0)
    let end     = Math.min(from + cast(f64, SoundSeekRunAheadNanoseconds) / 1_000_000_000.0, edition.duration)
    let bytes   = index.region.bytes()
    var layout: Layout
    try layout.parseMetadata(bytes)
    layout.indexPictures = false

    var joined: EditionTracks
    var at = edition.partAtTime(from)
    while at < edition.parts.count and edition.parts[at].start < end
    {
        var part    = edition.parts[at]
        let skipped = Math.max(from - part.start, 0)
        part.stored    += skipped
        part.start     += skipped
        part.storedEnd = Math.min(part.storedEnd, part.stored + end - part.start)
        at             += 1
        if part.storedEnd <= part.stored
        {
            continue
        }

        let first = origin + cast(s64, part.stored * 1_000_000_000.0)
        let cue   = layout.cueAtOrBefore(cast(u64, Math.max(first - cast(s64, SoundSeekPreRollNanoseconds), 0)))
        try layout.resetMediaAt(cue ? cue.clusterOffset : layout.segment.data)
        if not (try layout.indexAudioThrough(bytes, origin + cast(s64, part.storedEnd * 1_000_000_000.0), ref index.cancel))
        {
            fail BadParameterError{"video reader operation was cancelled"}
        }

        let parts = [part]
        try joined.add(index, ref layout, parts)
    }

    var tracks = try joined.openSounds(index, ref layout)
    if tracks.count != layout.audioTracks.count
    {
        fail InvalidFormatError{"Matroska audio window has no packets"}
    }

    publishSeekSound(index, ref tracks, ref joined.subtitles, ref joined.pictures, timestampNanoseconds, origin + cast(s64, end * 1_000_000_000.0))
}

// Publishes a bounded packet window around one media-timeline position.
internal func buildSoundWindow(index: *FileIndex, timestampNanoseconds: u64) fail
    where ends index
{
    if not index.edition.isEmpty()
    {
        try buildEditionWindow(index, timestampNanoseconds)
        return
    }

    var layout: Layout
    let bytes = index.region.bytes()
    try layout.parseMetadata(bytes)
    layout.indexPictures = false
    layout.startCaptions()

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
    try buildSubtitleTracks(bytes, ref layout, origin, [EditionPart.whole()], ref subtitles)
    addCaptionTracks(ref layout, origin, [EditionPart.whole()], ref subtitles)
    var pictures: Array!{Subtitle.PictureTrack}
    try buildPictureSubtitles(index.path.toString(), bytes, ref layout, origin, [EditionPart.whole()], ref pictures)
    publishSeekSound(index, ref tracks, ref subtitles, ref pictures, timestampNanoseconds, requestedEnd)
}

// Builds complete packet tables while the opening and seek windows remain playable.
private func buildSoundIndex(index: *FileIndex) fail
{
    var layout: Layout
    let bytes = index.region.bytes()
    try layout.parseMetadata(bytes)
    layout.indexPictures = false
    layout.startCaptions()
    if not (try layout.indexUntil(bytes, 1, ref index.cancel, ref index.soundPause))
    {
        fail BadParameterError{"video reader operation was cancelled"}
    }

    let origin = try pictureOrigin(index)
    if index.edition.isEmpty()
    {
        var tracks: Array!{SoundFile}
        try buildSoundTracks(index.path.toString(), bytes, ref layout, origin, ref tracks)
        var subtitles: Array!{Subtitle.Track}
        try buildSubtitleTracks(bytes, ref layout, origin, [EditionPart.whole()], ref subtitles)
        addCaptionTracks(ref layout, origin, [EditionPart.whole()], ref subtitles)
        var pictures: Array!{Subtitle.PictureTrack}
        try buildPictureSubtitles(index.path.toString(), bytes, ref layout, origin, [EditionPart.whole()], ref pictures)
        publishFullSound(index, ref tracks, ref subtitles, ref pictures)
    }
    else
    {
        var joined: EditionTracks
        try joined.add(index, ref layout, index.edition.parts.toSlice())
        addCaptionTracks(ref layout, origin, index.edition.parts.toSlice(), ref joined.subtitles)
        var tracks = try joined.openSounds(index, ref layout)
        publishFullSound(index, ref tracks, ref joined.subtitles, ref joined.pictures)
    }

    // The scan stops early when the pictures turn out to hold no captions.
    if not (catch layout.walkLists(bytes, ref index.cancel, ref index.soundPause) orelse true)
    {
        return
    }

    if layout.lateChapters.id or layout.lateAttachments.id
    {
        index.lateContainer = layout.describeContainer(bytes)
        index.lateContainer.shiftChapters(cast(f64, origin) / 1_000_000_000.0)
        if not index.edition.isEmpty()
        {
            // The chapters were not the late list, and they stay on the timeline of the edition.
            discard Edition.create(ref index.lateContainer.chapters, layout.mediaEnd(origin))
        }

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
        streamSampleCount:           u64     // Pictures that the window shows.
        streamPacketCount:           u64     // Samples it holds: two of them can make a picture.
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
        sawVideoSync:                bool        // A sample the container marks as a clean decode point was seen.
        syncScanAt:                  u64         // How far the search for one has read.
        keyWindow:                   bool        // The window holds a key picture read alone, which the next frame seek replaces.
        edition:                     Edition     // Order of play when it is not that of the media. The other fields are about the media.
        storedOrder:                 bool        // The media is wanted as stored, whatever its chapters say.
        requestedRank:               u64         // Picture of the edition a seek is for.
        pictureOnly:                 bool        // The reader exposes no sound or subtitle track, so none is indexed.
        variableVideoTiming:         bool        // Indexed picture ranks cannot be estimated from one frame rate.
        codesFields:                 bool        // A picture can be stored as two blocks.
        countsPictures:              bool        // Packets without a picture make ranks countable from the first cluster alone.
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
        .info.color = video.color
        if .fileIndex and video.needsInlineSetup() and video.setup.isEmpty()
        {
            // A track that carries its layer in the stream needs one sample read before it can
            // answer anything about itself.
            discard try layout.indexUntil(.fileIndex.region.bytes(), 1)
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
        else if video.pictureKind() == PictureKind.Vc1
        {
            var probe: Vc1.PictureDecoder
            probe.containerWidth  = video.width
            probe.containerHeight = video.height
            try probe.configure(video.videoConfiguration())
            let shape = probe.layout()
            .info.codecName = probe.codecName()
            .info.width     = shape.width
            .info.height    = shape.height
            aspectWidth     = shape.sampleAspectWidth
            aspectHeight    = shape.sampleAspectHeight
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
            for ref sequence in probe.decoders[0].sps where sequence.valid and sequence.fieldSequence
            {
                .codesFields = true
                .info.height *= 2
                break
            }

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

        try .configureMetadata(layout)
        try .video.open(video.pictureKind(), video.videoConfiguration(), video.videoSamples.toSlice(), video.headerStrip.toSlice(), video.width, video.height, video.attachedUndisplayed(), video.color)
        .streamOpen = true
        .countPictures(video, true)
        .info.frameCount        = .streamSampleCount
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

    // Returns whether no sample is left to index.
    mtd const isWholeIndex()->bool => .fileIndex and .fileIndex.progressive and .fileIndex.progressive.indexComplete

    // Pairs the fields of the window, and counts the pictures it shows. While it goes on, the frame of a
    // field whose other one is still to come is not one of them.
    mtd countPictures(track: *const Track, isComplete: bool)
    {
        .streamPacketCount = track.videoSamples.count
        .streamSampleCount = .streamPacketCount
        if track.isHevcVideo() and not track.structures.isEmpty()
        {
            .video.hevc.setStructures(track.structures.toSlice())
            .streamSampleCount = .video.hevc.shownCount()
            if not isComplete and .streamSampleCount > 1 and .video.hevc.endsWithField()
            {
                .streamSampleCount -= 1
            }
        }
    }

    // Returns the sample to index for the picture of local rank `rank` to be there.
    mtd const sampleOfPicture(track: *const Track, rank: u64)->u64 => track.structures.isEmpty() ? rank : rank * 2 + 1

    mtd appendAvailableFrames(track: *const Track) fail
    {
        let samples = track.videoSamples.toSlice()
        if samples.count <= .streamPacketCount
        {
            // The end of the file ends the last frame.
            .countPictures(track, .isWholeIndex())
            return
        }

        let added       = samples[.streamPacketCount until samples.count]
        let undisplayed = track.attachedUndisplayed()
        let references  = undisplayed[.streamUndisplayedCount until undisplayed.count]
        if not .streamOpen
        {
            try .video.open(track.pictureKind(), track.videoConfiguration(), added, track.headerStrip.toSlice(), track.width, track.height, references, track.color)
            .streamOpen         = true
            .presentationOrigin = .video.presentationTimeAtRank(0)
        }
        else
        {
            try .video.appendFrames(added, references)
        }

        .countPictures(track, .isWholeIndex())
        .streamUndisplayedCount = undisplayed.count
        .noteUndisplayedPackets()
    }

    mtd replaceAvailableFrames(track: *const Track) fail
    {
        let samples     = track.videoSamples.toSlice()
        let undisplayed = track.attachedUndisplayed()
        if not .streamOpen
        {
            try .video.open(track.pictureKind(), track.videoConfiguration(), samples, track.headerStrip.toSlice(), track.width, track.height, undisplayed, track.color)
            .streamOpen = true
        }
        else
        {
            try .video.replaceFrames(samples, undisplayed)
        }

        .countPictures(track, .isWholeIndex())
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

        // Only the scan can tell whether the pictures hold captions, or chapters follow the media unannounced.
        let layout = unwrap fileIndex.progressive
        layout.startCaptions()
        let needsScan = layout.hasTimedTracks() or .container.chapters.isEmpty()
        layout.captions.isOver = true
        if not needsScan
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

        // A container whose sound this module cannot read has no window to build; asking for one
        // walked the whole file looking for packets that were never going to appear.
        if target >= 0 and
           not .pictureOnly and
           layout.hasTimedTracks()
        {
            // The sound of an edition goes on where its pictures jump to another part.
            let soundTarget = cast(u64, Math.max(.edition.isEmpty() ? target : .targetTimestamp(.requestedRank), 0))
            if .edition.isEmpty() or not .hasSoundAt(soundTarget)
            {
                .soundWindowAttempt = 0
                selectSoundWindow(fileIndex, soundTarget)
                discard catch buildSoundWindow(fileIndex, soundTarget)
            }
        }

        if .variableVideoTiming or .countsPictures
        {
            // Cues give timestamps and byte offsets. Undisplayed packets leave gaps between
            // them, so a presentation rank then requires counting from the first cluster.
            try layout.resetMediaAt(layout.segment.data)
            if not (try layout.indexWindow(bytes, .sampleOfPicture(ref layout.tracks[layout.selectedVideo], index), ref fileIndex.cancel))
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
        for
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

    // Whether the sound published last covers a time of the edition, or is about to.
    mtd hasSoundAt(timestampNanoseconds: u64)->bool
    {
        let fileIndex = unwrap .fileIndex
        return Atomic.get(ref fileIndex.soundStage) != 0 or
               (Atomic.get(ref fileIndex.currentSeekSound) != 0 and
                Atomic.get(ref fileIndex.windowTarget) <= timestampNanoseconds and
                cast(s64, timestampNanoseconds) < Atomic.get(ref fileIndex.seekSoundEnd))
    }

    // Returns what opening reports, with the length of the edition.
    mtd presentedInfo()->StreamInfo
    {
        var result = .info
        if not .edition.isEmpty() and result.frameCount
        {
            result.frameCount = .edition.frameCount
        }

        return result
    }

    // Follows the default list of `chapters` when it orders the media, and moves them to its timeline.
    mtd followEdition(layout: *Layout, chapters: *Array!{ChapterInfo}, origin: s64) fail
    {
        if .storedOrder
        {
            return
        }

        .edition = Edition.create(chapters, layout.mediaEnd(origin))
        if .edition.isEmpty()
        {
            return
        }

        // The parts are found by picture ranks. An uneven cadence only gives those once every picture is indexed.
        if not .memoryComplete
        {
            let fileIndex = unwrap .fileIndex
            fileIndex.edition = .edition
            try .ensureFrames(0)
            while (.variableVideoTiming or .countsPictures) and not layout.indexComplete
            {
                if not (try layout.indexWindow(fileIndex.region.bytes(), layout.tracks[layout.selectedVideo].videoSamples.count + 4096, ref fileIndex.cancel))
                {
                    fail BadParameterError{"video reader operation was cancelled"}
                }
            }

            try .appendAvailableFrames(ref layout.tracks[layout.selectedVideo])
            if layout.indexComplete
            {
                .info.frameCount = .streamSampleCount
            }
        }

        var rank: u64
        for ref part in .edition.parts
        {
            part.firstStored = .firstPictureFrom(part.stored)
            part.firstRank   = rank
            rank += Math.max(.firstPictureFrom(part.storedEnd), part.firstStored) - part.firstStored
        }

        .edition.frameCount = rank
        if not rank
        {
            fail InvalidFormatError{"Matroska ordered edition plays no picture"}
        }
    }

    mtd const nominalTimestamp(index: u64)->f64
    {
        let rate = .info.frameRate
        return rate.isValid() ? cast(f64, index) * cast(f64, rate.denominator()) / cast(f64, rate.numerator()) : 0
    }

    // Returns the time of a picture of the media, from its first one.
    mtd storedTimestamp(index: u64)->f64
    {
        if index >= .windowBaseRank and index - .windowBaseRank < .streamSampleCount
        {
            return cast(f64, (.video.presentationTimeAtRank(index - .windowBaseRank) - .presentationOrigin)) / 1_000_000_000.0
        }

        return .nominalTimestamp(index)
    }

    // Returns the stored rank of the first picture shown at `seconds` or later.
    mtd firstPictureFrom(seconds: f64)->u64
    {
        let from = seconds - PartTolerance
        if .windowBaseRank or not .info.frameCount or .streamSampleCount != .info.frameCount
        {
            let rate = .info.frameRate
            return rate.isValid() ? cast(u64, Math.max(Math.ceil(from * cast(f64, rate.numerator()) / cast(f64, rate.denominator())), 0)) : 0
        }

        var low  = 0_u64
        var high = .streamSampleCount
        while low < high
        {
            let middle = low + (high - low) / 2
            if .storedTimestamp(middle) < from
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Finds the media of picture `rank` of the edition, and returns its stored rank.
    //
    // A part can last longer than the pictures of the file do. The last one then stays on screen.
    mtd ensureEditionFrame(rank: u64)->u64 fail
    {
        const MaxStillFrames = 256_u64

        if rank >= .edition.frameCount
        {
            fail BadParameterError{"Matroska frame index exceeds the stream frame count"}
        }

        let part   = ref .edition.parts[.edition.partAtRank(rank)]
        let stored = .edition.storedRank(rank)
        var step   = 1_u64
        var problem: Swag.Error
        catch .ensureFrames(stored) into problem
        while not problem.isEmpty() and
              step <= Math.min(MaxStillFrames, stored - part.firstStored) and
              not (.fileIndex and Atomic.get(ref .fileIndex.cancel))
        {
            var retry: Swag.Error
            catch .ensureFrames(stored - step) into retry
            if retry.isEmpty()
            {
                return Math.min(.windowBaseRank + .streamSampleCount - 1, stored)
            }

            step *= 2
        }

        try problem.raise()
        return stored
    }

    mtd ensureFrames(index: u64) fail
    {
        // A seek that fails leaves a window that has no rank, and the next one replaces it.
        defer #fail { .keyWindow = true }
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
            if not (try layout.indexWindow(bytes, .sampleOfPicture(ref layout.tracks[layout.selectedVideo], localIndex), ref fileIndex.cancel))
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
    return catch trackSupportInPrefix(bytes[until Math.min(bytes.count, 4096)]) { return .Unknown }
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
            .container      = .fileIndex.progressive.describeContainer(.fileIndex.region.bytes())

            // Pictures alone need the chapters only when these order them.
            var origin: s64
            if .container.chapters.count and (not .pictureOnly or .container.chapters[0].isOrdered)
            {
                origin = catch pictureOrigin(.fileIndex) orelse 0
                .container.shiftChapters(cast(f64, origin) / 1_000_000_000.0)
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

            try .followEdition(.fileIndex.progressive, ref .container.chapters, origin)

            // The opening window reads a minute of interleaved clusters and the complete scan reads
            // the whole file. A reader that wants pictures alone needs neither: across a network
            // share, they made one thumbnail of a film read over a hundred megabytes.
            if .pictureOnly
            {
                return .presentedInfo()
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
            return .presentedInfo()
        }

        // A memory source lends its whole stream at once, which is what the layout parses.
        if not source.size()
        {
            fail InvalidFormatError{"Matroska memory source has no bytes"}
        }

        try source.seek(0)
        let bytes = try source.peek(source.size())
        var layout: Layout
        discard try layout.parse(bytes, readsCaptions: not .pictureOnly)
        if layout.audioOnly
        {
            fail UnsupportedFormatError{"Matroska audio without pictures needs a file source"}
        }

        let origin = layout.firstPictureTime()
        .container = layout.describeContainer(bytes)
        .container.shiftChapters(cast(f64, origin) / 1_000_000_000.0)
        try .openMemory(ref layout)
        try .followEdition(ref layout, ref .container.chapters, origin)
        if not .pictureOnly
        {
            let whole = [EditionPart.whole()]
            let parts: [..] const EditionPart = .edition.isEmpty() ? whole : .edition.parts.toSlice()
            try buildSubtitleTracks(bytes, ref layout, origin, parts, ref .memorySubtitleTracks)
            addCaptionTracks(ref layout, origin, parts, ref .memorySubtitleTracks)
            try buildPictureSubtitles("", bytes, ref layout, origin, parts, ref .memoryPictureSubtitles)
        }

        return .presentedInfo()
    }

    mtd impl syncFrameAt(index: u64)->u64
    {
        if .edition.isEmpty()
        {
            return .storedSyncFrameAt(index)
        }

        // Only a clean point that its part plays is one of the edition.
        if index < .edition.frameCount
        {
            for at in .edition.partAtRank(index) until .edition.parts.count
            {
                let part = ref .edition.parts[at]
                let rank = Math.max(index, part.firstRank)
                let end  = .edition.endRank(at)
                if rank < end
                {
                    let sync = .storedSyncFrameAt(part.firstStored + (rank - part.firstRank))
                    if sync >= part.firstStored and sync - part.firstStored < end - part.firstRank
                    {
                        return part.firstRank + (sync - part.firstStored)
                    }
                }
            }
        }

        return .edition.frameCount
    }

    private mtd storedSyncFrameAt(index: u64)->u64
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
                    return .streamSampleCount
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
        var reach     = .streamPacketCount
        for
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
        .requestedRank = index
        var stored = index
        if .edition.isEmpty()
        {
            try .ensureFrames(index)
        }
        else
        {
            stored = try .ensureEditionFrame(index)
        }

        try .ensureDecodablePoint()
        .video.seekTo(stored - .windowBaseRank)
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
        if .edition.isEmpty()
        {
            return try .seekStoredKeyPicture(seconds)
        }

        let part = ref .edition.parts[.edition.partAtTime(seconds)]
        if not (try .seekStoredKeyPicture(Math.clamp(seconds - part.start, 0, part.duration()) + part.stored))
        {
            return false
        }

        // The clean picture before the start of a part belongs to what the edition does not play there.
        let shown = .video.presentationTimeAtRank(.video.syncRankAt(0)) - .presentationOrigin
        return cast(f64, shown) / 1_000_000_000.0 >= part.stored - PartTolerance
    }

    private mtd seekStoredKeyPicture(seconds: f64)->bool fail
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

            if not layout.isCueCluster(bytes, cue.clusterOffset)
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
        for _ in KeyPictureClusters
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

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail
    {
        defer .resumeSoundIndex()
        if .fileIndex
        {
            var media = ByteSource.openMemory(.fileIndex.region.bytes())
            try .video.decodeNextDeep(ref media, target)
            return
        }

        try .video.decodeNextDeep(source, target)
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

internal impl IReplacedTracksDecoder for Decoder
{
    mtd impl releaseReplacedTracks(playing: maybe *const SoundFile)
    {
        .fileIndex?.releaseWindows(playing)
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
        if .edition.isEmpty()
        {
            return .storedTimestamp(index)
        }

        // Past the end, times go on at the nominal rate.
        let rank = Math.min(index, .edition.frameCount - 1)
        let part = ref .edition.parts[.edition.partAtRank(rank)]
        let time = part.start + Math.clamp(.storedTimestamp(.edition.storedRank(rank)) - part.stored, 0, part.duration())
        return time + .nominalTimestamp(index - rank)
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        if .edition.isEmpty()
        {
            return .storedFrameAtTime(seconds)
        }

        if seconds >= .edition.duration
        {
            return .edition.frameCount
        }

        // The picture on screen before a part starts is not in it.
        let at     = .edition.partAtTime(seconds)
        let part   = ref .edition.parts[at]
        let end    = .edition.endRank(at)
        let stored = .storedFrameAtTime(Math.max(seconds - part.start, 0) + part.stored)
        let rank   = part.firstRank + (Math.max(stored, part.firstStored) - part.firstStored)
        return end > part.firstRank ? Math.min(rank, end - 1) : part.firstRank
    }

    private mtd storedFrameAtTime(seconds: f64)->u64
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
    mtd impl frameCount()->u64 => .edition.isEmpty() or not .info.frameCount ? .info.frameCount : .edition.frameCount

    mtd impl frameRate()->FrameRate => .info.frameRate

    mtd impl durationInSeconds()->f64 => .edition.isEmpty() ? .durationSeconds : .edition.duration

    mtd impl isIndexing()->bool => .fileIndex != null and Atomic.get(ref .fileIndex.soundStatus) == SoundIndexRunning

    mtd impl waitForIndex()
    {
        if .fileIndex
        {
            // No decode is in flight on this thread, so nothing needs the scan held back any more.
            .resumeSoundIndex()
            .fileIndex.windowBuild.wait()
            .fileIndex.soundIndex.wait()
        }
    }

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
