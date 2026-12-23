#global private

using Core, Core.Errors, Pixel

func webmTrackPrefix(kind: u8, codec: string, enabled: bool)->Array!{u8}
{
    var bytes: #returntype
    var writer     = ByteStream.openWrite(ref bytes)
    let isVideo    = kind == 1
    let entryBytes = 11 + codec.count + (isVideo ? 8 : 0)

    // EBML header with WebM DocType, then an open-ended Segment and its Tracks element.
    writer.writeBytes([0x1A_u8, 0x45, 0xDF, 0xA3, 0x87, 0x42, 0x82, 0x84])
    writer.writeBytes(cast([..] const u8, "webm"))
    writer.writeBytes([0x18_u8, 0x53, 0x80, 0x67, 0xFF, 0x16, 0x54, 0xAE, 0x6B])
    writer.writeBigEndian(cast(u8, 0x80 | (entryBytes + 2)))
    writer.writeBigEndian(0xAE_u8)
    writer.writeBigEndian(cast(u8, 0x80 | entryBytes))
    writer.writeBytes([0xD7_u8, 0x81, 1, 0x83, 0x81, kind, 0xB9, 0x81, cast(u8, enabled), 0x86])
    writer.writeBigEndian(cast(u8, 0x80 | codec.count))
    writer.writeBytes(cast([..] const u8, codec))
    if isVideo
    {
        // PixelWidth and PixelHeight of one 64 by 48 coded picture.
        writer.writeBytes([0xE0_u8, 0x86, 0xB0, 0x81, 64, 0xBA, 0x81, 48])
    }

    return #move bytes
}

// Signature detection needs a complete supported video track, not just an EBML container.
#test
{
    let vp8 = webmTrackPrefix(1, "V_VP8", true)
    var format: StreamFormat
    Swag.require(Reader.tryDetectFormat(vp8.toSlice(), ref format) and format.matches("clip.webm"))
    Swag.require(not Reader.tryDetectFormat(vp8.toSlice()[until vp8.count - 1]))
    let audio = webmTrackPrefix(2, "A_OPUS", true)
    Swag.require(not Reader.tryDetectFormat(audio.toSlice()))
    let vp9 = webmTrackPrefix(1, "V_VP9", true)
    Swag.require(Reader.tryDetectFormat(vp9.toSlice(), ref format) and format.matches("clip.webm"))
    let unknown = webmTrackPrefix(1, "V_TST", true)
    Swag.require(not Reader.tryDetectFormat(unknown.toSlice()))
    let disabled = webmTrackPrefix(1, "V_VP8", false)
    Swag.require(not Reader.tryDetectFormat(disabled.toSlice()))

    let file = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    Swag.require(file.count > 4096 and Reader.tryDetectFormat(file.toSlice(), ref format))
    Swag.require(format.matches("clip.mkv"))
}

func waitForMatroskaSubtitles(reader: *Reader, count: u32)
{
    var attempts: u32
    while reader.subtitleTrackCount() != count and attempts < 1000
    {
        Threading.Thread.sleep(1_ms)
        attempts += 1
    }

    Swag.require(reader.subtitleTrackCount() == count)
}

// A finite Matroska duration must also fit the nanosecond timeline used for seeking.
#test
{
    var layout: Matroska.Layout
    layout.durationTicks = 1
    expect layout.validateInfoTiming()

    layout.durationTicks = Swag.F64.Max
    requireError(try layout.validateInfoTiming(), InvalidFormatError)
}

// A Cluster signature and timestamp inside a Block payload are not Segment-level cluster offsets.
#test
{
    const EmbeddedClusterOffset = 14_u64
    const Bytes: [22] u8        = [0x1F, 0x43, 0xB6, 0x75, 0x91,
                                   0xE7, 0x81, 0x01,
                                   0xA3, 0x8C,
                                   0x81, 0x00, 0x00, 0x00,
                                   0x1F, 0x43, 0xB6, 0x75, 0x83, 0xE7, 0x81, 0x05]
    let bytes = Swag.makeSlice(ref Bytes[0], Bytes.count)
    var layout: Matroska.Layout
    layout.segment       = {0, 0, Bytes.count, false}
    layout.durationTicks = 6

    let cluster = expect layout.clusterBefore(bytes, 5_000_000)
    Swag.require(cluster == 0)
    Swag.require(not (expect layout.hasTopLevelClusterAt(bytes, EmbeddedClusterOffset)))

    layout.cues.add({5, EmbeddedClusterOffset})
    Swag.require(not (expect layout.hasTopLevelClusterAt(bytes, layout.cues[0].clusterOffset)))
}

// A file key preview verifies cue boundaries through the requested cluster.
#test
{
    const Times        = [449.4, 179.8]
    const PictureTimes = [449_280_000_000_s64, 179_680_000_000]
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-two-aac-10min.mkv").toString())
    var decoder:  Matroska.Decoder
    let pictures: IPictureOnlyDecoder = ref decoder
    let video:    IDecoder            = ref decoder
    let key:      IKeyPictureDecoder  = ref decoder
    let planes:   IPlanarDecoder      = ref decoder
    pictures.skipOtherTracks()
    discard expect video.open(ref source)

    var result: PlanarFrame
    let layout      = unwrap decoder.fileIndex!.progressive
    var verifiedEnd = 0_u64
    for index in Times.count
    {
        Swag.require(expect key.seekKeyPicture(ref source, Times[index]))
        Swag.require(decoder.keyWindow and not decoder.info.frameCount)
        let samples = ref layout.tracks[layout.selectedVideo].videoSamples
        Swag.require(samples.back().presentationTime == PictureTimes[index])
        expect planes.decodeFramePlanes(ref source, ref result)
        Swag.require(result.width == 64 and result.height == 48)
        Swag.require(Hash.Crc32.compute(result.luma.toSlice()) == 0xE0C7B625)
        Swag.require(Hash.Crc32.compute(result.chromaB.toSlice()) == 0x758F5E39)
        Swag.require(Hash.Crc32.compute(result.chromaR.toSlice()) == 0xA2CD73DF)
        if index == 0
        {
            verifiedEnd = layout.clusterScanPosition
            Swag.require(verifiedEnd > layout.segment.data and verifiedEnd < layout.segment.end)
        }
        else
        {
            Swag.require(layout.clusterScanPosition == verifiedEnd)
        }
    }
}

// Opus timestamps advance at its 48 kHz decoded rate even when the track declares another rate.
#test
{
    var track: Matroska.Track
    track.kind            = Audio.Matroska.AudioTrackType
    track.codecId         = "A_OPUS"
    track.sampleRate      = 8_000
    track.audioStart      = 0
    track.audioFrameCount = 48_000
    track.hasAudioStart   = true

    var layout: Matroska.Layout
    layout.tracks.add(#move(track))
    layout.audioTracks.add(0)
    Swag.require(layout.hasAudioThrough(500_000_000))
    Swag.require(not layout.hasAudioThrough(2_000_000_000))
}

// Explicit track display geometry, including an explicit square-pixel size, takes priority over
// the codec's sample aspect ratio.
#test
{
    var track: Matroska.Track
    track.displayUnit   = 0
    track.displayWidth  = 720
    track.displayHeight = 480
    Swag.require(track.hasDisplaySize())
    let explicit = track.displaySize(720, 480)
    Swag.require(explicit.width == 0 and explicit.height == 0)

    let codecRatio = pictureDisplaySize(720, 480, 16, 15)
    Swag.require(codecRatio.width == 768 and codecRatio.height == 480)
    let selected = track.hasDisplaySize() ? explicit : codecRatio
    Swag.require(selected.width == 0 and selected.height == 0)

    track.displayWidth = 640
    let anamorphic = track.displaySize(720, 480)
    Swag.require(anamorphic.width == 720 and anamorphic.height == 540)

    track.displayWidth = Swag.U64.Max
    let unrepresentable = track.displaySize(720, 480)
    Swag.require(unrepresentable.width == 0 and unrepresentable.height == 0)
}

// Video blocks with Xiph, fixed, and EBML lacing expose one timestamped picture per lace. The
// block's random-access flag applies to its first picture; subsequent laces keep dependencies.
// FFmpeg 7.1.5 plane references cover every sample. The fixed-lacing fixture repeats its first
// packet in the second lace, so both expected pictures match; it does not test distinct frame order.
// The fixtures use intra pictures, so this test checks per-lace content and timing, not dependencies.
#test
{
    func comparePlane(fixture, planeName: string, actual, reference: [..] const u8, referenceBase, width, height, stride: u64)
    {
        var total = 0.0_f64
        var count = 0_u64
        var worst = 0_s32
        for y in height
        {
            for x in width
            {
                let got        = cast(s32, actual[y * stride + x])
                let expected   = cast(s32, reference[referenceBase + y * width + x])
                let difference = Math.abs(got - expected)
                total += cast(f64, difference)
                worst = Math.max(worst, difference)
                count += 1
            }
        }

        let mean = total / cast(f64, count)
        if mean > 0.2 or worst > 4
        {
            Swag.print("Matroska lacing ", fixture, " ", planeName, " mean ", mean, " worst ", worst, " over ", count, " samples\n")
        }

        Swag.require(mean <= 0.2)
        Swag.require(worst <= 4)
    }

    const Variants = [{lacing: "xiph", reference: "xiph-ebml"},
                      {lacing: "fixed", reference: "fixed"},
                      {lacing: "ebml", reference: "xiph-ebml"}]
    const Width      = 96_u64
    const Height     = 64_u64
    const ChromaW    = Width / 2
    const ChromaH    = Height / 2
    const LumaSize   = Width * Height
    const ChromaSize = ChromaW * ChromaH
    const FrameSize  = LumaSize + ChromaSize * 2

    for fixture in Variants
    {
        let variant = fixture.lacing
        var reader  = expect Reader.open(videoFixturePath(Format.toString("matroska-video-laced-%.mkv", variant)))
        Swag.require(reader.width() == 96 and reader.height() == 64)
        Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
        Swag.require(Math.isEqualEpsilon(reader.durationInSeconds(), 0.08, 0.0001))

        let reference = expect File.readAllBytes(videoFixturePath(Format.toString("matroska-video-laced-%.yuv", fixture.reference)).toString())
        Swag.require(reference.count == FrameSize * 2)
        var frame: PlanarFrame
        for rank in 2_u64
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            Swag.require(frame.isValid() and frame.width == 96 and frame.height == 64)
            Swag.require(frame.strideLuma == 96 and frame.strideChroma == 48)
            Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 25, 0.000001))

            let frameBase = rank * FrameSize
            comparePlane(variant, "Y", frame.luma.toSlice(), reference.toSlice(), frameBase, Width, Height, cast(u64, frame.strideLuma))
            comparePlane(variant,
                         "Cb",
                         frame.chromaB.toSlice(),
                         reference.toSlice(),
                         frameBase + LumaSize,
                         ChromaW,
                         ChromaH,
                         cast(u64, frame.strideChroma))
            comparePlane(variant,
                         "Cr",
                         frame.chromaR.toSlice(),
                         reference.toSlice(),
                         frameBase + LumaSize + ChromaSize,
                         ChromaW,
                         ChromaH,
                         cast(u64, frame.strideChroma))
        }

        Swag.require(reader.frameCount() == 2)
    }

    var untimed = expect Reader.open(videoFixturePath("matroska-video-laced-no-duration.mkv"))
    requireError(try untimed.decodeFrame(0), UnsupportedFormatError)
}

// Indexed duration and track timing make a file-backed stream seekable before its complete frame
// table exists. The requested frame is indexed on demand without scanning the rest of the file.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    Swag.require(reader.frameCount() == 0 and reader.durationInSeconds() > 0)
    Swag.require(reader.frameAtTime(Swag.F64.Max) == Swag.U64.Max)
    let target = reader.frameAtTime(0.4)
    Swag.require(target == 10)

    var frame: Image
    expect reader.decodeFrameInto(ref frame, target)
    Swag.require(frame.width == 64 and frame.height == 48)
}

// An unknown-size Cluster ends at the next Segment-level element, keeping progressive scans
// bounded to the same cluster window as a file with explicit Cluster sizes.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv").toString())
    const ClusterIdBytes: [4] u8 = [0x1F, 0x43, 0xB6, 0x75]
    let clusterOffset = Slice.findSubslice(bytes.toSlice(), ClusterIdBytes)
    Swag.require(clusterOffset != Swag.U64.Max)

    let sizeOffset = clusterOffset + 4
    let sizeFirst  = bytes[sizeOffset]
    var marker     = 0x80_u8
    var sizeWidth  = 1_u32
    while not (sizeFirst & marker)
    {
        marker    >>= 1
        sizeWidth += 1
    }

    Swag.require(sizeWidth == 2)
    bytes[sizeOffset] = marker | (marker - 1)
    for index in 1 until sizeWidth
    {
        bytes[sizeOffset + index] = 0xFF
    }

    let fileName = videoTempPath("matroska-unknown-cluster", "mkv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = expect Reader.open(fileName)
    Swag.require(reader.frameCount() == 0)
    var frame: Image
    expect reader.decodeFrameInto(ref frame, 0)
    Swag.require(reader.frameCount() == 0)
}

// Matroska retains the AVC access units of the source MP4 byte for byte. Decoding both containers
// at non-sequential positions proves the EBML block index, presentation ordering, and sync seeks
// reach the same pictures without making the codec itself the oracle.
#test
{
    var matroska = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    var mp4      = expect Reader.open(videoFixturePath("ffmpeg-h264-baseline.mp4"))
    var indexed: Image
    expect matroska.decodeFrameInto(ref indexed, 0)
    Swag.require(matroska.streamFormat().matches("clip.mkv"))
    Swag.require(matroska.streamFormat().matches("clip.webm"))
    Swag.require(matroska.width() == 64 and matroska.height() == 48)
    Swag.require(matroska.frameCount() == 0 and matroska.frameRate() == expect FrameRate.create(25, 1))
    Swag.require(matroska.hasPlanarFrames())

    const Frames: [5] u64 = [19, 0, 7, 12, 3]
    var actual, expected: Image
    for index in Frames
    {
        expect matroska.decodeFrameInto(ref actual, index)
        expect mp4.decodeFrameInto(ref expected, index)
        Swag.require(actual.width == expected.width and
                     actual.height == expected.height and
                     actual.pixelFormat == expected.pixelFormat)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        Swag.require(Math.isEqualEpsilon(matroska.frameTimestamp(index), mp4.frameTimestamp(index), 0.000001))
    }

    Swag.require(matroska.frameCount() == 20)
    Swag.require(matroska.frameAtTime(0.3) == 7)
}

// Time lookup follows the indexed presentation timestamps across a variable-rate gap.
#test
{
    var reader = expect Reader.open(videoFixturePath("matroska-vfr.mkv"), pictureOnly: true)
    let last   = expect reader.decodeFrame(4)
    Swag.require(last.isValid() and reader.frameCount() == 5)
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(2), 0.2, 0.000001))
    Swag.require(reader.frameAtTime(0.16) == 1)
}

// Every supported AAC track is exposed independently, with the default track first. The fixture
// deliberately carries the same access units twice so their sparse packet ranges can be compared
// without decoding them or loading the container into memory.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    waitForMatroskaAudio(ref reader, 2)
    let primary   = unwrap reader.audioTrack(0)
    let alternate = unwrap reader.audioTrack(1)
    Swag.require(primary.sampleEncoding() == .AacLc and alternate.sampleEncoding() == .AacLc)
    Swag.require(primary.displayName() == "Primary" and alternate.displayName() == "Alternate")
    Swag.require(primary.language() == "und" and alternate.language() == "und")
    Swag.require(primary.sampleRateHz() == 44_100 and alternate.sampleRateHz() == 44_100)
    Swag.require(primary.numChannels() == 2 and alternate.numChannels() == 2)
    Swag.require(primary.packetCount() != 0 and primary.packetCount() == alternate.packetCount())
    Swag.require(not primary.isDataPreloaded() and not alternate.isDataPreloaded())
    let primaryBytes   = expect primary.readPayload(0, primary.payloadSize())
    let alternateBytes = expect alternate.readPayload(0, alternate.payloadSize())
    Swag.require(Slice.equals(primaryBytes.toSlice(), alternateBytes.toSlice()))
}

// Text subtitle blocks retain their language, display name, cue duration, and overlapping
// presentation semantics when exposed through the format-independent reader capability.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-subtitle.mkv"))
    waitForMatroskaSubtitles(ref reader, 1)
    let track = unwrap reader.subtitleTrack(0)
    Swag.require(track.name == "French" and track.language == "fra" and track.format == .MatroskaText)
    Swag.require(track.cues.count == 3)
    Swag.require(track.presentationAt(0.75).text == "First caption.")
    Swag.require(track.presentationAt(1.75).text == "First caption.\nOverlapping caption.")
    Swag.require(track.presentationAt(62.5).text == "Last line.")
}

// WebVTT cues are the same from WebM, which stores their name and settings in front of the text, and
// from Matroska, which stores them beside it.
#test
{
    for name in ["ffmpeg-vp8-webvtt.webm", "generated-vp8-webvtt.mkv"]
    {
        var reader = expect Reader.open(videoFixturePath(name))
        waitForMatroskaSubtitles(ref reader, 1)
        let track = unwrap reader.subtitleTrack(0)
        Swag.require(track.sourceFormat() == .WebVtt and track.cueCount() == 3, name)
        Swag.require(track.cueContent(0) == "Hello & you" and track.cueVoice(0, 0) == "Ann", name)
        Swag.require(track.cueIdentifier(0) == "intro", name)
        Swag.require(track.cueTimingSettings(0) == "line:10% align:start", name)
        Swag.require(track.cueContent(1) == "Second" and not track.cueIdentifier(1).count, name)
        Swag.require(track.cueContent(2) == "Last line\nof two" and track.cueIdentifier(2) == "third", name)
        Swag.require(Math.abs(track.cueStartTime(0) - 0.2) < 1e-6 and Math.abs(track.cueEndTime(0) - 0.8) < 1e-6, name)
        Swag.require(track.presentationAt(1.45).text == "Second\nLast line\nof two", name)
    }
}

// Matroska maps every native multichannel packet codec to std/audio without copying payloads.
// The packet duration comes from the codec framing: AAC has 1,024 samples, both Dolby fixtures
// carry six-block sync frames with 1,536, and a FLAC frame states its own block size, 4,608 here.
#test
{
    const Files:        [4] string = ["ffmpeg-h264-aac-5.1.mkv", "ffmpeg-h264-ac3-5.1.mkv", "ffmpeg-h264-eac3-5.1.mkv", "ffmpeg-h264-flac-5.1.mkv"]
    const Encodings:    [4] Audio.SoundFileEncoding = [.AacLc, .Ac3, .Eac3, .Flac]
    const PacketFrames: [4] u32    = [1024, 1536, 1536, 4608]
    for fileIndex in Files.count
    {
        var reader = expect Reader.open(videoFixturePath(Files[fileIndex]))
        waitForMatroskaAudio(ref reader, 1)
        Swag.require(reader.audioTrackCount() == 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleEncoding() == Encodings[fileIndex])
        Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 6)
        Swag.require(sound.speakerChannelMask() == 0x3F and not sound.isDataPreloaded())
        Swag.require((expect sound.packet(0)).sampleFrameCount == PacketFrames[fileIndex])
    }
}

// CodecDelay belongs to the decoded timeline, not to the audible one. Matroska converts its
// nanoseconds to sample frames and leaves the compressed packet index unchanged.
#test
{
    var plain   = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    var delayed = expect Reader.open(videoFixturePath("mkv-aac-codec-delay.mkv"))
    waitForMatroskaAudio(ref plain, 2)
    waitForMatroskaAudio(ref delayed, 2)
    let plainSound   = unwrap plain.audioTrack(0)
    let delayedSound = unwrap delayed.audioTrack(0)
    Swag.require(delayedSound.packetCount() == plainSound.packetCount())
    Swag.require(delayedSound.sampleFrameCount() + 1024 == plainSound.sampleFrameCount())
}

// A negative audio origin is trimmed at timeline zero after codec delay is removed.
#test
{
    var reader = expect Reader.open(videoFixturePath("mkv-audio-negative-start.mkv"))
    waitForMatroskaAudio(ref reader, 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.timelineStartSeconds() == 0)
    Swag.require(sound.sampleRateHz() == 48_000)
    Swag.require(sound.sampleFrameCount() == 19_512)
}

// A long container catches cue-offset, timestamp accumulation, and distant-seek defects that the
// compact fixture cannot reach. Its pictures repeat the short source stream, so a seek near ten
// minutes can still be checked pixel for pixel without storing another reference image.
#test
{
    var longStream = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac-10min.mkv"))
    var reference  = expect Reader.open(videoFixturePath("ffmpeg-h264-baseline.mp4"))

    // Before any media window exists, resynchronization still resolves through the container's
    // cues. Returning the requested non-sync frame here makes a slow player decode the whole GOP
    // under its loading overlay instead of jumping to one independently decodable picture.
    Swag.require(longStream.syncFrameAt(1) == 12)
    Swag.require(longStream.syncFrameAt(20) == 20)
    Swag.require(longStream.syncFrameAt(21) == 32)
    Swag.require(longStream.syncFrameAt(12_007) == 12_012)
    Swag.require(longStream.syncFrameAt(14_999) == 15_000)

    var indexed: Image
    expect longStream.decodeFrameInto(ref indexed, 12_007)
    Swag.require(longStream.frameCount() == 0)
    Swag.require(Math.isEqualEpsilon(longStream.durationInSeconds(), 600.0, 0.001))
    let seekSound = unwrap longStream.audioTrack(0)
    Swag.require(seekSound.timelineStartSeconds() == 0 or seekSound.timelineStartSeconds() < 480.28)
    Swag.require(480.28 - seekSound.timelineStartSeconds() < seekSound.durationInSeconds())

    // The frame immediately after a distant seek also proves that seek-only decode bounding is
    // removed as soon as the requested picture has been returned.
    const Frames: [5] u64 = [14_999, 12_007, 12_008, 7_500, 20]
    var actual, expected: Image
    for index in Frames
    {
        expect longStream.decodeFrameInto(ref actual, index)
        expect reference.decodeFrameInto(ref expected, index % reference.frameCount())
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        Swag.require(Math.isEqualEpsilon(longStream.frameTimestamp(index), cast(f64, index) / 25.0, 0.000001))
    }

    Swag.require(longStream.frameAtTime(599.96) == 14_999)
}

// The complete audio-only pass must not require picture samples after disabling picture indexing.
// The opening cluster is playable immediately; the background pass then replaces it with the
// complete ten-minute packet table instead of failing at the end of the segment.
//
// The fixture's sound stops for 0.38 s every 0.8 s. Only the silence filling those gaps keeps
// the table on the film's timeline: played back to back, its packets end at 331 s.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac-10min.mkv"))
    waitForMatroskaAudio(ref reader, 2)
    Swag.require(reader.audioTrack(0) != null)

    var attempts: u32
    var hasCompleteAudio = false
    while not hasCompleteAudio and attempts < 5000
    {
        let audioTrack = reader.audioTrack(0)
        if audioTrack
        {
            hasCompleteAudio = audioTrack.durationInSeconds() >= 590
        }

        Threading.Thread.sleep(1_ms)
        attempts += 1
    }

    Swag.require(hasCompleteAudio)
    Swag.require(Math.isEqualEpsilon(reader.audioTrack(0)!.durationInSeconds(), 599.641, 0.05))
}

// Memory-backed Matroska uses the borrowed bytes for video and does not manufacture file cursors
// for its sound tracks.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv").toString())
    var reader = expect Reader.openMemory("clip.mkv", bytes.toSlice())
    Swag.require(reader.frameCount() == 20 and reader.audioTrackCount() == 0)
    let frame = expect reader.decodeFrame(10)
    Swag.require(frame.width == 64 and frame.height == 48)
}

// A reader opened for its pictures alone reaches distant pictures through the cues without
// starting the sound scan or building a single sound window, and reports no sound or subtitle
// track whether it reads a file or memory.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-two-aac-10min.mkv").toString())
    var decoder:  Matroska.Decoder
    let pictures: IPictureOnlyDecoder = ref decoder
    let idecoder: IDecoder = ref decoder
    pictures.skipOtherTracks()
    discard expect idecoder.open(ref source)

    var reference = expect Reader.open(videoFixturePath("ffmpeg-h264-baseline.mp4"))
    const Frames: [3] u64 = [12_007, 7_500, 20]
    var actual, expected: Image
    for index in Frames
    {
        expect idecoder.seekFrame(ref source, index)
        expect idecoder.decodeFrame(ref source, ref actual)
        expect reference.decodeFrameInto(ref expected, index % reference.frameCount())
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
    }

    let fileIndex = unwrap decoder.fileIndex
    Swag.require(not fileIndex.soundWorker.isStarted() and not fileIndex.windowWorker.isStarted())
    Swag.require(fileIndex.seekSounds.isEmpty())

    var file = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac-10min.mkv"), pictureOnly: true)
    Swag.require(file.audioTrackCount() == 0 and file.subtitleTrackCount() == 0)

    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-subtitle.mkv").toString())
    var memory = expect Reader.openMemory("clip.mkv", bytes.toSlice(), pictureOnly: true)
    Swag.require(memory.subtitleTrackCount() == 0 and memory.decoder != null)
}

// Both container extensions select the EBML reader, which still checks the file format.
#test
{
    Swag.require(Reader.canOpen("clip.mkv"))
    Swag.require(Reader.canOpen("clip.webm"))

    const Truncated: [5] u8 = [0x1A, 0x45, 0xDF, 0xA3, 0x80]
    for path in ["broken.mkv", "broken.webm"]
    {
        requireError(try Reader.openMemory(path, Truncated), InvalidFormatError)
    }
}

// An unsupported picture codec is rejected as soon as the track metadata names it. The damaged
// first cluster proves opening never reaches media data after that answer is already known.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv").toString())

    const AvcId     = "V_MPEG4/ISO/AVC"
    const UnknownId = "V_MPEG4/ISO/XYZ"
    #assert(AvcId.count == UnknownId.count)
    let codecOffset = Utf8.indexOf(bytes.toSlice(), AvcId)
    Swag.require(codecOffset != Swag.U64.Max)
    Memory.copy(bytes.storage() + codecOffset, UnknownId.buffer, UnknownId.count)

    const ClusterId: [4] u8 = [0x1F, 0x43, 0xB6, 0x75]
    let clusterOffset = Slice.findSubslice(bytes.toSlice(), ClusterId)
    Swag.require(clusterOffset != Swag.U64.Max)
    bytes[clusterOffset] = 0

    requireError(try Reader.openMemory("unsupported.mkv", bytes.toSlice()), UnsupportedFormatError)
}

// A file-backed reader returns after metadata even when the first media cluster is malformed.
// The deferred decoder is the operation that reaches the cluster and reports its error.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv").toString())
    const ClusterId: [4] u8 = [0x1F, 0x43, 0xB6, 0x75]
    let clusterOffset = Slice.findSubslice(bytes.toSlice(), ClusterId)
    Swag.require(clusterOffset != Swag.U64.Max)
    bytes[clusterOffset] = 0

    let fileName = videoTempPath("matroska-deferred-index", "mkv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = expect Reader.open(fileName)
    Swag.require(reader.frameCount() == 0)
    requireError(try reader.decodeFrame(0), InvalidFormatError)
}

// Cancellation can come from a viewer thread while a file-backed reader is about to build its
// block index. The pending decode fails promptly and the reader remains safe to close.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    reader.requestCancel()
    requireError(try reader.decodeFrame(0), BadParameterError)
}

// A string element states its length, and a writer that reserved room for a longer value fills the
// rest with zeros. Those zeros are padding, not content: a codec identifier written that way names
// the same codec, and a reader that keeps them matches nothing.
#test
{
    let padded: [8] u8 = ['V', '_', 'X', 0, 0, 0, 0, 0]
    var cursor         = Matroska.Cursor.open(padded[0 until 8])
    let value          = expect cursor.readString({0, 0, 8, false})
    Swag.require(value.toString() == "V_X")
    Swag.require((value.toString()).count == 3)
}

// A value that fills its element is kept whole.
#test
{
    let exact: [3] u8 = ['V', '_', 'X']
    var cursor        = Matroska.Cursor.open(exact[0 until 3])
    let value         = expect cursor.readString({0, 0, 3, false})
    Swag.require(value.toString() == "V_X")
}

// A write that stopped part way leaves reserved space behind, filled with nothing. The first byte
// of an element identifier always carries a marker bit, so a run of zeros is where the elements
// stop: what was written is still there and still plays, and the cue table that was never written
// only costs the seeking it would have made cheaper.
#test
{
    var reader = expect Reader.open(videoFixturePath("edited-truncated-tail.mkv"))
    Swag.require(reader.width() == 64 and reader.height() == 48)

    var whole = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    var cut:    Image
    var entire: Image
    for index in 12_u64
    {
        expect reader.decodeFrameInto(ref cut, index)
        expect whole.decodeFrameInto(ref entire, index)
        Swag.require(cut.width == entire.width and cut.height == entire.height)
        Swag.require(Memory.compare(cut.pixels.storage(), entire.pixels.storage(), cut.pixels.count) == 0)
    }
}

// A file whose cue table is missing still seeks without reading the film up to the target: the next
// cluster is found from an offset estimated from the duration, and indexing walks forward from it,
// so the picture is the one the cue table leads to. Nothing about a missing table says that no clean
// point remains, which is what the file used to answer.
#test
{
    let source = videoFixturePath("ffmpeg-h264-two-aac-10min.mkv")
    var bytes  = expect File.readAllBytes(source)
    var cues   = bytes.count - 4
    while cues and
          not (bytes[cues] == 0x1C and
               bytes[cues + 1] == 0x53 and
               bytes[cues + 2] == 0xBB and
               bytes[cues + 3] == 0x6B)
    {
        cues -= 1
    }

    Swag.require(cues != 0)
    Memory.set(ref bytes[cues], 0, 4)
    let path = videoTempPath("cueless", "mkv")
    defer catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var indexed = expect Reader.open(source, pictureOnly: true)
    var cueless = expect Reader.open(path, pictureOnly: true)
    for fraction in [0.8, 0.5]
    {
        let target = cueless.frameAtTime(cueless.durationInSeconds() * fraction)
        Swag.require(cueless.syncFrameAt(target) == target)
        let frame    = indexed.syncFrameAt(target)
        let expected = expect indexed.decodeFrame(frame)
        let actual   = expect cueless.decodeFrame(frame)
        Swag.require(actual.width == expected.width and actual.height == expected.height)
        Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.pixels.count) == 0)
    }
}

// A key picture is the clean point at or before a time, read and decoded alone: it is the picture a
// frame seek to that point decodes, without the frames between it and the time or after it. A file
// whose cue table is missing finds its cluster from an estimated offset and still answers one.
#test
{
    let source = videoFixturePath("ffmpeg-h264-two-aac-10min.mkv")
    var keyed  = expect Reader.open(source, pictureOnly: true)
    var frames = expect Reader.open(source, pictureOnly: true)
    for fraction in [0.3, 0.75]
    {
        let seconds = keyed.durationInSeconds() * fraction
        let key     = expect keyed.decodeKeyPicture(seconds)

        // The cue before the time is within ten seconds of it; walking the frames there forward
        // meets the same picture, decoded the ordinary way.
        let last  = frames.frameAtTime(seconds)
        var frame = last >= 250 ? last - 250 : 0
        var found = false
        while frame <= last and not found
        {
            let image = expect frames.decodeFrame(frame)
            found = image.width == key.width and
                    image.height == key.height and
                    Memory.compare(key.pixels.storage(), image.pixels.storage(), key.pixels.count) == 0
            frame += 1
        }

        Swag.require(found)
    }

    // A frame seek after a key picture rebuilds its own window.
    let after = expect keyed.decodeFrame(10)
    let first = expect frames.decodeFrame(10)
    Swag.require(Memory.compare(after.pixels.storage(), first.pixels.storage(), after.pixels.count) == 0)

    var bytes = expect File.readAllBytes(source)
    var cues  = bytes.count - 4
    while cues and
          not (bytes[cues] == 0x1C and
               bytes[cues + 1] == 0x53 and
               bytes[cues + 2] == 0xBB and
               bytes[cues + 3] == 0x6B)
    {
        cues -= 1
    }

    Memory.set(ref bytes[cues], 0, 4)
    let path = videoTempPath("cueless-key", "mkv")
    defer catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var cueless = expect Reader.open(path, pictureOnly: true)
    let picture = expect cueless.decodeKeyPicture(cueless.durationInSeconds() * 0.5)
    Swag.require(picture.width == keyed.width() and picture.height == keyed.height())
    let lateKey = expect cueless.decodeKeyPicture(Swag.F64.Max)
    Swag.require(lateKey.width == keyed.width() and lateKey.height == keyed.height())
    var atEnd  = expect Reader.open(path, pictureOnly: true)
    let endKey = expect atEnd.decodeKeyPicture(atEnd.durationInSeconds() + 1)
    Swag.require(Memory.compare(lateKey.pixels.storage(), endKey.pixels.storage(), lateKey.pixels.count) == 0)
}

// A writer that knows every frame of a track begins with the same bytes may state them once and
// store the frames without them, which is what mkvmerge does by default to several codecs. The
// frames are the same frames, so what comes out of them is the same pictures.
#test
{
    var stripped = expect Reader.open(videoFixturePath("edited-header-stripped.mkv"))
    var whole    = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    Swag.require(stripped.width() == whole.width() and stripped.height() == whole.height())

    var cut:    Image
    var entire: Image
    for index in 12_u64
    {
        expect stripped.decodeFrameInto(ref cut, index)
        expect whole.decodeFrameInto(ref entire, index)
        Swag.require(Memory.compare(cut.pixels.storage(), entire.pixels.storage(), cut.pixels.count) == 0)
    }
}

// A track that states no display size is shown at the size it stores.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-two-aac.mkv").toString())
    Swag.require(reader.displayWidth() == reader.width())
    Swag.require(reader.displayHeight() == reader.height())
    reader.close()
}

// Vorbis and Opus packets do not state their duration: Matroska measures them, Vorbis from the
// block size each mode selects against the previous packet's, Opus from its table of contents,
// and trims the discard padding of the final block. The tracks then decode to the samples the
// same streams give in their native Ogg files, Opus at its 48 kHz output rate with the codec
// delay removed. The pictures beside the Vorbis track start at 23 milliseconds, and its sound with them.
#test
{
    const Files:     [2] string = ["ffmpeg-h264-opus.mkv", "ffmpeg-h264-vorbis.mkv"]
    const Pcm:       [2] string = ["opus-stereo-48000.pcm", "vorbis-stereo-44100.pcm"]
    const Encodings: [2] Audio.SoundFileEncoding = [.Opus, .Vorbis]
    const Rates:     [2] u32    = [48_000, 44_100]
    const Unheard:   [2] u64    = [0, 1_015]     // Sample frames from before the first picture.
    for fileIndex in Files.count
    {
        var reader = expect Reader.open(videoFixturePath(Files[fileIndex]))
        waitForMatroskaAudio(ref reader, 1)
        Swag.require(reader.audioTrackCount() == 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleEncoding() == Encodings[fileIndex])
        Swag.require(sound.sampleRateHz() == Rates[fileIndex] and sound.numChannels() == 2)
        Swag.require(not sound.isDataPreloaded() and sound.packetCount() > 40)

        var decoded: Array!{s16}
        expect sound.decodePcm16(func|decoded = ref decoded|(samples: [..] const s16)->bool
        {
            decoded.add(samples)
            return true
        })

        let wanted   = expect File.readAllBytes(videoFixturePath(Pcm[fileIndex]))
        let unheard  = Unheard[fileIndex] * 2
        let heard    = wanted.count / #sizeof(s16) - unheard
        let wantedAt = cast([*] const s16, wanted.storage()) + unheard
        let compared = Math.min(decoded.count, heard)
        Swag.require(decoded.count == sound.sampleFrameCount() * 2)
        Swag.require(compared + unheard >= 44_000 * 2 and decoded.count <= heard + 2 * 1_024)

        // The references are libopus's and libvorbis's; this module's decoders sit within one
        // least significant bit of them, as the audio module's own tests establish.
        for index in compared
        {
            Swag.require(Math.abs(cast(s32, decoded[index]) - cast(s32, wantedAt[index])) <= 1)
        }
    }
}

// A Matroska file with sound and no picture track opens with its sound track and no pictures.
#test
{
    var reader = expect Reader.open(videoFixturePath("audio-only-flac.mka"))
    Swag.require(reader.streamFormat().matches("clip.mka"))
    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.numChannels() == 2 and sound.sampleRateHz() == 44100 and sound.sampleFrameCount() > 20000)
    Swag.require(reader.streamInfo().unavailablePictureCodec.isEmpty())

    // Pictures alone cannot be read from it.
    requireError(try Reader.open(videoFixturePath("audio-only-flac.mka"), pictureOnly: true))
}

// Unsupported pictures leave the container's Opus tracks readable at their original indices.
#test
{
    for fileName, index in ["unsupported-opus-audio-fallback.webm", "unsupported-opus-late-tracks.webm"]
    {
        let path     = videoFixturePath(fileName)
        let bytes    = expect File.readAllBytes(path)
        let expected = index ? Matroska.TrackSupport.Unknown : Matroska.TrackSupport.Sound
        Swag.require(Matroska.probeTrackSupport(bytes.toSlice()) == expected)
        Swag.require((expect Matroska.readTrackSupport(path)) == .Sound)

        var reader = expect Reader.open(path)
        Swag.require(reader.width() == 0 and reader.height() == 0 and reader.frameCount() == 0)
        Swag.require(reader.streamInfo().unavailablePictureCodec == "V_TST")
        Swag.require(reader.audioTrackCount() == 2)
        for language, track in ["eng", "fra"]
        {
            let sound = unwrap reader.audioTrack(cast(u32, track))
            Swag.require(sound.language() == language and
                         sound.sampleRateHz() == 48000 and
                         sound.numChannels() == 1)
            Swag.require(sound.sampleFrameCount() > 16000)
            var signal = false
            expect sound.decodePcm16(0, 960, func|ref signal|(samples: [..] const s16)->bool
            {
                for sample in samples where sample != 0
                {
                    signal = true
                    break
                }

                return true
            })
            Swag.require(signal)
        }

        var error: Swag.Error
        discard catch Reader.open(path, pictureOnly: true) into error
        Swag.require(error.value() is UnsupportedFormatError and Utf8.contains(Errors.message(error.value()), "V_TST"))
    }
}

// A film describes its pictures the same way from memory as from its file.
#test
{
    for name in [
        "ffmpeg-h264-open-gop.mkv",
        "jvt-fields-hcaff1-hhi-twice.mkv",
        "ffmpeg-hevc-main.mkv",
        "ffmpeg-mpeg2.mkv",
        "ffmpeg-mpeg4-bvop.mkv",
        "ffmpeg-prores-422.mkv",
        "rv40-ipb.mkv",
        "generated-vc1-simple.mkv",
        "generated-vc1-groups.mkv",
        "av1-aom-sizeup.mkv",
        "vp8-inter.webm",
        "vp9-inter.webm"]
    {
        let path   = videoFixturePath(name)
        let bytes  = expect File.readAllBytes(path)
        let file   = expect Reader.open(path)
        let memory = expect Reader.openMemory(name, bytes.toSlice())
        let stored = file.streamInfo()
        let lent   = memory.streamInfo()
        Swag.require(stored.codecName.count and lent.codecName == stored.codecName, name)
        Swag.require(memory.width() > 0 and memory.width() == file.width() and memory.height() == file.height(), name)
        Swag.require(memory.displayWidth() == file.displayWidth() and memory.displayHeight() == file.displayHeight(), name)
        Swag.require(memory.frameCount() != 0, name)
    }
}
