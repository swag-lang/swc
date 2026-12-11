#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors, Pixel

// Returns the first byte of `tag`, or the byte count when it is absent.
func mp4FindTag(bytes: [..] const u8, tag: string)->u64
{
    if tag.count > bytes.count
    {
        return bytes.count
    }

    for offset in bytes.count - tag.count + 1
    {
        var matches = true
        for index in tag.count where bytes[offset + index] != tag[index]
        {
            matches = false
            break
        }

        if matches
        {
            return offset
        }
    }

    return bytes.count
}

// Returns a big-endian 32-bit value from an independently inspected container.
func mp4ReadU32(bytes: [..] const u8, offset: u64)->u32 => (cast(u32, bytes[offset]) << 24) |
                                                           (cast(u32, bytes[offset + 1]) << 16) |
                                                           (cast(u32, bytes[offset + 2]) << 8) |
                                                           cast(u32, bytes[offset + 3])

// Returns a big-endian 64-bit value from an independently inspected container.
func mp4ReadU64(bytes: [..] const u8, offset: u64)->u64 => (cast(u64, mp4ReadU32(bytes, offset)) << 32) | cast(u64, mp4ReadU32(bytes, offset + 4))

func mp4AssertUnsignedCompositionOffset(rawOffset: u32) fail
{
    var bytes: [16] u8 = [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0]
    bytes[12] = cast(u8, (rawOffset >> 24) & 0xFF)
    bytes[13] = cast(u8, (rawOffset >> 16) & 0xFF)
    bytes[14] = cast(u8, (rawOffset >> 8) & 0xFF)
    bytes[15] = cast(u8, rawOffset & 0xFF)

    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track: Mp4.Track
    track.times.add({1, 1})
    track.sizes.add(1)
    try track.parseCompositionOffsets(ref source, bytes.count)
    let times = try track.sampleTimes()
    Swag.require(times.count == 1 and times[0] == cast(s64, rawOffset))
}

func mp4AssertSignedCompositionOffset(rawOffset: u32, expected: s64) fail
{
    var bytes: [16] u8 = [1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0]
    bytes[12] = cast(u8, (rawOffset >> 24) & 0xFF)
    bytes[13] = cast(u8, (rawOffset >> 16) & 0xFF)
    bytes[14] = cast(u8, (rawOffset >> 8) & 0xFF)
    bytes[15] = cast(u8, rawOffset & 0xFF)

    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track: Mp4.Track
    track.times.add({1, 1})
    track.sizes.add(1)
    try track.parseCompositionOffsets(ref source, bytes.count)
    let times = try track.sampleTimes()
    Swag.require(times.count == 1 and times[0] == expected)
}

func mp4AssertCompositionCountRejected(compositionSamples: u32) fail
{
    var track: Mp4.Track
    track.times.add({2, 100})
    track.sizes.add(1)
    track.sizes.add(1)
    track.ctsEntries.add({compositionSamples, 0})

    var rejected: Swag.Error
    discard catch track.sampleTimes() into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// Sync samples are one-based and must describe a strict, in-range sequence.
#test
{
    const DescendingSamples: [16] u8 = [0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 1]
    var bytes  = DescendingSamples
    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track:    Mp4.Track
    var rejected: Swag.Error
    discard catch track.parseSyncSamples(ref source, bytes.count) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    var rangeBytes: [12] u8 = [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 3]
    source = ByteSource.openMemory(Swag.makeSlice(ref rangeBytes[0], rangeBytes.count))
    var boundedTrack: Mp4.Track
    boundedTrack.sizes.add(1)
    boundedTrack.sizes.add(1)
    expect boundedTrack.parseSyncSamples(ref source, rangeBytes.count)
    discard catch boundedTrack.buildFrames(2) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// Pixel aspect ratio is stored beside the codec configuration in a visual sample entry.
#test
{
    var bytes: [94] u8
    bytes[78] = 0
    bytes[79] = 0
    bytes[80] = 0
    bytes[81] = 16
    bytes[82] = 'p'
    bytes[83] = 'a'
    bytes[84] = 's'
    bytes[85] = 'p'
    bytes[89] = 8
    bytes[93] = 9

    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track: Mp4.Track
    let entry  = Mp4.Box{kind: 0, data: 0, end: bytes.count}
    let found  = expect track.parseCodecConfiguration(ref source, entry, Mp4.AvcConfigId)
    Swag.require(not found)
    Swag.require(track.pixelAspectWidth == 8 and track.pixelAspectHeight == 9)

    // A container ratio overrides codec VUI; the display geometry remains separate from pixels.
    var picture: PictureStream
    picture.sampleAspectWidth  = 16
    picture.sampleAspectHeight = 15
    let display = picture.displaySize(720, 480, track.pixelAspectWidth, track.pixelAspectHeight)
    Swag.require(display.width == 640 and display.height == 480)
    let codecDisplay = picture.displaySize(720, 480)
    Swag.require(codecDisplay.width == 768 and codecDisplay.height == 480)
}

// Numeric sample-entry color is independent of the codec configuration and retains 16-bit codes.
#test
{
    const ColorBox: [19] u8 = [0, 0, 0, 19, 'c', 'o', 'l', 'r', 'n', 'c', 'l', 'x', 1, 17, 0, 1, 0, 6, 0x80]
    var bytes: [97] u8
    for value, index in ColorBox
    {
        bytes[78 + index] = value
    }

    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track: Mp4.Track
    let entry  = Mp4.Box{data: 0, end: bytes.count}
    Swag.require(not (expect track.parseCodecConfiguration(ref source, entry, Mp4.AvcConfigId)))
    Swag.require(track.colorDescription.kind == .Nclx and track.colorDescription.range == .Full)
    Swag.require(track.colorDescription.primaries == 273 and
                 track.colorDescription.transfer == 1 and
                 track.colorDescription.matrix == 6)

    bytes[81] = 18
    bytes[89] = 'c'
    var legacy: Mp4.Track
    expect legacy.parseStillSampleProperties(ref source, {data: 0, end: bytes.count - 1})
    Swag.require(legacy.colorDescription.kind == .Nclc and legacy.colorDescription.range == .Unspecified)
    Swag.require(legacy.colorDescription.primaries == 273 and legacy.colorDescription.matrix == 6)
}

// An unsupported or malformed optional `colr` payload does not reject the visual sample entry.
#test
{
    const ColorBox: [19] u8 = [0, 0, 0, 19, 'c', 'o', 'l', 'r', 'n', 'c', 'l', 'x', 0, 1, 0, 1, 0, 1, 1]
    var bytes: [97] u8
    for value, index in ColorBox
    {
        bytes[78 + index] = value
    }

    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track: Mp4.Track
    let entry  = Mp4.Box{data: 0, end: bytes.count}
    expect track.parseStillSampleProperties(ref source, entry)
    Swag.require(track.colorDescription.kind == .None)

    bytes[96] = 0
    expect track.parseStillSampleProperties(ref source, entry)
    Swag.require(track.colorDescription.kind == .Nclx and track.colorDescription.range == .Limited)

    bytes[81] = 18
    var shortTrack: Mp4.Track
    expect shortTrack.parseStillSampleProperties(ref source, {data: 0, end: bytes.count - 1})
    Swag.require(shortTrack.colorDescription.kind == .None)

    for value, index in "prof"
    {
        bytes[86 + index] = value
    }

    expect shortTrack.parseStillSampleProperties(ref source, {data: 0, end: bytes.count - 1})
    Swag.require(shortTrack.colorDescription.kind == .None)
}

// A fixed-size `stsz` table has no per-sample payload to bound its count, so reject an
// unreasonable count before expanding the track's sample-size array.
#test
{
    var bytes:    [12] u8 = [0, 0, 0, 0, 0, 0, 0, 1, 0, 0x10, 0, 1]
    var source = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    var track:    Mp4.Track
    var rejected: Swag.Error
    discard catch track.parseSampleSizes(ref source, bytes.count) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    Swag.require(track.sizes.count == 0)
}

// FFmpeg puts the movie before its media payload, uses one chunk for ten samples, and identifies
// Motion JPEG through the generic `mp4v` entry with JPEG object type `0x6c`. It therefore exercises
// both table expansion and a top-level layout the encoder in this module does not produce.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mjpeg.mp4"))
    Swag.require(reader.width() == 64 and reader.height() == 48)
    Swag.require(reader.frameCount() == 10)
    Swag.require(reader.frameRate() == expect FrameRate.create(12_800, 512))
    Swag.require(Math.isEqualEpsilon(reader.durationInSeconds(), 0.4, 0.0001))

    const Frames: [3] u64 = [9, 0, 5]
    var frame: Image
    for index in Frames
    {
        expect reader.decodeFrameInto(ref frame, index)
        videoAssertFixtureFrame(frame, index, tolerance: 4)
    }
}

// Version-zero composition offsets are unsigned 32-bit values and retain their full range.
#test
{
    expect mp4AssertUnsignedCompositionOffset(0x8000_0001)
    expect mp4AssertUnsignedCompositionOffset(Swag.U32.Max)
}

// Version-one composition offsets are signed, including both ends of the s32 range.
#test
{
    expect mp4AssertSignedCompositionOffset(0xFFFF_FFFF, -1)
    expect mp4AssertSignedCompositionOffset(0xFFFF_FF9C, -100)
    expect mp4AssertSignedCompositionOffset(0x8000_0000, -2_147_483_648_s64)
    expect mp4AssertSignedCompositionOffset(0x7FFF_FFFF, 2_147_483_647_s64)
}

// Composition-offset runs must describe every sample exactly once.
#test
{
    expect mp4AssertCompositionCountRejected(1)
    expect mp4AssertCompositionCountRejected(3)
    expect mp4AssertCompositionCountRejected(0)
}

// frameAtTime follows presentation timestamps when composition offsets extend the timeline
// beyond the average decode duration.
#test
{
    var track: Mp4.Track
    track.times.add({2, 100})
    track.sizes.add(1)
    track.sizes.add(1)
    track.ctsEntries.add({1, 0})
    track.ctsEntries.add({1, 100})
    track.timescale = 1000

    let times = expect track.sampleTimes()
    Swag.require(times.count == 2 and times[0] == 0 and times[1] == 200)
    let endTime = expect track.samplePresentationEnd(times.toSlice())
    Swag.require(endTime == 300)

    var decoder: Mp4.Decoder
    decoder.info.frameCount       = times.count
    decoder.info.frameRate        = expect track.frameRate()
    decoder.presentationTimescale = track.timescale
    decoder.presentationEndTime   = endTime - times[0]
    for time in times
    {
        decoder.presentationTimes.add(time - times[0])
    }

    Swag.require(decoder.presentationTimes[1] == 200)
    Swag.require(decoder.presentationEndTime == 300)
}

// Adjacent pictures have separate playback and media timestamps even when the file stores
// their access units in a different order. A query also leaves the decoder where it was.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-pyramid.mp4"))
    let first  = reader.frameDiagnostics(0)
    let second = reader.frameDiagnostics(1)
    let third  = reader.frameDiagnostics(2)
    Swag.require(first.isValid() and second.isValid() and third.isValid())
    Swag.require(first.playback.ticks == 0 and first.media.ticks == 1024 and first.syncSample == .Sync)
    Swag.require(second.playback.ticks == 512 and second.media.ticks == 1536 and second.syncSample == .NonSync)
    Swag.require(third.playback.ticks == 1024 and third.media.ticks == 2048 and third.syncSample == .NonSync)
    Swag.require(second.playback.timescale == 12_800 and second.media.timescale == 12_800)
    Swag.require(reader.frameTimestamp(1) == 0.04 and not reader.frameDiagnostics(reader.frameCount()).isValid())

    var picture: Image
    expect reader.decodeFrameInto(ref picture, 2)
    let later = reader.frameDiagnostics(1)
    Swag.require(later.playback.ticks == 512 and later.media.ticks == 1536 and later.syncSample == .NonSync)
    Swag.require(picture.isValid())

    var jpeg     = expect Reader.open(videoFixturePath("ffmpeg-mjpeg.mp4"))
    let authored = jpeg.frameDiagnostics(0)
    Swag.require(authored.isValid() and authored.syncSample == .Unavailable)
}

// A Motion JPEG MP4 written by the module reads back out of order and preserves the exact rate.
#test
{
    const Size = 32_s32
    let rate = expect FrameRate.create(30_000, 1_001)
    var clip = expect Clip.create(Size, Size, rate)
    expect clip.addFrame(videoGrayImage(Size, Size, 40))
    expect clip.addFrame(videoGrayImage(Size, Size, 120))
    expect clip.addFrame(videoGrayImage(Size, Size, 220))

    var options: Mp4.EncodeOptions
    options.quality = 85
    let bytes  = expect clip.encodeToBytes("clip.mp4", options)
    var reader = expect Reader.openMemory("clip.mp4", bytes.toSlice())
    Swag.require(reader.width() == Size and reader.height() == Size)
    Swag.require(reader.frameRate() == rate and reader.frameCount() == 3)
    Swag.require(reader.streamFormat().extensions == ".mp4;.m4v;.mov;.3gp;.f4v;.heics;.heifs")
    videoAssertGray((expect reader.decodeFrame(2)).pixelColor(16, 16), 220, tolerance: 8)
    videoAssertGray((expect reader.decodeFrame(0)).pixelColor(16, 16), 40, tolerance: 8)

    // Inspect the container independently of the decoder: `mdat` uses an extended size and the
    // movie and 64-bit chunk table follow its streamed payload.
    let raw       = bytes.toSlice()
    let mediaData = mp4FindTag(raw, "mdat") - 4
    let movie     = mp4FindTag(raw, "moov") - 4
    Swag.require(mp4FindTag(raw, "ftyp") == 4)
    Swag.require(mp4ReadU32(raw, mediaData) == 1)
    Swag.require(mp4ReadU64(raw, mediaData + 8) == movie - mediaData)
    Swag.require(mp4FindTag(raw, "stsd") < bytes.count and
                 mp4FindTag(raw, "mp4v") < bytes.count and
                 mp4FindTag(raw, "esds") < bytes.count)
    Swag.require(mp4FindTag(raw, "stsz") < bytes.count and mp4FindTag(raw, "co64") < bytes.count)
}

// The public MP4 options select the JPEG quality of every sample.
#test
{
    var source  = expect Reader.open(videoFixturePath("ffmpeg-mjpeg.mp4"))
    let picture = expect source.decodeFrame(0)
    var clip    = expect Clip.create(picture.width, picture.height, expect FrameRate.create(25, 1))
    expect clip.addFrame(picture)

    var low: Mp4.EncodeOptions
    low.quality = 20
    var high: Mp4.EncodeOptions
    high.quality = 100
    let coarse = expect clip.encodeToBytes("coarse.mp4", low)
    let fine   = expect clip.encodeToBytes("fine.mp4", high)
    Swag.require(coarse.count < fine.count)
}

// The file type preserves ordered FourCC values, including spaces and repeated brands.
#test
{
    let rate = expect FrameRate.create(25, 1)
    var clip = expect Clip.create(16, 16, rate)
    expect clip.addFrame(videoGrayImage(16, 16, 96))
    var bytes = expect clip.encodeToBytes("brands.mp4")
    let tag   = mp4FindTag(bytes.toSlice(), "ftyp")
    Swag.require(tag == 4 and mp4ReadU32(bytes.toSlice(), 0) == 28)

    for byte, index in "qt  iso2qt  "
    {
        bytes[tag + 12 + index] = byte
    }

    var reader   = expect Reader.openMemory("brands.mp4", bytes.toSlice())
    let fileType = reader.streamInfo().isoBmffFileType
    Swag.require(fileType.present and fileType.majorBrand == 0x6973_6F6D and fileType.minorVersion == 512)
    Swag.require(fileType.compatibleBrandCount == 3 and fileType.retainedBrandCount() == 3)
    Swag.require(fileType.compatibleBrand(0) == 0x7174_2020 and
                 fileType.compatibleBrand(1) == 0x6973_6F32 and
                 fileType.compatibleBrand(2) == 0x7174_2020 and
                 fileType.compatibleBrand(3) == 0)
    reader.close()

    for byte, index in "free"
    {
        bytes[tag + index] = byte
    }

    let legacy = expect Reader.openMemory("no-file-type.mov", bytes.toSlice())
    Swag.require(not legacy.streamInfo().isoBmffFileType.present and legacy.frameCount() == 1)
}

// A malformed file-type payload yields no declaration. Large lists keep their initial entries.
#test
{
    var bytes: [88] u8     // Eight fixed bytes and twenty compatible brands.
    for index in 20
    {
        bytes[8 + index * 4 + 3] = cast(u8, index + 1)
    }

    var source   = ByteSource.openMemory(Swag.makeSlice(ref bytes[0], bytes.count))
    let fileType = expect Mp4.readFileType(ref source, bytes.count)
    Swag.require(fileType.present and fileType.compatibleBrandCount == 20 and fileType.retainedBrandCount() == 16)
    Swag.require(fileType.compatibleBrand(0) == 1 and
                 fileType.compatibleBrand(15) == 16 and
                 fileType.compatibleBrand(16) == 0)

    for malformedSize in [7_u64, 9_u64]
    {
        expect source.seek(0)
        let malformed = expect Mp4.readFileType(ref source, malformedSize)
        Swag.require(not malformed.present and malformed.retainedBrandCount() == 0)
    }
}

// MP4 sample aspect ratio is written as container metadata and does not alter coded dimensions.
#test
{
    let rate = expect FrameRate.create(24, 1)
    var clip = expect Clip.create(16, 16, rate)
    expect clip.addFrame(videoGrayImage(16, 16, 96))

    var defaults: Mp4.EncodeOptions
    let square = expect clip.encodeToBytes("square-pixels.mp4", defaults)
    Swag.require(mp4FindTag(square.toSlice(), "pasp") == square.count)
    let squareReader = expect Reader.openMemory("square-pixels.mp4", square.toSlice())
    let squareInfo   = squareReader.streamInfo()
    Swag.require(squareInfo.sampleAspectWidth == 0 and squareInfo.sampleAspectHeight == 0)
    Swag.require(squareReader.displayWidth() == 16 and squareReader.displayHeight() == 16)

    var options: Mp4.EncodeOptions
    options.pixelAspectWidth  = 16
    options.pixelAspectHeight = 15
    var bytes = expect clip.encodeToBytes("anamorphic.mp4", options)
    let raw   = bytes.toSlice()
    let tag   = mp4FindTag(raw, "pasp")
    Swag.require(tag < bytes.count and mp4ReadU32(raw, tag - 4) == 16)
    Swag.require(mp4ReadU32(raw, tag + 4) == 16 and mp4ReadU32(raw, tag + 8) == 15)

    var reader = expect Reader.openMemory("anamorphic.mp4", raw)
    Swag.require(reader.width() == 16 and reader.height() == 16 and reader.frameCount() == 1)
    Swag.require(reader.displayWidth() == 17 and reader.displayHeight() == 16)
    let info = reader.streamInfo()
    Swag.require(info.sampleAspectWidth == 16 and info.sampleAspectHeight == 15)
    videoAssertGray((expect reader.decodeFrame(0)).pixelColor(8, 8), 96, tolerance: 8)
    reader.close()

    // When the declared spacing would overflow the supported display size, use the coded size.
    for index in 4
    {
        bytes[tag + 4 + index] = 0xFF
    }

    bytes[tag + 11] = 1
    let oversized     = expect Reader.openMemory("oversized-aspect.mp4", bytes.toSlice())
    let oversizedInfo = oversized.streamInfo()
    Swag.require(oversizedInfo.sampleAspectWidth == Swag.U32.Max and oversizedInfo.sampleAspectHeight == 1)
    Swag.require(oversized.displayWidth() == 16 and oversized.displayHeight() == 16)

    var invalid = options
    invalid.pixelAspectHeight = 0
    var invalidOutcome: Swag.Error
    discard catch clip.encodeToBytes("invalid-aspect.mp4", invalid) into invalidOutcome
    Swag.require((invalidOutcome.value() is BadParameterError))
}

// Track matrices declare exact clockwise quarter turns without altering decoded frame storage.
#test
{
    let rate = expect FrameRate.create(24, 1)
    var clip = expect Clip.create(32, 16, rate)
    expect clip.addFrame(videoGrayImage(32, 16, 96))
    var bytes = expect clip.encodeToBytes("rotation.mp4")
    let tag   = mp4FindTag(bytes.toSlice(), "tkhd")

    // The writer emits a version 1 track header with a 56-byte offset from the tag to the matrix.
    Swag.require(tag < bytes.count and bytes[tag + 4] == 1)
    let matrix = tag + 56
    Swag.require(mp4ReadU32(bytes.toSlice(), matrix) == 0x0001_0000)
    const One      = 0x0001_0000_u32
    const MinusOne = 0xFFFF_0000_u32
    const Coefficients: [4] [4] u32 = [[One, 0, 0, One], [0, One, MinusOne, 0],
                                       [MinusOne, 0, 0, MinusOne], [0, MinusOne, One, 0]]
    const Offsets: [4] u64 = [0, 4, 12, 16]
    for values, turns in Coefficients
    {
        for value, field in values
        {
            for byteIndex in 4
            {
                let shift = (3 - byteIndex) * 8
                bytes[matrix + Offsets[field] + byteIndex] = cast(u8, ((value >> shift) & 0xFF))
            }
        }

        let reader = expect Reader.openMemory("rotation.mp4", bytes.toSlice())
        Swag.require(reader.streamInfo().displayRotationQuarterTurns == turns)
        Swag.require(reader.width() == 32 and reader.height() == 16)
        Swag.require(reader.displayWidth() == 32 and reader.displayHeight() == 16)
    }

    // A perspective component is unsupported and leaves playback and layout in their old form.
    bytes[matrix + 11] = 1
    var unsupported = expect Reader.openMemory("unsupported-transform.mp4", bytes.toSlice())
    Swag.require(unsupported.streamInfo().displayRotationQuarterTurns == 0)
    let image = expect unsupported.decodeFrame(0)
    Swag.require(image.width == 32 and image.height == 16)
}

// The AVC configuration distinguishes an absent range flag from explicit limited and full range.
#test
{
    let cases = [{file: "ffmpeg-h264-baseline.mp4", range: VideoSampleRange.Unspecified},
                 {file: "x264-high-gray-cavlc.mp4", range: VideoSampleRange.Limited},
                 {file: "x264-high-gray-cabac.mp4", range: VideoSampleRange.Full}]
    for item in cases
    {
        let reader = expect Reader.open(videoFixturePath(item.file))
        let color  = reader.streamInfo().avcColor
        Swag.require(color.range == item.range and not color.hasColorDescription, item.file)
    }
}

// Invalid MP4 options and dimensions leave an existing destination untouched.
#test
{
    let path = videoTempPath("mp4-invalid-writer", "mp4")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "keep")

    let rate = expect FrameRate.create(24, 1)
    var rejected: Swag.Error
    discard catch Writer.create(path.toString(), 65_536, 16, rate) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    Swag.require((expect File.readAllText(path)) == "keep")

    var options: Mp4.EncodeOptions
    options.pixelAspectWidth = 1
    discard catch Writer.create(path.toString(), 16, 16, rate, options) into rejected
    Swag.require(rejected.value() is BadParameterError)
    Swag.require((expect File.readAllText(path)) == "keep")
}

// A failed MP4 finalization stays failed and cannot be reported as a successful retry.
#test
{
    var buffer:   ConcatBuffer
    let rate   = expect FrameRate.create(24, 1)
    var writer = expect Writer.createMemory("empty.mp4", ref buffer, 16, 16, rate)
    let opened = buffer.toArray()
    var rejected: Swag.Error
    discard catch writer.end() into rejected
    Swag.require(rejected.value() is BadParameterError)
    Swag.require(Slice.equals(buffer.toSlice(), opened.toSlice()))

    let frame = videoGrayImage(16, 16, 96)
    discard catch writer.addFrame(frame) into rejected
    Swag.require(rejected.value() is BadParameterError and writer.frameCount() == 0)

    var repeated: Swag.Error
    discard catch writer.end() into repeated
    Swag.require(repeated.value() is BadParameterError)
    Swag.require(Slice.equals(buffer.toSlice(), opened.toSlice()))
}

// A failed frame write ends the writer before its partial MP4 sample table can be finalized.
#test
{
    var buffer: ConcatBuffer
    let rate   = expect FrameRate.create(24, 1)
    var writer = expect Writer.createMemory("failed-frame.mp4", ref buffer, 16, 16, rate)
    expect writer.sink.close()

    let frame = videoGrayImage(16, 16, 96)
    var rejected: Swag.Error
    discard catch writer.addFrame(frame) into rejected
    Swag.require(rejected.value() is BadParameterError and writer.frameCount() == 0)

    var repeated: Swag.Error
    discard catch writer.end() into repeated
    Swag.require(repeated.value() is BadParameterError)
    discard catch writer.addFrame(frame) into repeated
    Swag.require(repeated.value() is BadParameterError)
}

// File-backed patching produces the same seekable stream as memory-backed patching.
#test
{
    let fileName = videoTempPath("mp4-roundtrip", "mp4")
    defer discard catch File.delete(fileName)

    let rate = expect FrameRate.create(12, 1)
    var clip = expect Clip.create(16, 16, rate)
    expect clip.addFrame(videoGrayImage(16, 16, 32))
    expect clip.addFrame(videoGrayImage(16, 16, 192))
    expect clip.save(fileName)

    var reader = expect Reader.open(fileName)
    Swag.require(reader.sourcePath() == fileName.toString())
    videoAssertGray((expect reader.decodeFrame(1)).pixelColor(8, 8), 192, tolerance: 8)
}

// Truncated metadata is malformed, while a valid `mp4v` track naming another object type is a
// supported container carrying a codec this implementation does not decode.
#test
{
    let fixture = expect File.readAllBytes(videoFixturePath("ffmpeg-mjpeg.mp4").toString())
    var truncatedOutcome: Swag.Error
    discard catch Reader.openMemory("short.mp4", fixture.toSlice()[0 until 96]) into truncatedOutcome
    let truncated = truncatedOutcome.value()
    Swag.require((truncated is InvalidFormatError))

    var unsupported = fixture
    let descriptor  = mp4FindTag(unsupported.toSlice(), "esds")
    var objectType  = descriptor + 4
    while objectType < unsupported.count and unsupported[objectType] != 0x6C
    {
        objectType += 1
    }

    Swag.require(objectType < unsupported.count)
    unsupported[objectType] = 0x21

    var codecOutcome: Swag.Error
    discard catch Reader.openMemory("h264.mp4", unsupported.toSlice()) into codecOutcome
    let codec = codecOutcome.value()
    Swag.require((codec is UnsupportedFormatError))
}

// A file-backed MP4 exposes its AAC-LC access units as a streamed std/audio track and keeps
// variable presentation timestamps available to an audio-master player.
#test
{
    var reader = expect Reader.open(videoFixturePath("glint-aac-mjpeg.mp4"))
    Swag.require(reader.frameCount() == 10 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .AacLc)
    Swag.require(sound.sampleRateHz() == 44_100 and sound.numChannels() == 2)
    Swag.require(sound.packetCount() >= 18 and not sound.isDataPreloaded())
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(5), 0.2, 0.000001))
    Swag.require(reader.frameAtTime(0.219) == 5)
    Swag.require(reader.frameAtTime(Swag.F64.Max) == reader.frameCount())
}

// An audio-only MP4 remains available to readers that use the shared container decoder.
#test
{
    var reader = expect Reader.open(videoFixturePath("audio-only-aac.mp4"))
    Swag.require(reader.frameCount() == 0 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .AacLc)
    Swag.require(sound.sampleRateHz() == 44_100 and sound.numChannels() == 1)
    Swag.require(sound.packetCount() > 0 and not sound.isDataPreloaded())
}

// A sample table states presentation durations, and a writer is free to spread them so a track's
// total lands where it wants. What a packet decodes to is the codec's business, so a table stating
// 1023 and 1025 either side of 1024 changes nothing about the sound that comes out of it.
#test
{
    var reader = expect Reader.open(videoFixturePath("glint-aac-drift.mp4"))
    Swag.require(reader.frameCount() == 10 and reader.audioTrackCount() == 1)

    let drifted = unwrap reader.audioTrack(0)
    Swag.require(drifted.sampleEncoding() == .AacLc)
    Swag.require(drifted.sampleRateHz() == 44_100 and drifted.numChannels() == 2)

    var steady = expect Reader.open(videoFixturePath("glint-aac-mjpeg.mp4"))
    let even   = unwrap steady.audioTrack(0)
    Swag.require(drifted.packetCount() == even.packetCount())
    Swag.require(drifted.sampleFrameCount() == even.sampleFrameCount())
}

// A version-zero single edit trims AAC priming and final padding on classic sample-table tracks.
#test
{
    var bytes     = expect File.readAllBytes(videoFixturePath("glint-aac-mjpeg.mp4").toString())
    let firstEdit = mp4FindTag(bytes.toSlice(), "elst")
    Swag.require(firstEdit < bytes.count)
    let secondStart = firstEdit + 4
    let secondEdit  = secondStart + mp4FindTag(bytes.toSlice()[secondStart until], "elst")
    Swag.require(secondEdit < bytes.count and bytes[secondEdit + 4] == 0)

    // This fixture's second edit list belongs to its AAC track. Keep version zero, start after
    // one 1024-frame priming packet, and make the audible duration leave less than one packet of
    // padding. The unedited sample table contains 19 AAC packets (19456 frames).
    let raw = cast([*] u8, bytes.storage())
    raw[secondEdit + 12] = 0
    raw[secondEdit + 13] = 0
    raw[secondEdit + 14] = 1
    raw[secondEdit + 15] = 0x90     // 400 movie ticks = 17640 frames at 44.1 kHz / 1 kHz.
    raw[secondEdit + 16] = 0
    raw[secondEdit + 17] = 0
    raw[secondEdit + 18] = 4
    raw[secondEdit + 19] = 0

    let path = videoTempPath("mp4-version-zero-audio-edit", "mp4")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var reader = expect Reader.open(path)
    Swag.require(reader.audioTrackCount() == 1)
    Swag.require((unwrap reader.audioTrack(0)).sampleFrameCount() == 17_640)
}

// ISO-BMFF MPEG-1/2 Audio tracks use the same packet decoder as Matroska Layer III tracks.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-mp3.mp4"))
    Swag.require(reader.frameCount() == 8 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == Audio.SoundFileEncoding.Mp3)
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 1)
    Swag.require(sound.packetCount() == 14 and sound.sampleFrameCount() == 14 * 1_152)
    Swag.require(Math.isEqualEpsilon(sound.timelineStartSeconds(), 0.0, 0.000001))
    Swag.require((expect sound.packet(7)).sampleFrameCount == 1_152)

    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(samples: [..] const s16)->bool
    {
        decoded.add(samples)
        return true
    })
    let wanted   = expect File.readAllBytes(videoFixturePath("mp3-mono-48000.pcm"))
    let wantedAt = cast([*] const s16, wanted.storage())
    Swag.require(decoded.count == sound.sampleFrameCount() and wanted.count / #sizeof(s16) == decoded.count)
    var energy = 0.0_f64
    for index in decoded.count
    {
        let difference = cast(f64, decoded[index]) - cast(f64, wantedAt[index])
        energy += difference * difference
    }

    let rms = Math.sqrt(energy / cast(f64, decoded.count)) / 32768.0_f64
    Swag.require(rms <= 0.001_f64)
}

// MPEG audio object types may describe Layer I or II frames; reject those through std/audio's
// explicit Layer III-only header validation instead of opening a misleading packet stream.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-mp3.mp4"))
    let media  = mp4FindTag(bytes.toSlice(), "mdat")
    var header = media
    while header + 1 < bytes.count and
          (bytes[header] != 0xFF or
           (bytes[header + 1] & 0xE0) != 0xE0 or
           (bytes[header + 1] & 0x06) != 0x02)
    {
        header += 1
    }

    Swag.require(header + 1 < bytes.count)
    bytes[header + 1] = (bytes[header + 1] & 0xF9) | 0x04
    let path = videoTempPath("mp4-mpeg-layer-two", "mp4")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var errOutcome: Swag.Error
    discard catch Reader.open(path) into errOutcome
    Swag.require(errOutcome.value() is UnsupportedFormatError)
}
