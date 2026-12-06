#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors, Pixel

// One point of a decoded frame, and the colour an independent decoder reads there.
//
// Every expected value in this file comes from decoding the same fixture with ffmpeg, so a
// change in this module cannot move the expectation with it.
struct AviProbe
{
    frame:   u64
    x, y:    s32
    r, g, b: u8
}

// Reads `fileName` and asserts that every probe holds.
func aviAssertProbes(fileName: string, probes: [..] const AviProbe, tolerance: s32)
{
    var reader = expect Reader.open(videoFixturePath(fileName))
    var frame: Image
    for probe in probes
    {
        expect reader.decodeFrameInto(ref frame, probe.frame)
        videoAssertColor(frame.pixelColor(probe.x, probe.y), probe.r, probe.g, probe.b, tolerance)
    }
}

// A recording written by a camera, which is the file class an AVI reader exists for.
//
// `cogliati-turning-pages.avi` was written by a Canon camera and nothing here matches what this
// module produces: its frames are 4:2:2 Motion JPEG with restart intervals and no Huffman table
// of their own, it interleaves a PCM audio stream, and its header list carries chunks this
// decoder does not otherwise need.
#test
{
    var reader = expect Reader.open(videoFixturePath("cogliati-turning-pages.avi"))
    Swag.require(reader.width() == 160 and reader.height() == 120)
    Swag.require(reader.frameCount() == 233)
    Swag.require(reader.audioTrackCount() == 1)

    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Pcm8 and sound.sampleRateHz() == 11_024 and sound.numChannels() == 1)
    Swag.require(sound.sampleFrameCount() == 171_240 and sound.payloadSize() == 171_240 and sound.isPacketStream())
    let crossing = expect sound.readPayload(11_020, 8)
    Swag.require(Slice.equals(crossing.toSlice(), [127_u8, 127, 127, 126, 126, 125, 125, 125]))

    // The camera states its rate as 1000000/66666 rather than 15/1, and the decoder keeps what
    // the file says instead of rounding it to the rate the camera meant.
    Swag.require(reader.frameRate() == expect FrameRate.create(1_000_000, 66_666))
    Swag.require(Math.isEqualEpsilon(reader.frameRate().framesPerSecond(), 15.0, 0.001))
    Swag.require(Math.isEqualEpsilon(reader.durationInSeconds(), 15.53, 0.01))

    // The interleaved sound chunks are not pictures, and counting them as frames would be the
    // easiest mistake to make here.
    const Probes: [3] AviProbe = [AviProbe{0, 40, 30, 151, 119, 92},
                                  AviProbe{116, 80, 60, 160, 117, 84},
                                  AviProbe{232, 120, 90, 142, 105, 74}]
    aviAssertProbes("cogliati-turning-pages.avi", Probes, tolerance: 6)
}

// Both PCM tracks are interleaved with the video inside a record group.
#test
{
    var reader = expect Reader.open(videoFixturePath("edited-two-pcm-record-group.avi"))
    Swag.require(reader.frameCount() == 2 and reader.width() == 8 and reader.height() == 8)
    Swag.require(reader.audioTrackCount() == 2)

    let first  = unwrap reader.audioTrack(0)
    let second = unwrap reader.audioTrack(1)
    Swag.require(first.sampleEncoding() == .Pcm16 and first.numChannels() == 1)
    Swag.require(second.sampleEncoding() == .Pcm16 and second.numChannels() == 1)
    Swag.require(first.sampleRateHz() == 8_000 and first.sampleFrameCount() == 1_600)
    Swag.require(second.sampleRateHz() == 16_000 and second.sampleFrameCount() == 3_200)

    let firstPcm  = expect first.readPayload(0, first.payloadSize())
    let secondPcm = expect second.readPayload(0, second.payloadSize())
    Swag.require(Hash.Crc32.compute(firstPcm.toSlice()) == 0xD25725E9)
    Swag.require(Hash.Crc32.compute(secondPcm.toSlice()) == 0xBE5487FF)
}

// The same recording read backwards gives the same pictures as reading it forwards, because the
// container index says where every frame lies rather than the decoder remembering.
#test
{
    const Backwards: [3] AviProbe = [AviProbe{232, 120, 90, 142, 105, 74},
                                     AviProbe{116, 80, 60, 160, 117, 84},
                                     AviProbe{0, 40, 30, 151, 119, 92}]
    aviAssertProbes("cogliati-turning-pages.avi", Backwards, tolerance: 6)

    // Decoding a whole recording holds one frame, so the image the reader fills is the same one
    // from the first frame to the last.
    var reader = expect Reader.open(videoFixturePath("cogliati-turning-pages.avi"))
    var frame: Image
    expect reader.decodeFrameInto(ref frame, 0)
    let storage = frame.pixels.buffer
    for index in 8_u64
    {
        expect reader.decodeFrameInto(ref frame, index * 29)
    }

    Swag.require(frame.pixels.buffer == storage)
}

// Motion JPEG written by ffmpeg.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mjpeg-420.avi"))
    Swag.require(reader.width() == 64 and reader.height() == 48)
    Swag.require(reader.frameCount() == 10)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))

    var frame: Image
    const Sampled: [3] u64 = [0, 1, 9]
    for index in Sampled
    {
        expect reader.decodeFrameInto(ref frame, index)
        videoAssertFixtureFrame(frame, index, tolerance: 4)
    }
}

// The same Layer III track decodes identically when interleaved with Motion JPEG in AVI.
#test
{
    let reader = expect Reader.open(videoFixturePath("ffmpeg-mjpeg-mp3.avi"))
    Swag.require(reader.frameCount() == 10 and reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Mp3 and sound.sampleRateHz() == 48_000 and sound.numChannels() == 1)

    let reference      = expect Reader.open(videoFixturePath("ffmpeg-h264-mp3.mp4"))
    let referenceSound = unwrap reference.audioTrack(0)
    Swag.require(sound.packetCount() == referenceSound.packetCount() and sound.sampleFrameCount() == referenceSound.sampleFrameCount())
    var decoded, expected: Array!{s16}
    expect sound.decodePcm16(func|ref decoded|(samples)
    {
        decoded.add(samples)
        return true
    })
    expect referenceSound.decodePcm16(func|ref expected|(samples)
    {
        expected.add(samples)
        return true
    })
    Swag.require(Slice.equals(decoded.toSlice(), expected.toSlice()))
}

// Picture-only opening can use the video index even when walking the sound chunks would fail.
#test
{
    let original = videoFixturePath("ffmpeg-mjpeg-mp3.avi")
    var bytes    = expect File.readAllBytes(original)
    let movie    = Slice.findSubslice(bytes.toSlice(), "movi")
    Swag.require(movie + 12 <= bytes.count and aviHasId(bytes.toSlice(), movie + 4, "00dc"))
    let firstSize = cast(u64, aviReadU32(bytes.toSlice(), movie + 8))
    let audio     = movie + 12 + firstSize + (firstSize & 1)
    Swag.require(audio + 8 <= bytes.count and aviHasId(bytes.toSlice(), audio, "01wb"))
    aviWriteU32(bytes.toSlice(), audio + 4, Swag.U32.Max)

    let path = videoTempPath("avi-picture-only", "avi")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())

    var rejected: Swag.Error
    discard catch Reader.open(path) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    var reader    = expect Reader.open(path, pictureOnly: true)
    var reference = expect Reader.open(original)
    Swag.require(reader.audioTrackCount() == 0 and reader.frameCount() == reference.frameCount())
    let actual   = expect reader.decodeFrame(9)
    let expected = expect reference.decodeFrame(9)
    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
}

// ffmpeg codes 4:2:2 and 4:4:4 Motion JPEG with chroma grids that differ from the usual 4:2:0
// layout. Decode all three through the same public path and compare them with independent output.
#test
{
    const Files = ["ffmpeg-mjpeg-422.avi", "ffmpeg-mjpeg-444.avi"]
    for file in Files
    {
        var reader = expect Reader.open(videoFixturePath(file))
        Swag.require(reader.width() == 64 and reader.height() == 48)
        Swag.require(reader.frameCount() == 10)

        var frame: Image
        const Sampled: [3] u64 = [0, 1, 9]
        for index in Sampled
        {
            expect reader.decodeFrameInto(ref frame, index)
            videoAssertFixtureFrame(frame, index, tolerance: 4)
        }
    }
}

// Odd frame sizes exercise JPEG minimum-coded-unit edges inside the AVI path. The full RGB
// references are FFmpeg decodes; every channel of every frame is checked against them.
#test
{
    const Subsamplings = ["422", "444"]
    const FrameBytes   = 37_u64 * 29 * 3
    const FrameCount   = 3_u64

    func compareFrame(reader: *Reader, reference: [..] const u8, rank: u64)
    {
        var frame = expect reader.decodeFrame(rank)
        Swag.require(frame.width == 37 and frame.height == 29 and frame.pixelFormat == .RGB8)
        Swag.require(frame.pixels.count == FrameBytes)
        let frameBase = rank * FrameBytes
        for channel, position in frame.pixels
        {
            let expected   = cast(s32, reference[frameBase + position])
            let difference = Math.abs(cast(s32, channel) - expected)
            Swag.require(difference <= 4)
        }
    }

    for subsampling in Subsamplings
    {
        var reader = expect Reader.open(videoFixturePath(Format.toString("ffmpeg-mjpeg-odd-%.avi", subsampling)))
        Swag.require(reader.width() == 37 and reader.height() == 29)
        Swag.require(reader.frameCount() == FrameCount)
        Swag.require(reader.frameRate() == expect FrameRate.create(5, 1))

        let reference = expect File.readAllBytes(videoFixturePath(Format.toString("ffmpeg-mjpeg-odd-%.rgb", subsampling)).toString())
        Swag.require(reference.count == FrameBytes * FrameCount)
        for rank in FrameCount
        {
            Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 5, 0.000001))
            compareFrame(ref reader, reference.toSlice(), rank)
        }
    }
}

// A broadcast rate is a ratio, and the stream header is what carries it exactly.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mjpeg-ntsc.avi"))
    Swag.require(reader.frameRate() == expect FrameRate.create(30_000, 1_001))
    Swag.require(reader.frameRate().framesPerSecond() > 29.97 and reader.frameRate().framesPerSecond() < 29.971)
    videoAssertFixtureFrame(expect reader.decodeFrame(9), 9, tolerance: 4)
}

// FFprobe reports AVI frame PTS from strh.dwStart: (2 + rank) / 25 for this six-frame stream.
#test
{
    var bytes        = expect File.readAllBytes(videoFixturePath("ffmpeg-rawvideo-bgr24.avi"))
    let raw          = bytes.toSlice()
    let streamHeader = Slice.findSubslice(raw, "strh")
    Swag.require(streamHeader < raw.count and streamHeader + 8 + 56 <= raw.count)
    Swag.require(aviHasId(raw, streamHeader + 8, "vids"))
    Swag.require(aviReadU32(raw, streamHeader + 8 + 28) == 0)

    var zeroStart = expect Reader.openMemory("zero-start.avi", raw)
    Swag.require(zeroStart.frameTimestamp(0) == 0 and zeroStart.frameAtTime(0) == 0)
    zeroStart.close()

    aviWriteU32(raw, streamHeader + 8 + 28, 2)

    var reader = expect Reader.openMemory("dwstart-offset.avi", raw)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    Swag.require(reader.frameCount() == 6)
    for rank in reader.frameCount()
    {
        let expectedPts = cast(f64, rank + 2) / 25
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), expectedPts, 0.000001))
    }

    Swag.require(reader.frameTimestamp(6) == 0.32)
    Swag.require(reader.frameAtTime(-1) == 0)
    Swag.require(reader.frameAtTime(Swag.F64.NaN) == 0)
    Swag.require(reader.frameAtTime(0.079) == 0)
    Swag.require(reader.frameAtTime(0.12) == 1)
    Swag.require(reader.frameAtTime(0.319) == 5)
    Swag.require(reader.frameAtTime(0.32) == 6)
    Swag.require(reader.frameAtTime(0.321) == 6)
    videoAssertFixtureFrame(expect reader.decodeFrame(5), 5, tolerance: 0)
}

// Uncompressed frames, in the two depths the format carries and at a width whose rows need
// padding. ffmpeg stores them top-down, with a negative bitmap height and no codec name at all.
#test
{
    var deep = expect Reader.open(videoFixturePath("ffmpeg-rawvideo-bgra.avi"))
    Swag.require(deep.width() == 32 and deep.height() == 24 and deep.frameCount() == 6)
    let deepFrame = expect deep.decodeFrame(5)
    videoAssertFixtureFrame(deepFrame, 5, tolerance: 0)
    videoAssertColor(deepFrame.pixelColor(31, 0), 0, 255, 0, tolerance: 0)
    videoAssertGray(deepFrame.pixelColor(31, 23), videoFixtureGray(5), tolerance: 0)

    var flat = expect Reader.open(videoFixturePath("ffmpeg-rawvideo-bgr24.avi"))
    videoAssertFixtureFrame(expect flat.decodeFrame(0), 0, tolerance: 0)

    // 33 pixels of 24 bits fill 99 bytes, and a bitmap row is padded to 100.
    var odd = expect Reader.open(videoFixturePath("ffmpeg-rawvideo-odd.avi"))
    Swag.require(odd.width() == 33 and odd.height() == 25 and odd.frameCount() == 3)
    for index in 3_u64
    {
        let frame = expect odd.decodeFrame(index)
        videoAssertFixtureFrame(frame, index, tolerance: 0)
        videoAssertColor(frame.pixelColor(32, 0), 0, 255, 0, tolerance: 0)
        videoAssertGray(frame.pixelColor(32, 24), videoFixtureGray(index), tolerance: 0)
    }
}

// BI_RGB 16-bit frames use the default RGB555 masks. This synthetic 5x2 stream has padded rows
// stored bottom-up, and its two frames use distinct colors to exercise seeking as well as pixels.
#test
{
    var reader = expect Reader.open(videoFixturePath("synthetic-rgb555-padding-bottom-up.avi"))
    Swag.require(reader.width() == 5 and reader.height() == 2 and reader.frameCount() == 2)

    var frame = expect reader.decodeFrame(1)
    videoAssertColor(frame.pixelColor(0, 0), 16, 33, 49, tolerance: 0)
    videoAssertColor(frame.pixelColor(4, 0), 74, 41, 24, tolerance: 0)
    videoAssertColor(frame.pixelColor(0, 1), 247, 16, 66, tolerance: 0)

    frame = expect reader.decodeFrame(0)
    videoAssertColor(frame.pixelColor(0, 0), 255, 0, 0, tolerance: 0)
    videoAssertColor(frame.pixelColor(2, 0), 0, 0, 255, tolerance: 0)
    videoAssertColor(frame.pixelColor(1, 1), 0, 255, 255, tolerance: 0)
}

// BI_BITFIELDS RGB565 frames use DWORD-padded bottom-up rows. Both the 40-byte header with
// trailing masks and the 52-byte BITMAPV2INFOHEADER are checked against FFmpeg's RGB24 output.
#test
{
    const Width      = 17_s32
    const Height     = 9_s32
    const FrameCount = 3_u64
    const FrameBytes = cast(u64, Width * Height * 3)
    const Ranks      = [2_u64, 0, 1]
    const Files      = ["synthetic-rgb565-bitfields-odd-bottom-up.avi",
                        "synthetic-rgb565-bitfields-v2-odd-bottom-up.avi"]

    let reference = expect File.readAllBytes(videoFixturePath("synthetic-rgb565-bitfields-odd-bottom-up.rgb").toString())
    Swag.require(reference.count == FrameBytes * FrameCount)

    for file in Files
    {
        var reader = expect Reader.open(videoFixturePath(file))
        Swag.require(reader.width() == Width and reader.height() == Height)
        Swag.require(reader.frameCount() == FrameCount)
        Swag.require(reader.frameRate() == expect FrameRate.create(5, 1))

        for rank in Ranks
        {
            let frame = expect reader.decodeFrame(rank)
            Swag.require(frame.width == Width and frame.height == Height and frame.pixelFormat == .RGB8)
            Swag.require(frame.pixels.count == FrameBytes)
            Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 5, 0.000001))

            let frameBase = rank * FrameBytes
            for channel, position in frame.pixels
            {
                let expected   = cast(s32, reference[frameBase + position])
                let difference = Math.abs(cast(s32, channel) - expected)
                Swag.require(difference <= 4)
            }
        }
    }
}

// BI_BITFIELDS RGB555 uses the explicit 5:5:5 masks and the same row conversion as BI_RGB.
#test
{
    const Width      = 17_s32
    const Height     = 9_s32
    const FrameCount = 3_u64
    const FrameBytes = cast(u64, Width * Height * 3)
    const Ranks      = [2_u64, 0, 1]

    let reference = expect File.readAllBytes(videoFixturePath("synthetic-rgb555-bitfields-odd-bottom-up.rgb").toString())
    Swag.require(reference.count == FrameBytes * FrameCount)

    var reader = expect Reader.open(videoFixturePath("synthetic-rgb555-bitfields-odd-bottom-up.avi"))
    Swag.require(reader.width() == Width and reader.height() == Height)
    Swag.require(reader.frameCount() == FrameCount)
    Swag.require(reader.frameRate() == expect FrameRate.create(5, 1))

    for rank in Ranks
    {
        let frame = expect reader.decodeFrame(rank)
        Swag.require(frame.width == Width and frame.height == Height and frame.pixelFormat == .RGB8)
        Swag.require(frame.pixels.count == FrameBytes)
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 5, 0.000001))

        let frameBase = rank * FrameBytes
        for channel, position in frame.pixels
        {
            let expected   = cast(s32, reference[frameBase + position])
            let difference = Math.abs(cast(s32, channel) - expected)
            Swag.require(difference <= 4)
        }
    }
}

// BI_BITFIELDS rejects BGR555 masks and a stream-format chunk that cuts off its masks.
#test
{
    const BitmapHeaderBytes = 40_u64

    var bytes  = expect File.readAllBytes(videoFixturePath("synthetic-rgb565-bitfields-odd-bottom-up.avi"))
    let format = Slice.findSubslice(bytes.toSlice(), "strf")
    Swag.require(format < bytes.count and format + 8 + BitmapHeaderBytes + 12 <= bytes.count)
    let masks = format + 8 + BitmapHeaderBytes

    // Valid BGR555 masks fall outside both supported RGB layouts.
    aviWriteU32(bytes.toSlice(), masks, 0x001F)
    aviWriteU32(bytes.toSlice(), masks + 4, 0x03E0)
    aviWriteU32(bytes.toSlice(), masks + 8, 0x7C00)
    var wrongMasks: Swag.Error
    discard catch Reader.openMemory("rgb555-bitfields.avi", bytes.toSlice()) into wrongMasks
    Swag.require(wrongMasks.value() is UnsupportedFormatError)

    aviWriteU32(bytes.toSlice(), masks, 0xF800)
    aviWriteU32(bytes.toSlice(), masks + 4, 0x07E0)
    aviWriteU32(bytes.toSlice(), masks + 8, 0x001F)
    let formatSize = aviReadU32(bytes.toSlice(), format + 4)
    Swag.require(formatSize == 52_u32)
    aviWriteU32(bytes.toSlice(), format + 4, formatSize - 4)
    var truncatedMasks: Swag.Error
    discard catch Reader.openMemory("truncated-bitfields.avi", bytes.toSlice()) into truncatedMasks
    Swag.require(truncatedMasks.value() is UnsupportedFormatError)
}

// The container shapes a writer other than ffmpeg produces, injected into a file ffmpeg wrote so
// that only the shape under test differs: rows the other way up, no index at all, an index
// counted from the file, and frames grouped in the lists an OpenDML file uses.
#test
{
    const Files = ["edited-bottom-up.avi", "edited-no-index.avi", "edited-absolute-index.avi", "edited-record-groups.avi"]
    for file in Files
    {
        var reader = expect Reader.open(videoFixturePath(file))
        Swag.require(reader.width() == 32 and reader.height() == 24)
        Swag.require(reader.frameCount() == 6)
        videoAssertFixtureFrame(expect reader.decodeFrame(0), 0, tolerance: 0)
        videoAssertFixtureFrame(expect reader.decodeFrame(5), 5, tolerance: 0)
        videoAssertFixtureFrame(expect reader.decodeFrame(3), 3, tolerance: 0)
    }
}

// CRC-32 of the FFmpeg RGB24 output, with each frame's rows in Image storage order.
const OpenDmlPictureCrcs = [0x33269741_u32, 0x84AAC5C6, 0xE9D10BBB, 0x30C36689, 0xBFD4183C, 0xEA34FA73]

// The AVI header and `idx1` describe only the first RIFF. The OpenDML index reaches
// the second `movi` list and its record group, and audio follows the same continuation.
#test
{
    let path   = videoFixturePath("synthetic-opendml.avi")
    var reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == 6 and reader.width() == 32 and reader.height() == 24)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    for index in [5_u64, 0, 3, 2, 4, 1]
    {
        let picture = expect reader.decodeFrame(index)
        Swag.require(Hash.Crc32.compute(picture.pixels.toSlice()) == OpenDmlPictureCrcs[index])
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(index), cast(f64, index) / 25, 0.000001))
    }

    Swag.require(reader.audioTrackCount() == 1)
    let audio = unwrap reader.audioTrack(0)
    Swag.require(audio.sampleFrameCount() == 32 and audio.sampleRateHz() == 8_000)
    let pcm = expect audio.readPayload(0, audio.payloadSize())
    Swag.require(Hash.Crc32.compute(pcm.toSlice()) == 0x3DE0907C)

    let bytes  = expect File.readAllBytes(path)
    var source = ByteSource.openMemory(bytes.toSlice())
    var avi:     Avi.Decoder
    let decoder: IDecoder = ref avi
    let info   = expect decoder.open(ref source)
    Swag.require(info.frameCount == 6)

    // The standard indexes mark every raw frame as a keyframe. A frame-list walk marks
    // only the first one, so these flags also distinguish index use from the fallback.
    Swag.require(avi.frames[2].isSync and avi.frames[5].isSync)
}

// Missing or malformed OpenDML indexes fall back to both movie lists. The usable legacy
// `idx1` still only covers the first RIFF and must not hide the continuation.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("synthetic-opendml.avi"))
    let index = Slice.findSubslice(bytes.toSlice(), "indx")
    Swag.require(index < bytes.count and index + 40 <= bytes.count)
    let tag = aviReadU32(bytes.toSlice(), index)
    aviWriteU32(bytes.toSlice(), index, Avi.fourCc('J'_u32, 'U'_u32, 'N'_u32, 'K'_u32))
    var noIndex = expect Reader.openMemory("no-opendml-index.avi", bytes.toSlice())
    Swag.require(noIndex.frameCount() == 6)
    let last = expect noIndex.decodeFrame(5)
    Swag.require(Hash.Crc32.compute(last.pixels.toSlice()) == OpenDmlPictureCrcs[5])
    noIndex.close()

    aviWriteU32(bytes.toSlice(), index, tag)
    let firstReference = index + 8 + 24
    let firstTable     = cast(u64, aviReadU32(bytes.toSlice(), firstReference))
    Swag.require(firstTable + 28 <= bytes.count and aviHasId(bytes.toSlice(), firstTable, "ix00"))

    // Exercise an incomplete superindex, a wide child offset, and a wide standard base.
    for field in [index + 8 + 4, firstReference + 4, firstTable + 8 + 16]
    {
        let original = aviReadU32(bytes.toSlice(), field)
        aviWriteU32(bytes.toSlice(), field, 1)
        var reader = expect Reader.openMemory("bad-opendml-index.avi", bytes.toSlice())
        Swag.require(reader.frameCount() == 6)
        for rank in [3_u64, 5, 2]
        {
            let picture = expect reader.decodeFrame(rank)
            Swag.require(Hash.Crc32.compute(picture.pixels.toSlice()) == OpenDmlPictureCrcs[rank])
        }

        reader.close()
        aviWriteU32(bytes.toSlice(), field, original)
    }
}

// A malformed continuation cannot claim bytes beyond the source.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("synthetic-opendml.avi"))
    let form  = Slice.findSubslice(bytes.toSlice(), "AVIX")
    Swag.require(form >= 8 and form < bytes.count and aviHasId(bytes.toSlice(), form - 8, "RIFF"))
    aviWriteU32(bytes.toSlice(), form - 4, Swag.U32.Max)
    var invalid: Swag.Error
    discard catch Reader.openMemory("truncated-avix.avi", bytes.toSlice()) into invalid
    Swag.require(invalid.value() is InvalidFormatError)
}

// A child chunk must stay inside its `rec ` list even when later records remain inside `movi`.
#test
{
    var bytes       = expect File.readAllBytes(videoFixturePath("edited-record-groups.avi"))
    let raw         = bytes.toSlice()
    var firstRecord = 0_u64
    var foundRecord = false
    while firstRecord + 20 <= raw.count
    {
        if aviHasId(raw, firstRecord, "LIST") and
           aviHasId(raw, firstRecord + 8, "rec ") and
           aviHasId(raw, firstRecord + 12, "00dc")
        {
            foundRecord = true
            break
        }

        firstRecord += 1
    }

    Swag.require(foundRecord)

    let firstRecordSize = cast(u64, aviReadU32(raw, firstRecord + 4))
    let secondRecord    = firstRecord + 8 + firstRecordSize + (firstRecordSize & 1)
    Swag.require(aviHasId(raw, secondRecord, "LIST") and aviHasId(raw, secondRecord + 8, "rec "))
    let secondRecordSize = cast(u64, aviReadU32(raw, secondRecord + 4))
    let secondRecordEnd  = secondRecord + 8 + secondRecordSize + (secondRecordSize & 1)
    let crossingSize     = cast(u32, secondRecordEnd - (firstRecord + 20))
    let sizeOffset       = firstRecord + 16
    bytes[sizeOffset]     = cast(u8, crossingSize & 0xFF)
    bytes[sizeOffset + 1] = cast(u8, (crossingSize >> 8) & 0xFF)
    bytes[sizeOffset + 2] = cast(u8, (crossingSize >> 16) & 0xFF)
    bytes[sizeOffset + 3] = cast(u8, (crossingSize >> 24) & 0xFF)

    var rejected: Swag.Error
    discard catch Reader.openMemory("crossing-record.avi", bytes.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// A frame chunk cannot claim payload bytes beyond the `movi` list that contains it.
#test
{
    var bytes     = expect File.readAllBytes(videoFixturePath("edited-no-index.avi"))
    let raw       = bytes.toSlice()
    var frameList = 0_u64
    while frameList + 4 <= raw.count and not aviHasId(raw, frameList, "movi")
    {
        frameList += 1
    }

    Swag.require(frameList + 12 <= raw.count and aviHasId(raw, frameList + 4, "00dc"))

    let chunkSize = frameList + 8
    bytes[chunkSize]     = 0xFF
    bytes[chunkSize + 1] = 0xFF
    bytes[chunkSize + 2] = 0xFF
    bytes[chunkSize + 3] = 0xFF

    var rejected: Swag.Error
    discard catch Reader.openMemory("oversized-frame.avi", bytes.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// An unusable `idx1` entry falls back to walking the frame list, preserving playable frames.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-rawvideo-bgr24.avi"))
    let raw   = bytes.toSlice()
    var index = 0_u64
    while index + 24 <= raw.count and not aviHasId(raw, index, "idx1")
    {
        index += 1
    }

    Swag.require(index + 24 <= raw.count)

    let firstOffset = index + 16
    for byteIndex in 4_u64
    {
        bytes[firstOffset + byteIndex] = 0xFF
    }

    var reader = expect Reader.openMemory("bad-index.avi", bytes.toSlice())
    Swag.require(reader.frameCount() == 6)
    videoAssertFixtureFrame(expect reader.decodeFrame(5), 5, tolerance: 0)
}

// A valid but incomplete `idx1` must not hide frames still present in the movie list.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-rawvideo-bgr24.avi"))
    let raw   = bytes.toSlice()
    var index = 0_u64
    while index + 8 <= raw.count and not aviHasId(raw, index, "idx1")
    {
        index += 1
    }

    Swag.require(index + 8 <= raw.count and aviReadU32(raw, index + 4) >= 6 * 16)

    bytes.resize(index + 8 + 16)
    bytes[index + 4] = 16
    bytes[index + 5] = 0
    bytes[index + 6] = 0
    bytes[index + 7] = 0
    let riffSize = cast(u32, bytes.count - 8)
    for byteIndex in 4
    {
        bytes[4 + byteIndex] = cast(u8, (riffSize >> cast(u32, (byteIndex * 8))) & 0xFF)
    }

    var reader = expect Reader.openMemory("partial-index.avi", bytes.toSlice())
    Swag.require(reader.frameCount() == 6)
    videoAssertFixtureFrame(expect reader.decodeFrame(5), 5, tolerance: 0)
}

// MPEG-4 I-pictures remain resynchronization points when a valid AVI has no `idx1` chunk.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg4-packed.avi"))
    var index = 0_u64
    while index + 8 <= bytes.count and not aviHasId(bytes.toSlice(), index, "idx1")
    {
        index += 1
    }

    Swag.require(index + 8 <= bytes.count)

    // Keep the media and headers, remove the optional index, and repair the RIFF length.
    bytes.resize(index)
    aviWriteU32(bytes.toSlice(), 4, cast(u32, bytes.count - 8))

    var reader = expect Reader.openMemory("packed-no-index.avi", bytes.toSlice())
    Swag.require(reader.frameCount() == 60)
    Swag.require(reader.syncFrameAt(1) == 28)
    Swag.require(reader.syncFrameAt(31) == 58)

    var frame: Image
    expect reader.decodeFrameInto(ref frame, 58)
    Swag.require(frame.width == 96 and frame.height == 64)
    let reference = expect reader.decodeFrame(28)
    let initial   = expect reader.decodeFrame(0)
    reader.close()

    // MPEG-4 user data can place a VOP marker beyond the first file read window.
    let movieList = Slice.findSubslice(bytes.toSlice(), "movi")
    Swag.require(movieList < bytes.count)
    var chunk = movieList + 4
    for 28
    {
        let size = cast(u64, aviReadU32(bytes.toSlice(), chunk + 4))
        chunk += 8 + size + (size & 1)
    }

    func padHeader(bytes: *Array!{u8}, chunk: u64, userData: [..] const u8)
    {
        let frameSize = aviReadU32(bytes.toSlice(), chunk + 4)
        let payload   = chunk + 8
        const Vop: [4] u8 = [0_u8, 0, 1, 0xB6]
        let vop = Slice.findSubslice(bytes.toSlice()[payload until payload + frameSize], Vop)
        Swag.require(vop < frameSize)
        bytes.insertAt(payload + vop, userData)
        aviWriteU32(bytes.toSlice(), chunk + 4, frameSize + cast(u32, userData.count))
    }

    var userData: Array!{u8}
    userData.resize(2 * ByteSource.WindowSize)
    Memory.set(userData.storage(), 'A', userData.count)
    userData[0] = 0
    userData[1] = 0
    userData[2] = 1
    userData[3] = 0xB2
    padHeader(ref bytes, chunk, userData.toSlice())
    padHeader(ref bytes, movieList + 4, userData.toSlice())
    aviWriteU32(bytes.toSlice(), movieList - 4, cast(u32, bytes.count - movieList))
    aviWriteU32(bytes.toSlice(), 4, cast(u32, bytes.count - 8))

    let path = videoTempPath("avi-vop-window", "avi")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    var file = expect Reader.open(path)
    Swag.require(file.frameCount() == 60 and file.syncFrameAt(1) == 28 and file.syncFrameAt(31) == 58)
    expect file.decodeFrameInto(ref frame, 0)
    Swag.require(Slice.equals(frame.pixels.toSlice(), initial.pixels.toSlice()))
    expect file.decodeFrameInto(ref frame, 28)
    Swag.require(Slice.equals(frame.pixels.toSlice(), reference.pixels.toSlice()))
}

// An AVI's keyframe slot can be followed by B-pictures that appear before the keyframe.
// Every random-access result must match playback, including the final B- and I-pictures.
#test
{
    let path   = videoFixturePath("ffmpeg-mpeg4-packed.avi")
    var linear = expect Reader.open(path)
    let bytes  = expect File.readAllBytes(path)
    var random = expect Reader.openMemory("mpeg4.avi", bytes.toSlice())
    var checksums: [60] u32
    Swag.require(random.frameCount() == checksums.count)

    var image: Image
    for rank in checksums.count
    {
        expect linear.decodeFrameInto(ref image, rank)
        checksums[rank] = Hash.Crc32.compute(image.pixels.toSlice())
    }

    for index in checksums.count
    {
        let rank = checksums.count - index - 1
        expect random.decodeFrameInto(ref image, rank)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == checksums[rank])
    }

    // Skip ahead within and between groups, alternating the two output representations.
    var planes: PlanarFrame
    for rank in [3_u64, 5, 8, 17, 26, 31, 35, 58, 59]
    {
        if rank & 1
        {
            expect random.decodeFramePlanesInto(ref planes, rank)
            planes.view().convertToRgb(ref image)
        }
        else
        {
            expect random.decodeFrameInto(ref image, rank)
        }

        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == checksums[rank])
    }

    // Sync slots name I-pictures for thumbnails, even when those display ranks are B-pictures.
    Swag.require(checksums[28] != checksums[30] and checksums[58] != checksums[59])
    for preview in [ref linear, ref random]
    {
        for moment, index in [0.04_f64, 1.21]
        {
            let key  = expect preview.decodeKeyPicture(moment)
            let rank = index ? 59 : 30
            Swag.require(Hash.Crc32.compute(key.pixels.toSlice()) == checksums[rank])
            expect preview.decodeFrameInto(ref image, rank - 1)
            Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == checksums[rank - 1])
        }
    }
}

// Xvid writes empty AVI slots after the first anchor and packs later B-pictures with a P-picture.
// Keep those slots as holds so the later coded pictures retain their ranks during random access.
#test
{
    let path   = videoFixturePath("ffmpeg-libxvid-packed.avi")
    var linear = expect Reader.open(path)
    var checksums: [24] u32
    Swag.require(linear.frameCount() == checksums.count)

    var frame: PlanarFrame
    for rank in checksums.count
    {
        expect linear.decodeFramePlanesInto(ref frame, rank)
        checksums[rank] = Hash.Crc32.compute(frame.luma.toSlice())
    }

    Swag.require(checksums[0] == checksums[1] and checksums[0] == checksums[2])

    var bytes  = expect File.readAllBytes(path)
    var random = expect Reader.openMemory("xvid.avi", bytes.toSlice())
    for offset in checksums.count
    {
        let rank = checksums.count - offset - 1
        expect random.decodeFramePlanesInto(ref frame, rank)
        Swag.require(Hash.Crc32.compute(frame.luma.toSlice()) == checksums[rank])
    }

    // FFmpeg emits 22 coded pictures. The two holds in AVI offset its later ranks by two.
    expect random.decodeFramePlanesInto(ref frame, 11)
    Swag.require(Math.abs(cast(s32, frame.luma[10 * frame.strideLuma + 10]) - 137) <= 2)
    expect random.decodeFramePlanesInto(ref frame, 23)
    Swag.require(Math.abs(cast(s32, frame.luma[50 * frame.strideLuma + 45]) - 145) <= 2)
    random.close()

    // Some encoders mark a padding VOP as intra. Change just the type of the first padding
    // VOP, preserving its uncoded flag, and let the reader reconstruct the missing index.
    const PaddingSlot = 5_u64
    let movie = Slice.findSubslice(bytes.toSlice(), "movi")
    Swag.require(movie < bytes.count)
    let index = movie + aviReadU32(bytes.toSlice(), movie - 4)
    Swag.require(index + 8 <= bytes.count and aviHasId(bytes.toSlice(), index, "idx1"))
    var slot = movie + 4
    for PaddingSlot
    {
        let size = cast(u64, aviReadU32(bytes.toSlice(), slot + 4))
        slot += 8 + size + (size & 1)
    }

    let codingType = slot + 12
    Swag.require(aviReadU32(bytes.toSlice(), slot + 4) == 6 and (bytes[codingType] >> 6) == 1)
    bytes[codingType] &= 0x3F
    bytes.resize(index)
    aviWriteU32(bytes.toSlice(), 4, cast(u32, bytes.count - 8))

    var unindexed = expect Reader.openMemory("xvid-no-index.avi", bytes.toSlice())
    Swag.require(unindexed.frameCount() == checksums.count)
    Swag.require(unindexed.syncFrameAt(1) == linear.syncFrameAt(1))
    for rank in [PaddingSlot + 3, PaddingSlot, 23_u64, 0_u64]
    {
        expect unindexed.decodeFramePlanesInto(ref frame, rank)
        Swag.require(Hash.Crc32.compute(frame.luma.toSlice()) == checksums[rank])
    }
}

// The packets in B-pictures 1 and 2 contain runs of implicit macroblocks at their ends.
// Seeking back from red frames must reconstruct all of the original blue luma samples.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mpeg4-b-packets.avi"))
    Swag.require(reader.frameCount() == 9)
    var frame: PlanarFrame
    for rank in [8_u64, 1, 7, 2]
    {
        expect reader.decodeFramePlanesInto(ref frame, rank)
        Swag.require(frame.width == 352 and frame.height == 256)
        if rank < 4
        {
            Swag.require(Hash.Crc32.compute(frame.luma.toSlice()) == 0x288A1990)
        }
        else
        {
            Swag.require(frame.luma[136 * frame.strideLuma + 20] == 81)
        }
    }
}

// A frame that carries no payload repeats the picture before it, which is how the container
// holds a stream that pauses at a constant frame rate.
#test
{
    var reader = expect Reader.open(videoFixturePath("edited-dropped-frames.avi"))
    Swag.require(reader.frameCount() == 6)

    // Frames 3 and 4 were emptied, so both show the picture of frame 2. Reading them out of
    // order proves the answer does not depend on what was decoded before.
    videoAssertFixtureFrame(expect reader.decodeFrame(4), 2, tolerance: 0)
    videoAssertFixtureFrame(expect reader.decodeFrame(0), 0, tolerance: 0)
    videoAssertFixtureFrame(expect reader.decodeFrame(3), 2, tolerance: 0)
    videoAssertFixtureFrame(expect reader.decodeFrame(5), 5, tolerance: 0)
}

// Low-delay MPEG-4 pictures keep their AVI order across a backward VOP timestamp.
#test
{
    var reader = expect Reader.open(videoFixturePath("edited-mpeg4-avi-clock.avi"))
    Swag.require(reader.frameCount() == 10)

    // The timestamp steps backward at frame 4. Check both sequential decode and random access.
    var frame: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref frame, index)
        Swag.require(frame.luma[0] == cast(u8, (24 + index * 20)))
    }

    const Seeks: [4] u64 = [5, 3, 4, 9]
    for index in Seeks
    {
        expect reader.decodeFramePlanesInto(ref frame, index)
        Swag.require(frame.luma[0] == cast(u8, (24 + index * 20)))
    }
}

// AVI keeps the time of every video slot, including dropped pictures interleaved with sound.
#test
{
    const Luma: [9] u8 = [24, 24, 24, 24, 44, 64, 84, 104, 124]
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mpeg4-mp3-dropped.avi"))
    Swag.require(reader.frameCount() == Luma.count)
    Swag.require(reader.frameRate() == expect FrameRate.create(8, 1))
    Swag.require(reader.frameTimestamp(4) == 0.5)
    Swag.require(reader.syncFrameAt(1) == 4)
    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Mp3 and sound.sampleRateHz() == 48_000)
    var audible: bool
    expect sound.decodePcm16(0, 11_520, func|ref audible|(samples)
    {
        for sample in samples where sample != 0
        {
            audible = true
        }

        return true
    })
    Swag.require(audible)

    var frame: PlanarFrame
    for index in Luma.count
    {
        expect reader.decodeFramePlanesInto(ref frame, index)
        Swag.require(frame.luma[0] == Luma[index])
    }

    // Seek into the run of empty chunks through the packed-colour entry point as well.
    let first = expect reader.decodeFrame(0)
    discard expect reader.decodeFrame(8)
    let repeated = expect reader.decodeFrame(2)
    Swag.require(Slice.equals(first.pixels.toSlice(), repeated.pixels.toSlice()))
}

// A clip encoded as Motion JPEG reads back as the picture it was built from.
#test
{
    const Size = 32_s32
    let rate = expect FrameRate.create(30, 1)
    var clip = expect Clip.create(Size, Size, rate)
    expect clip.addFrame(videoGrayImage(Size, Size, 90))
    expect clip.addFrame(videoGrayImage(Size, Size, 200))

    let bytes  = expect clip.encodeToBytes("clip.avi")
    var reader = expect Reader.openMemory("clip.avi", bytes.toSlice())
    Swag.require(reader.width() == Size and reader.height() == Size)
    Swag.require(reader.frameRate() == rate)
    Swag.require(reader.frameCount() == 2)
    Swag.require(reader.audioTrackCount() == 0)
    Swag.require(reader.streamFormat().extensions == ".avi")
    Swag.require(Math.isEqualEpsilon(reader.durationInSeconds(), 2.0 / 30.0, 0.0001))

    // Reading the second frame first proves the index, not the order frames were written in.
    videoAssertGray((expect reader.decodeFrame(1)).pixelColor(16, 16), 200, tolerance: 6)
    videoAssertGray((expect reader.decodeFrame(0)).pixelColor(16, 16), 90, tolerance: 6)
}

// The quality of the frames is what the caller asks for, and nothing else about the stream
// changes with it.
#test
{
    let rate = expect FrameRate.create(25, 1)
    var clip = expect Clip.create(64, 48, rate)
    for index in 4_u64
    {
        expect clip.addFrame(videoGrayImage(64, 48, cast(u8, (40 + index * 40))))
    }

    var low: Avi.EncodeOptions
    low.quality = 20
    var high: Avi.EncodeOptions
    high.quality = 100

    let coarse = expect clip.encodeToBytes("coarse.avi", low)
    let fine   = expect clip.encodeToBytes("fine.avi", high)
    Swag.require(coarse.count < fine.count)

    var reader = expect Reader.openMemory("coarse.avi", coarse.toSlice())
    Swag.require(reader.frameCount() == 4)
    videoAssertGray((expect reader.decodeFrame(3)).pixelColor(32, 24), 160, tolerance: 10)
}

// The encoded container is a real AVI file: the totals its header carries are the ones the
// finished stream measured, and they are checked here without this module's own decoder.
#test
{
    let rate = expect FrameRate.create(24, 1)
    var clip = expect Clip.create(8, 4, rate)
    for 3
    {
        expect clip.addFrame(videoGrayImage(8, 4, 64))
    }

    let bytes = expect clip.encodeToBytes("totals.avi")
    let raw   = bytes.toSlice()
    Swag.require(aviHasId(raw, 0, "RIFF") and aviHasId(raw, 8, "AVI "))
    Swag.require(aviHasId(raw, 12, "LIST") and aviHasId(raw, 20, "hdrl"))
    Swag.require(aviHasId(raw, 24, "avih") and aviHasId(raw, 100, "strh") and aviHasId(raw, 164, "strf"))
    Swag.require(aviHasId(raw, 212, "JUNK"))
    let frameList = 20 + cast(u64, aviReadU32(raw, 16))
    Swag.require(aviHasId(raw, frameList, "LIST") and
                 aviHasId(raw, frameList + 8, "movi") and
                 aviHasId(raw, frameList + 12, "00dc"))

    // Everything the header could only know once the last frame landed.
    Swag.require(aviReadU32(raw, 4) == cast(u32, bytes.count) - 8)
    Swag.require(aviReadU32(raw, 48) == 3)       // Frame count of the file header.
    Swag.require(aviReadU32(raw, 64) == 8)       // Frame width of the file header.
    Swag.require(aviReadU32(raw, 68) == 4)       // Frame height of the file header.
    Swag.require(aviReadU32(raw, 128) == 1)      // Rate denominator of the stream header.
    Swag.require(aviReadU32(raw, 132) == 24)     // Rate numerator of the stream header.
    Swag.require(aviReadU32(raw, 140) == 3)      // Frame count of the stream header.

    // The size of the frame list is what places the index right after the last frame.
    let indexStart = frameList + 8 + cast(u64, aviReadU32(raw, frameList + 4))
    Swag.require(aviHasId(raw, indexStart, "idx1"))
    Swag.require(aviReadU32(raw, indexStart + 4) == 3 * 16)
    Swag.require(aviHasId(raw, indexStart + 8, "00dc"))
    Swag.require(aviReadU32(raw, indexStart + 16) == 4)
    Swag.require(indexStart + 8 + 3 * 16 == bytes.count)

    var source = ByteSource.openMemory(raw)
    var avi:     Avi.Decoder
    let decoder: IDecoder = ref avi
    let info   = expect decoder.open(ref source)

    // A frame-list walk flags only the first picture. This checks that the reader used idx1.
    Swag.require(info.frameCount == 3 and avi.frames[2].isSync)
}

// A rollover uses the same stream-relative offsets in a file and in a borrowed buffer.
#test
{
    const Frames = 24_u64
    const Limit  = 6 * 1024_u64

    func writeFrames(writer: *Writer)
    {
        let encoder = cast(*Avi.Encoder, (unwrap writer.encoder).buffer)
        encoder.riffLimit = Limit
        for index in Frames
        {
            expect writer.addFrame(videoGrayImage(17, 13, cast(u8, 20 + index * 8)))
        }

        Swag.require(writer.frameCount() == Frames)
        expect writer.end()
        expect writer.end()
    }

    let path = videoTempPath("avi-opendml-write", "avi")
    defer discard catch File.delete(path)
    let rate = expect FrameRate.create(30_000, 1_001)
    var file = expect Writer.create(path, 17, 13, rate)
    writeFrames(ref file)
    let bytes = expect File.readAllBytes(path)
    let raw   = bytes.toSlice()

    var buffer: ConcatBuffer
    const Prefix = "already written"
    buffer.addBytes(cast([..] const u8, Prefix))
    var memory = expect Writer.createMemory("continued.avi", ref buffer, 17, 13, rate)
    writeFrames(ref memory)
    let output = buffer.toArray()
    Swag.require(Slice.equals(output.toSlice()[until Prefix.count], Prefix))
    Swag.require(Slice.equals(output.toSlice()[Prefix.count until output.count], raw))

    // Count references, validate the RIFF and movie boundaries, and resolve the first packet
    // in every standard index without relying on the module's reader.
    const SuperIndex = 212_u64
    Swag.require(aviHasId(raw, SuperIndex, "indx"))
    let indexes = aviReadU32(raw, SuperIndex + 12)
    Swag.require(indexes >= 3)
    let dmlh = SuperIndex + 8 + cast(u64, aviReadU32(raw, SuperIndex + 4)) + 12
    Swag.require(aviHasId(raw, dmlh, "dmlh") and aviReadU32(raw, dmlh + 8) == Frames)
    Swag.require(aviReadU32(raw, 140) == Frames)

    var riff  = 0_u64
    var count = 0_u64
    for segment in indexes
    {
        Swag.require(aviHasId(raw, riff, "RIFF"))
        Swag.require(aviHasId(raw, riff + 8, segment ? "AVIX" : "AVI "))
        let riffSize = 8 + cast(u64, aviReadU32(raw, riff + 4))
        Swag.require(riffSize <= Limit and riff + riffSize <= raw.count)
        let list = segment ? riff + 12 : 20 + cast(u64, aviReadU32(raw, 16))
        Swag.require(aviHasId(raw, list, "LIST") and aviHasId(raw, list + 8, "movi"))
        let movieEnd  = list + 8 + cast(u64, aviReadU32(raw, list + 4))
        let reference = SuperIndex + 32 + cast(u64, segment) * 16
        let index     = cast(u64, aviReadU32(raw, reference))
        let indexSize = aviReadU32(raw, reference + 8)
        let duration  = aviReadU32(raw, reference + 12)
        Swag.require(aviHasId(raw, index, "ix00") and index + indexSize == movieEnd)
        Swag.require(aviReadU32(raw, index + 4) + 8 == indexSize)
        Swag.require(aviReadU32(raw, index + 12) == duration)
        Swag.require(aviReadU32(raw, index + 20) == list + 8)
        Swag.require(aviReadU32(raw, index + 32) == 12)
        Swag.require(aviReadU32(raw, index + 36) == aviReadU32(raw, list + 16))

        if not segment
        {
            Swag.require(aviReadU32(raw, 48) == duration)
            Swag.require(aviHasId(raw, movieEnd, "idx1"))
            Swag.require(aviReadU32(raw, movieEnd + 4) == duration * 16)
        }

        riff  += riffSize
        count += duration
    }

    Swag.require(riff == raw.count and count == Frames)
    var source = ByteSource.openMemory(raw)
    var avi:     Avi.Decoder
    let decoder: IDecoder = ref avi
    let info   = expect decoder.open(ref source)
    Swag.require(info.frameCount == Frames and avi.frames[Frames - 1].isSync)

    var reader = expect Reader.open(path)
    Swag.require(reader.frameRate() == rate and reader.frameCount() == Frames)
    for index in [23_u64, 0, 17, 2, 11, 1]
    {
        let picture = expect reader.decodeFrame(index)
        videoAssertGray(picture.pixelColor(8, 6), cast(u8, 20 + index * 8), tolerance: 6)
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(index), cast(f64, index * 1_001) / 30_000, 0.000001))
    }
}

// A rejected submission leaves the previous bytes and frame count intact. Writer.end
// re-raises the rejection because invalidating a partially written stream is its contract.
#test
{
    let rate = expect FrameRate.create(25, 1)
    for limit in 3
    {
        var buffer: ConcatBuffer
        var writer  = expect Writer.createMemory("limited.avi", ref buffer, 8, 8, rate)
        let picture = videoGrayImage(8, 8, 80)
        expect writer.addFrame(picture)

        let encoder = cast(*Avi.Encoder, (unwrap writer.encoder).buffer)
        switch limit
        {
        case 0:
            encoder.riffLimit = 100

        case 1:
            encoder.riffLimit       = writer.sink.position() + 100
            encoder.standardIndexes = 255

        case 2:
            encoder.frames = Swag.U32.Max
        }

        let before = buffer.toArray()
        var rejected: Swag.Error
        discard catch writer.addFrame(picture) into rejected
        Swag.require(rejected.value() is UnsupportedFormatError and writer.frameCount() == 1)
        let after = buffer.toArray()
        Swag.require(Slice.equals(after.toSlice(), before.toSlice()))
        discard catch writer.end() into rejected
        Swag.require(rejected.value() is UnsupportedFormatError)
    }
}

// The approximate `avih` frame period stays representable at the ends of the stream-rate range.
#test
{
    var slowBuffer: ConcatBuffer
    let slowRate   = expect FrameRate.create(1, 4_295)
    var slowWriter = expect Writer.createMemory("slow.avi", ref slowBuffer, 2, 2, slowRate)
    expect slowWriter.addFrame(videoGrayImage(2, 2, 80))
    expect slowWriter.end()
    let slowBytes = slowBuffer.toArray()
    let slow      = slowBytes.toSlice()
    Swag.require(aviReadU32(slow, 32) == Swag.U32.Max)
    Swag.require(aviReadU32(slow, 128) == 4_295 and aviReadU32(slow, 132) == 1)

    var fastBuffer: ConcatBuffer
    let fastRate   = expect FrameRate.create(Swag.U32.Max, 1)
    var fastWriter = expect Writer.createMemory("fast.avi", ref fastBuffer, 2, 2, fastRate)
    expect fastWriter.addFrame(videoGrayImage(2, 2, 80))
    expect fastWriter.end()
    let fastBytes = fastBuffer.toArray()
    let fast      = fastBytes.toSlice()
    Swag.require(aviReadU32(fast, 32) == 1)
    Swag.require(aviReadU32(fast, 128) == 1 and aviReadU32(fast, 132) == Swag.U32.Max)
}

// Finalizing an AVI without video frames is rejected before writing its empty index.
#test
{
    var buffer: ConcatBuffer
    let rate   = expect FrameRate.create(24, 1)
    var writer = expect Writer.createMemory("empty.avi", ref buffer, 2, 2, rate)
    let opened = buffer.toArray()

    var rejected: Swag.Error
    discard catch writer.end() into rejected
    Swag.require(rejected.value() is BadParameterError)
    let finalized = buffer.toArray()
    Swag.require(Slice.equals(finalized.toSlice(), opened.toSlice()))
}

// A failed frame write ends the writer before its partial AVI index can be used by end().
#test
{
    var buffer: ConcatBuffer
    let rate   = expect FrameRate.create(24, 1)
    var writer = expect Writer.createMemory("failed-frame.avi", ref buffer, 2, 2, rate)
    expect writer.sink.close()

    let frame = videoGrayImage(2, 2, 96)
    var rejected: Swag.Error
    discard catch writer.addFrame(frame) into rejected
    Swag.require(rejected.value() is BadParameterError and writer.frameCount() == 0)

    var repeated: Swag.Error
    discard catch writer.end() into repeated
    Swag.require(repeated.value() is BadParameterError)
    discard catch writer.addFrame(frame) into repeated
    Swag.require(repeated.value() is BadParameterError)
}

// A stream written to a file reads back through the file-backed sink, which is the path where
// the header totals are rewritten in place rather than in memory.
#test
{
    let fileName = videoTempPath("avi-roundtrip", "avi")
    defer discard catch File.delete(fileName)

    let rate = expect FrameRate.create(12, 1)
    var clip = expect Clip.create(8, 8, rate)
    expect clip.addFrame(videoGrayImage(8, 8, 32))
    expect clip.addFrame(videoGrayImage(8, 8, 128))
    expect clip.addFrame(videoGrayImage(8, 8, 224))
    expect clip.save(fileName)

    var reader = expect Reader.open(fileName)
    Swag.require(reader.sourcePath() == fileName.toString())
    Swag.require(reader.frameCount() == 3 and reader.width() == 8 and reader.height() == 8)

    var frame: Image
    expect reader.decodeFrameInto(ref frame, 2)
    videoAssertGray(frame.pixelColor(4, 4), 224, tolerance: 10)

    // Decoding into the same image reuses its storage instead of allocating another frame.
    let storage = frame.pixels.buffer
    expect reader.decodeFrameInto(ref frame, 0)
    videoAssertGray(frame.pixelColor(4, 4), 32, tolerance: 10)
    Swag.require(frame.pixels.buffer == storage)

    reader.close()
    Swag.require(not reader.isOpen())
}

#test
{
    var notRiffOutcome: Swag.Error
    discard catch Reader.openMemory("bad.avi", "not a riff file at all") into notRiffOutcome
    let notRiff = notRiffOutcome.value()
    var notAviOutcome: Swag.Error
    discard catch Reader.openMemory("bad.avi", "RIFFsizeWAVEfmt ") into notAviOutcome
    let notAvi = notAviOutcome.value()
    Swag.require((notRiff is InvalidFormatError))
    Swag.require((notAvi is InvalidFormatError))

    // A container this module reads, truncated to its headers, has no frame to decode.
    var whole = expect File.readAllBytes(videoFixturePath("ffmpeg-rawvideo-bgr24.avi"))
    var truncatedOutcome: Swag.Error
    discard catch Reader.openMemory("short.avi", whole.toSlice()[0 until 2048]) into truncatedOutcome
    let truncated = truncatedOutcome.value()
    Swag.require(truncated != null)
}

// Returns the little-endian 32-bit value the container stores at `offset`.
func aviReadU32(bytes: [..] const u8, offset: u64)->u32
{
    var result = 0_u32
    for shift in 4
    {
        result |= cast(u32, bytes[offset + cast(u64, shift)]) << cast(u32, (shift * 8))
    }

    return result
}

func aviWriteU32(bytes: [..] u8, offset: u64, value: u32)
{
    for index in 4_u64
    {
        bytes[offset + index] = cast(u8, (value >> cast(u32, index * 8)) & 0xFF)
    }
}

// Reports whether the four characters of `id` sit at `offset`.
func aviHasId(bytes: [..] const u8, offset: u64, id: string)->bool
{
    for index in 4 where bytes[offset + cast(u64, index)] != id[index]
    {
        return false
    }

    return true
}
