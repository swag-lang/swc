#global private

using Core, Core.Errors, Pixel

// An empty Y4M stream cannot be opened by the matching decoder, so ending one must fail.
#test
{
    let rate   = expect FrameRate.create(25, 1)
    var bytes: ConcatBuffer
    var writer = expect Writer.createMemory("empty.y4m", ref bytes, 2, 2, rate)

    var emptyOutcome: Swag.Error
    discard catch writer.end() into emptyOutcome
    Swag.require((emptyOutcome.value() is BadParameterError))
}

func y4mAspectBytes(aspect: string)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, Format.toString("YUV4MPEG2 W8 H4 F1:1 Ip A% C444\nFRAME\n", aspect).toString()))
    result.resize(result.count + 96)
    return result
}

// A production Y4M fixture exercises the common 4:2:0 JPEG chroma layout through the
// streaming reader.
#test
{
    var reader = expect Reader.open(videoFixturePath("rav1e-c420jpeg.y4m"))
    Swag.require(reader.width() == 64 and reader.height() == 64)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    Swag.require(reader.frameCount() == 5)
    Swag.require(reader.streamFormat().extensions == ".y4m")

    let first = expect reader.decodeFrame(0)
    let last  = expect reader.decodeFrame(4)
    Swag.require(first.isValid() and last.isValid())
    videoAssertColor(first.pixelColor(0, 0), 36, 41, 53, tolerance: 0)
    videoAssertColor(first.pixelColor(32, 32), 173, 218, 253, tolerance: 0)
    Swag.require(last.pixelColor(0, 0) != last.pixelColor(32, 32))
}

// YUV4MPEG2 sample aspect tags affect display geometry without changing frame storage.
#test
{
    var nonSquareBytes = y4mAspectBytes("2:1")
    var nonSquare      = expect Reader.openMemory("aspect.y4m", nonSquareBytes.toSlice())
    Swag.require(nonSquare.width() == 8 and nonSquare.height() == 4)
    Swag.require(nonSquare.displayWidth() == 16 and nonSquare.displayHeight() == 4)

    var squareBytes = y4mAspectBytes("1:1")
    var square      = expect Reader.openMemory("square.y4m", squareBytes.toSlice())
    Swag.require(square.displayWidth() == 8 and square.displayHeight() == 4)
    var absentBytes = y4mAspectBytes("0:0")
    var absent      = expect Reader.openMemory("absent.y4m", absentBytes.toSlice())
    Swag.require(absent.displayWidth() == 8 and absent.displayHeight() == 4)

    var overflowBytes = y4mAspectBytes("4294967295:1")
    var overflow      = expect Reader.openMemory("overflow.y4m", overflowBytes.toSlice())
    Swag.require(overflow.streamInfo().displayWidth == 0 and overflow.streamInfo().displayHeight == 0)

    const Invalid = ["A", "A2", "A2:1:1", "A0:1", "A1:0"]
    for aspect in Invalid
    {
        let text = Format.toString("YUV4MPEG2 W8 H4 F1:1 Ip % C444\n", aspect)
        var error: Swag.Error
        discard catch Reader.openMemory("invalid.y4m", text.toSlice()) into error
        Swag.require(error.value() is InvalidFormatError)
    }
}

// The plane layouts a real encoder writes, read from streams ffmpeg produced.
#test
{
    const Files = ["ffmpeg-c422.y4m", "ffmpeg-c444.y4m", "ffmpeg-ntsc-c420.y4m"]
    for file in Files
    {
        var reader = expect Reader.open(videoFixturePath(file))
        Swag.require(reader.width() == 32 and reader.height() == 24)
        Swag.require(reader.frameCount() == 3)

        var frame: Image
        for index in 3_u64
        {
            expect reader.decodeFrameInto(ref frame, index)
            videoAssertFixtureFrame(frame, index, tolerance: 4)
        }
    }

    // A broadcast rate stays a ratio, and never becomes 29.97.
    var broadcast = expect Reader.open(videoFixturePath("ffmpeg-ntsc-c420.y4m"))
    Swag.require(broadcast.frameRate() == expect FrameRate.create(30_000, 1_001))

    // A monochrome stream keeps the luma of each quadrant and loses its colour. This one also
    // carries the full-range tag, which is the other conversion the decoder implements.
    var mono = expect Reader.open(videoFixturePath("ffmpeg-mono.y4m"))
    Swag.require(mono.width() == 32 and mono.height() == 24 and mono.frameCount() == 3)
    for index in 3_u64
    {
        videoAssertFixtureLumaFrame(expect mono.decodeFrame(index), index, tolerance: 4)
    }
}

func checkY4mPlanes(file: string, chromaShift: s32, fullHeight, mono: bool, reference: Hash.Sha256.Digest)
{
    var reader = expect Reader.open(videoFixturePath(file))
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == 3)

    var picture: PlanarFrame
    var hash:    Hash.Sha256
    hash.reset()
    for index in [2_u64, 0, 1]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.isValid() and picture.width == 32 and picture.height == 24)
        Swag.require(picture.chromaShift == chromaShift and picture.fullHeightChroma == fullHeight)
        Swag.require(picture.matrix == .Bt601 and picture.studioRange == not mono)
        Swag.require(picture.strideLuma == 32 and picture.strideChroma == (32_u32 >> chromaShift))
        hash.update(picture.luma.toSlice())
        if mono
        {
            for sample in picture.chromaB.toSlice()
            {
                Swag.require(sample == 128)
            }

            for sample in picture.chromaR.toSlice()
            {
                Swag.require(sample == 128)
            }

            // The caller can change its own buffers before decoding the next frame.
            picture.chromaB[0] = 0
            picture.chromaR[0] = 255
        }
        else
        {
            hash.update(picture.chromaB.toSlice())
            hash.update(picture.chromaR.toSlice())
        }
    }

    let actual = hash.finalize()
    for value, word in reference
    {
        Swag.require(actual[word] == value)
    }
}

// FFmpeg 9.1 raw samples in display ranks 2, 0, and 1, with only Y for mono.
#test
{
    checkY4mPlanes("ffmpeg-ntsc-c420.y4m", 1, false, false, [0xADA2527F, 0x37EDF9F9, 0xFFF3A519, 0x8C549F2B, 0x23D638DC, 0xB2CD4CFA, 0xBF4E6925, 0x84408E5C])
    checkY4mPlanes("ffmpeg-c422.y4m", 1, true, false, [0x58279C83, 0x4D2265E8, 0xCE75FA53, 0x59C95588, 0x20BC7FEC, 0x9FD4F260, 0x87D2C73B, 0x31739078])
    checkY4mPlanes("ffmpeg-c444.y4m", 0, false, false, [0xAF0E5221, 0x58EFA3E5, 0xD4376E74, 0x40AB200A, 0x58B7F2B6, 0x5173174D, 0xCE336B78, 0x22DB2AB8])
    checkY4mPlanes("ffmpeg-mono.y4m", 1, false, true, [0x613257C2, 0xEBF57B71, 0xFEDA1606, 0x9DC75C08, 0xF379465B, 0xC26AF0FE, 0xECFF067C, 0x391C78CF])
}

// A 3x3 picture carries two chroma samples on each row in 4:2:2, including both odd edges.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "YUV4MPEG2 W3 H3 F1:1 Ip A2:1 C422 XCOLORRANGE=FULL\nFRAME\n"))
    const Y:  [9] u8 = [0, 16, 32, 48, 64, 96, 128, 192, 255]
    const Cb: [6] u8 = [0, 8, 16, 24, 32, 40]
    const Cr: [6] u8 = [255, 247, 239, 231, 223, 215]
    bytes.add(Y)
    bytes.add(Cb)
    bytes.add(Cr)

    var reader = expect Reader.openMemory("odd-422.y4m", bytes.toSlice())
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
    Swag.require(reader.displayWidth() == 6 and reader.displayHeight() == 3)
    Swag.require(picture.isValid() and picture.width == 3 and picture.height == 3)
    Swag.require(picture.strideLuma == 3 and picture.strideChroma == 2 and picture.chromaHeight() == 3)
    Swag.require(picture.matrix == .Bt601 and not picture.studioRange)
    Swag.require(Memory.compare(picture.luma.storage(), ref Y[0], Y.count) == 0)
    Swag.require(Memory.compare(picture.chromaB.storage(), ref Cb[0], Cb.count) == 0)
    Swag.require(Memory.compare(picture.chromaR.storage(), ref Cr[0], Cr.count) == 0)
}

// Two sequences of the standard research corpus, which are what this format is used for.
//
// Neither carries a chroma tag, so both exercise the implicit 4:2:0 default of the
// specification, and both declare a non-square pixel aspect ratio the decoder must ignore
// rather than refuse. The expected colours come from decoding the same files with ffmpeg.
#test
{
    var claire = expect Reader.open(videoFixturePath("xiph-claire-qcif.y4m"))
    Swag.require(claire.width() == 176 and claire.height() == 144)
    Swag.require(claire.frameCount() == 30)
    Swag.require(claire.frameRate() == expect FrameRate.create(6_000, 1_001))

    var frame: Image
    expect claire.decodeFrameInto(ref frame, 0)
    videoAssertColor(frame.pixelColor(44, 36), 101, 140, 166, tolerance: 4)
    expect claire.decodeFrameInto(ref frame, 29)
    videoAssertColor(frame.pixelColor(88, 72), 195, 146, 81, tolerance: 4)
    videoAssertColor(frame.pixelColor(132, 108), 0, 4, 109, tolerance: 4)

    var bus = expect Reader.open(videoFixturePath("xiph-bus-qcif-15fps.y4m"))
    Swag.require(bus.width() == 176 and bus.height() == 144)
    Swag.require(bus.frameCount() == 75)
    Swag.require(bus.frameRate() == expect FrameRate.create(15, 1))
    Swag.require(Math.isEqualEpsilon(bus.durationInSeconds(), 5.0, 0.0001))

    // Reading the last frame first, then the first, proves the computed offsets rather than a
    // decoder that only ever walks forward.
    expect bus.decodeFrameInto(ref frame, 74)
    videoAssertColor(frame.pixelColor(88, 72), 108, 103, 100, tolerance: 4)
    expect bus.decodeFrameInto(ref frame, 0)
    videoAssertColor(frame.pixelColor(44, 36), 23, 25, 20, tolerance: 4)
}

// The specification's implicit 4:2:0 default and its named spellings all describe one layout,
// which no encoder writes four ways, so the header is stated here instead.
#test
{
    const Modes = ["", " C420", " C420mpeg2", " C420paldv"]
    for mode in Modes
    {
        var bytes: Array!{u8}
        bytes.add(cast([..] const u8, Format.toString("YUV4MPEG2 W2 H2 F1:1 Ip%\nFRAME\n", mode).toString()))
        bytes.add([81_u8, 81, 81, 81, 90, 240])
        var reader = expect Reader.openMemory("subsampled.y4m", bytes.toSlice())
        var picture: PlanarFrame
        expect reader.decodeFramePlanesInto(ref picture, 0)
        Swag.require(picture.chromaShift == 1 and picture.chromaHeight() == 1)
        Swag.require(picture.luma[3] == 81 and picture.chromaB[0] == 90 and picture.chromaR[0] == 240)
        let frame = expect reader.decodeFrame(0)
        videoAssertColor(frame.pixelColor(1, 1), 255, 0, 0, tolerance: 0)
    }
}

#test
{
    let rate = expect FrameRate.create(30_000, 1_001)
    Swag.require(rate.numerator() == 30_000)
    Swag.require(rate.denominator() == 1_001)
    Swag.require(rate.framesPerSecond() > 29.97 and rate.framesPerSecond() < 29.971)

    var zeroNumeratorOutcome: Swag.Error
    discard catch FrameRate.create(0, 1) into zeroNumeratorOutcome
    let zeroNumerator = zeroNumeratorOutcome.value()
    var zeroDenominatorOutcome: Swag.Error
    discard catch FrameRate.create(1, 0) into zeroDenominatorOutcome
    let zeroDenominator = zeroDenominatorOutcome.value()
    Swag.require((zeroNumerator is BadParameterError))
    Swag.require((zeroDenominator is BadParameterError))
}

#test
{
    const FullRangeRed = "YUV4MPEG2 W1 H1 F1:1 Ip A0:0 C444 XYSCSS=444 XCOLORRANGE=FULL\nFRAME\n"
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, FullRangeRed))
    bytes.add([76_u8, 85, 255])
    var reader = expect Reader.openMemory("full-range.y4m", bytes.toSlice())
    let frame  = expect reader.decodeFrame(0)
    videoAssertColor(frame.pixelColor(0, 0), 255, 0, 0)
}

// C411 stores one chroma pair for each four horizontal luma samples.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "YUV4MPEG2 W8 H1 F1:1 Ip C411\nFRAME\n"))
    bytes.add([81_u8, 81, 81, 81, 41, 41, 41, 41, 90, 240, 240, 110])
    var reader = expect Reader.openMemory("4:1:1.y4m", bytes.toSlice())
    Swag.require(not reader.hasPlanarFrames())
    var picture:     PlanarFrame
    var unsupported: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref picture, 0) into unsupported
    Swag.require(unsupported.value() is UnsupportedFormatError)
    let frame = expect reader.decodeFrame(0)
    videoAssertColor(frame.pixelColor(1, 0), 255, 0, 0, tolerance: 0)
    videoAssertColor(frame.pixelColor(6, 0), 0, 0, 255, tolerance: 0)
}

// The last column and row keep their own chroma sample in an odd 4:2:0 picture.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "YUV4MPEG2 W9 H3 F1:1 Ip C420jpeg\nFRAME\n"))
    for 27
    {
        bytes.add(128)
    }

    bytes.add([16_u8, 240, 16, 240, 16, 240, 16, 240, 16, 240])
    for 10
    {
        bytes.add(128)
    }

    var reader  = expect Reader.openMemory("odd-420.y4m", bytes.toSlice())
    let picture = expect reader.decodeFrame(0)
    Swag.require(picture.pixelFormat == .RGB8 and picture.width == 9 and picture.height == 3)
    for row in 3_u64
    {
        for column in 9_u64
        {
            let offset = ((2 - row) * 9 + column) * 3
            let low    = (column / 2) % 2 == row / 2
            Swag.require(picture.pixels[offset] == 130)
            Swag.require(picture.pixels[offset + 1] == (low ? 174 : 87))
            Swag.require(picture.pixels[offset + 2] == (low ? 0 : 255))
        }
    }
}

// A frame marker may carry per-frame parameters. They move every payload that follows, so the
// stream is walked instead of being addressed, and its frame count is reported as unknown.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "YUV4MPEG2 W1 H1 F1:1 Ip C444\n"))
    bytes.add(cast([..] const u8, "FRAME Xsomething\n"))
    bytes.add([81_u8, 90, 240])
    bytes.add(cast([..] const u8, "FRAME\n"))
    bytes.add([145_u8, 54, 34])

    var reader = expect Reader.openMemory("parameters.y4m", bytes.toSlice())
    Swag.require(not reader.frameCount())
    Swag.require(reader.durationInSeconds() == 0)

    let red = expect reader.decodeFrame(0)
    videoAssertColor(red.pixelColor(0, 0), 255, 0, 0)

    let green = expect reader.decodeFrame(1)
    videoAssertColor(green.pixelColor(0, 0), 0, 255, 0)

    // Reading a stream with an unknown length ends by failing, not by returning a frame.
    var endOfStreamOutcome: Swag.Error
    discard catch reader.decodeFrame(2) into endOfStreamOutcome
    let endOfStream = endOfStreamOutcome.value()
    Swag.require(endOfStream != null)

    // Seeking backwards rewinds and walks forward again.
    let again = expect reader.decodeFrame(0)
    videoAssertColor(again.pixelColor(0, 0), 255, 0, 0)
}

// Variable marker lengths can cancel out, so matching file size and the final marker alone
// does not prove that every frame has the first marker's stride.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "YUV4MPEG2 W1 H1 F1:1 Ip C444\n"))

    bytes.add(cast([..] const u8, "FRAME \n"))
    bytes.add([81_u8, 90, 240])
    bytes.add(cast([..] const u8, "FRAME X\n"))
    bytes.add([145_u8, 54, 34])
    bytes.add(cast([..] const u8, "FRAME\n"))
    bytes.add([41_u8, 255, 107])
    bytes.add(cast([..] const u8, "FRAME \n"))
    bytes.add([210_u8, 16, 146])

    var reader = expect Reader.openMemory("compensating-markers.y4m", bytes.toSlice())
    Swag.require(not reader.frameCount())
    let red    = expect reader.decodeFrame(0)
    let green  = expect reader.decodeFrame(1)
    let blue   = expect reader.decodeFrame(2)
    let yellow = expect reader.decodeFrame(3)
    videoAssertColor(red.pixelColor(0, 0), 255, 0, 0)
    videoAssertColor(green.pixelColor(0, 0), 0, 255, 0)
    videoAssertColor(blue.pixelColor(0, 0), 0, 0, 255)
    videoAssertColor(yellow.pixelColor(0, 0), 255, 255, 0)

    // The sequential fallback also repositions correctly for a backward request.
    let first = expect reader.decodeFrame(0)
    videoAssertColor(first.pixelColor(0, 0), 255, 0, 0)
}

// A read that fails part way through a frame leaves the source between two of them. The next
// decode must reposition rather than continue from there, whether it asks for the frame that
// failed or for another one.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "YUV4MPEG2 W1 H1 F1:1 Ip C444\n"))
    bytes.add(cast([..] const u8, "FRAME\n"))
    bytes.add([81_u8, 90, 240])
    bytes.add(cast([..] const u8, "FRAME\n"))
    bytes.add([145_u8, 54])

    // The truncated tail is not a frame, and the stream no longer tiles, so it is walked.
    var reader = expect Reader.openMemory("truncated.y4m", bytes.toSlice())
    Swag.require(not reader.frameCount())

    let red = expect reader.decodeFrame(0)
    videoAssertColor(red.pixelColor(0, 0), 255, 0, 0)

    var truncatedOutcome: Swag.Error
    discard catch reader.decodeFrame(1) into truncatedOutcome
    let truncated = truncatedOutcome.value()
    var truncatedAgainOutcome: Swag.Error
    discard catch reader.decodeFrame(1) into truncatedAgainOutcome
    let truncatedAgain = truncatedAgainOutcome.value()
    Swag.require((truncated is InvalidFormatError))
    Swag.require((truncatedAgain is InvalidFormatError))

    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
    Swag.require(picture.luma[0] == 81 and picture.chromaB[0] == 90 and picture.chromaR[0] == 240)

    // The planar read also resets the cursor after failure, so an RGB seek may follow it.
    var truncatedPlanes: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref picture, 1) into truncatedPlanes
    Swag.require(truncatedPlanes.value() is InvalidFormatError)
    let again = expect reader.decodeFrame(0)
    videoAssertColor(again.pixelColor(0, 0), 255, 0, 0)
}

// The first encoded frame is specified byte for byte, independently of this module's decoder.
#test
{
    let rate  = expect FrameRate.create(25, 1)
    var clip  = expect Clip.create(2, 1, rate)
    let frame = videoTestImage(2, 1, [0_u8, 0, 0, 255, 255, 255])
    expect clip.addFrame(frame)

    let encoded = expect clip.encodeToBytes("sample.y4m")
    let header  = "YUV4MPEG2 W2 H1 F25:1 Ip A0:0 C444 XYSCSS=444 XCOLORRANGE=LIMITED\nFRAME\n"
    Swag.require(encoded.count == header.count + 6)
    Swag.require(Swag.makeString(encoded.buffer, header.count) == header)
    let payload = encoded.toSlice()[header.count until encoded.count]
    const ExpectedPayload: [6] u8 = [16, 235, 128, 128, 128, 128]
    for value, index in ExpectedPayload
    {
        Swag.require(payload[index] == value)
    }
}

#test
{
    let rate   = expect FrameRate.create(24, 1)
    var source = expect Clip.create(2, 2, rate)

    // Pixel storage is bottom-up. The two rows differ so the codec also proves Y4M's top-down
    // scan order instead of only preserving a flat color.
    let first = videoTestImage(2, 2, [0_u8, 0, 255, 255, 255, 255,
                                      255, 0, 0, 0, 255, 0])
    let second = videoTestImage(2, 2, [255_u8, 255, 0, 0, 255, 255,
                                       255, 0, 255, 16, 24, 32])
    expect source.addFrame(first)
    expect source.addFrame(second)
    Swag.require(source.frameCount() == 2)
    Swag.require((expect source.frame(1)).pixelColor(1, 0) == second.pixelColor(1, 0))

    let bytes   = expect source.encodeToBytes("roundtrip.y4m")
    var decoded = expect Reader.openMemory("roundtrip.y4m", bytes.toSlice())
    Swag.require(decoded.isOpen())
    Swag.require(decoded.width() == 2 and decoded.height() == 2)
    Swag.require(decoded.frameCount() == 2)
    Swag.require(decoded.durationInSeconds() == 2.0 / 24.0)

    let frame0 = expect decoded.decodeFrame(0)
    let frame1 = expect decoded.decodeFrame(1)
    videoAssertColor(frame0.pixelColor(0, 0), 255, 0, 0)
    videoAssertColor(frame0.pixelColor(1, 0), 0, 255, 0)
    videoAssertColor(frame0.pixelColor(0, 1), 0, 0, 255)
    videoAssertColor(frame0.pixelColor(1, 1), 255, 255, 255)
    videoAssertColor(frame1.pixelColor(1, 0), 16, 24, 32)
}

// The writer can select standard 4:1:1, 4:2:0, and 4:2:2 output layouts and advertises their sampling.
#test
{
    let rate   = expect FrameRate.create(25, 1)
    var source = expect Clip.create(2, 2, rate)
    expect source.addFrame(videoTestImage(2, 2, [255_u8, 0, 0, 0, 255, 0,
                                                 0, 0, 255, 255, 255, 255]))

    let full       = expect source.encodeToBytes("full.y4m")
    let fullHeader = "YUV4MPEG2 W2 H2 F25:1 Ip A0:0 C444 XYSCSS=444 XCOLORRANGE=LIMITED\nFRAME\n"
    Swag.require(Swag.makeString(full.buffer, fullHeader.count) == fullHeader)
    let fullPayload = full.toSlice()[fullHeader.count until full.count]

    let options420    = Y4m.EncodeOptions{chroma: .Yuv420}
    let subsampled420 = expect source.encodeToBytes("420.y4m", options420)
    let header420     = "YUV4MPEG2 W2 H2 F25:1 Ip A0:0 C420jpeg XYSCSS=420JPEG XCOLORRANGE=LIMITED\nFRAME\n"
    Swag.require(Swag.makeString(subsampled420.buffer, header420.count) == header420)
    Swag.require(subsampled420.count == header420.count + 6)
    let payload420 = subsampled420.toSlice()[header420.count until subsampled420.count]
    for index in 4_u64
    {
        Swag.require(payload420[index] == fullPayload[index])
    }

    let meanU = (cast(u32, fullPayload[4]) + fullPayload[5] + fullPayload[6] + fullPayload[7] + 2) / 4
    let meanV = (cast(u32, fullPayload[8]) + fullPayload[9] + fullPayload[10] + fullPayload[11] + 2) / 4
    Swag.require(payload420[4] == meanU and payload420[5] == meanV)
    var reader420 = expect Reader.openMemory("420.y4m", subsampled420.toSlice())
    Swag.require(reader420.frameCount() == 1 and expect reader420.decodeFrame(0).isValid())

    let options422    = Y4m.EncodeOptions{chroma: .Yuv422}
    let subsampled422 = expect source.encodeToBytes("422.y4m", options422)
    let header422     = "YUV4MPEG2 W2 H2 F25:1 Ip A0:0 C422 XYSCSS=422 XCOLORRANGE=LIMITED\nFRAME\n"
    Swag.require(Swag.makeString(subsampled422.buffer, header422.count) == header422)
    Swag.require(subsampled422.count == header422.count + 8)
    let payload422 = subsampled422.toSlice()[header422.count until subsampled422.count]
    for row in 2_u64
    {
        let fullChroma    = row * 2
        let reducedChroma = 4 + row
        let meanRowU      = (cast(u32, fullPayload[4 + fullChroma]) + fullPayload[5 + fullChroma] + 1) / 2
        let meanRowV      = (cast(u32, fullPayload[8 + fullChroma]) + fullPayload[9 + fullChroma] + 1) / 2
        Swag.require(payload422[reducedChroma] == meanRowU and
                     payload422[reducedChroma + 2] == meanRowV)
    }

    var reader422 = expect Reader.openMemory("422.y4m", subsampled422.toSlice())
    Swag.require(reader422.frameCount() == 1 and expect reader422.decodeFrame(0).isValid())

    var source411 = expect Clip.create(8, 1, rate)
    expect source411.addFrame(videoTestImage(8, 1, [255_u8, 0, 0, 255, 0, 0, 255, 0, 0,
                                                    255, 0, 0, 0, 0, 255, 0, 0, 255,
                                                    0, 0, 255, 0, 0, 255]))
    let options411    = Y4m.EncodeOptions{chroma: .Yuv411}
    let subsampled411 = expect source411.encodeToBytes("411.y4m", options411)
    let header411     = "YUV4MPEG2 W8 H1 F25:1 Ip A0:0 C411 XYSCSS=411 XCOLORRANGE=LIMITED\nFRAME\n"
    Swag.require(Swag.makeString(subsampled411.buffer, header411.count) == header411)
    Swag.require(subsampled411.count == header411.count + 12)
    let payload411 = subsampled411.toSlice()[header411.count until subsampled411.count]
    Swag.require(payload411[0] == 82 and payload411[4] == 41)
    Swag.require(payload411[8] == 90 and payload411[9] == 240)
    Swag.require(payload411[10] == 240 and payload411[11] == 110)
    var reader411  = expect Reader.openMemory("411.y4m", subsampled411.toSlice())
    let decoded411 = expect reader411.decodeFrame(0)
    videoAssertColor(decoded411.pixelColor(1, 0), 255, 0, 0, tolerance: 2)
    videoAssertColor(decoded411.pixelColor(6, 0), 0, 0, 255, tolerance: 0)

    var oddWidth = expect Clip.create(1, 2, rate)
    expect oddWidth.addFrame(videoTestImage(1, 2, [0_u8, 0, 0, 255, 255, 255]))
    var invalidOutcome: Swag.Error
    discard catch oddWidth.encodeToBytes("invalid.y4m", options422) into invalidOutcome
    Swag.require((invalidOutcome.value() is BadParameterError))

    var invalid411Width = expect Clip.create(6, 1, rate)
    expect invalid411Width.addFrame(videoTestImage(6, 1, [0_u8, 0, 0, 255, 255, 255,
                                                          0, 0, 0, 255, 255, 255,
                                                          0, 0, 0, 255, 255, 255]))
    var invalid411Outcome: Swag.Error
    discard catch invalid411Width.encodeToBytes("invalid-411.y4m", options411) into invalid411Outcome
    Swag.require((invalid411Outcome.value() is BadParameterError))
}

// A four-pixel RGB24 row fits exactly in the packed C411 tail.
#test
{
    const Pixels   = [255_u8, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]
    const Expected = [82_u8, 144, 41, 235, 128, 128]
    let rate = expect FrameRate.create(25, 1)
    var clip = expect Clip.create(4, 1, rate)
    expect clip.addFrame(videoTestImage(4, 1, Pixels))
    let bytes = expect clip.encodeToBytes("411-tail.y4m", Y4m.EncodeOptions{.Yuv411})
    Swag.require(Slice.equals(bytes.toSlice()[bytes.count - 6 until bytes.count], Expected))
}

// All packed RGB orders and alpha values must agree across the SIMD groups and scalar tail.
#test
{
    const Width   = 12
    const Height  = 4
    const Formats = [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    const Layouts = [Y4m.EncodeChromaMode.Yuv411, .Yuv420, .Yuv422, .Yuv444]
    let rate = expect FrameRate.create(30, 1)
    for layout in Layouts
    {
        var expected: Array!{u8}
        for format in Formats
        {
            var image = Image.create(Width, Height, format)
            let red   = format == .RGB8 or format == .RGBA8 ? 0_u64 : 2_u64
            let blue  = 2 - red
            for index in Width * Height
            {
                let pixel = image.pixels.storage() + index * image.bytesPerPixel
                pixel[red]  = cast(u8, (index * 31 & 255))
                pixel[1]    = cast(u8, (index * 13 & 255))
                pixel[blue] = cast(u8, (index * 73 & 255))
                if image.bytesPerPixel == 4
                {
                    pixel[3] = cast(u8, (index * 11 & 255))
                }
            }

            var clip = expect Clip.create(Width, Height, rate)
            expect clip.addFrame(image)
            let encoded = expect clip.encodeToBytes("packed.y4m", Y4m.EncodeOptions{layout})
            if expected.isEmpty()
            {
                expected.add(encoded.toSlice())
            }
            else
            {
                Swag.require(encoded.count == expected.count and Memory.compare(encoded.storage(), expected.storage(), expected.count) == 0)
            }
        }
    }
}

// Every two-row color band must survive conversion through the full-HD 4:2:0 path.
#test
{
    const Width  = 1920
    const Height = 1080
    var image = Image.create(Width, Height, .BGRA8)
    for row in Height
    {
        let red   = (row / 2) % 2 == 0
        let pitch = cast(u64, image.rowStride)
        let line  = image.pixels.storage() + cast(u64, (Height - row - 1)) * pitch
        for column in Width
        {
            let pixel = line + column * 4
            pixel[0] = red ? 0_u8 : 255_u8
            pixel[1] = 0
            pixel[2] = red ? 255_u8 : 0_u8
            pixel[3] = 255
        }
    }

    let rate = expect FrameRate.create(25, 1)
    var clip = expect Clip.create(Width, Height, rate)
    expect clip.addFrame(image)
    let bytes   = expect clip.encodeToBytes("bands.y4m", Y4m.EncodeOptions{.Yuv420})
    var reader  = expect Reader.openMemory("bands.y4m", bytes.toSlice())
    let picture = expect reader.decodeFrame(0)
    for row in Height
    {
        let red = (row / 2) % 2 == 0
        for column in [0, Width - 1]
        {
            videoAssertColor(picture.pixelColor(column, cast(s32, row)), red ? 255 : 0, 0, red ? 0 : 255, tolerance: 2)
        }
    }
}

#test
{
    let fileName = videoTempPath("roundtrip", "y4m")
    defer discard catch File.delete(fileName)

    let rate   = expect FrameRate.create(12, 1)
    var source = expect Clip.create(1, 1, rate)
    expect source.addFrame(videoTestImage(1, 1, [40_u8, 120, 220]))
    expect source.save(fileName)

    var loaded = expect Reader.open(fileName)
    Swag.require(loaded.sourcePath() == fileName.toString())
    let version = expect loaded.sourceVersion()
    Swag.require(version.sameVersion(expect File.version(fileName)))
    Swag.require(loaded.frameCount() == 1)
    let frame = expect loaded.decodeFrame(0)
    videoAssertColor(frame.pixelColor(0, 0), 40, 120, 220)

    // Closing releases the file while the reader value is still alive.
    loaded.close()
    Swag.require(not loaded.isOpen())
    var closedOutcome: Swag.Error
    discard catch loaded.sourceVersion() into closedOutcome
    Swag.require(closedOutcome.value() is BadParameterError)
}

#test
{
    var missingHeaderOutcome: Swag.Error
    discard catch Reader.openMemory("bad.y4m", "not video") into missingHeaderOutcome
    let missingHeader = missingHeaderOutcome.value()
    var malformedHeader: Array!{u8}
    malformedHeader.add(cast([..] const u8, "YUV4MPEG2 W1 H1 F1:1 Ip A0:0 C444 W\nFRAME\n"))
    malformedHeader.add([81_u8, 90, 240])
    var missingWidthValueOutcome: Swag.Error
    discard catch Reader.openMemory("bad.y4m", malformedHeader.toSlice()) into missingWidthValueOutcome
    let missingWidthValue = missingWidthValueOutcome.value()
    var chromaOutcome: Swag.Error
    discard catch Reader.openMemory("bad.y4m", "YUV4MPEG2 W1 H1 F1:1 Ip A0:0 C420p10\nFRAME\nabc") into chromaOutcome
    let chroma = chromaOutcome.value()
    var truncatedOutcome: Swag.Error
    discard catch Reader.openMemory("bad.y4m", "YUV4MPEG2 W1 H1 F1:1 Ip A0:0 C444\nFRAME\nab") into truncatedOutcome
    let truncated = truncatedOutcome.value()
    var noFrameOutcome: Swag.Error
    discard catch Reader.openMemory("bad.y4m", "YUV4MPEG2 W1 H1 F1:1 Ip A0:0 C444\n") into noFrameOutcome
    let noFrame = noFrameOutcome.value()
    var mp4HeaderOutcome: Swag.Error
    discard catch Reader.openMemory("bad.mp4", "") into mp4HeaderOutcome
    let mp4Header = mp4HeaderOutcome.value()
    Swag.require((missingHeader is InvalidFormatError))
    Swag.require((missingWidthValue is InvalidFormatError))
    Swag.require((chroma is UnsupportedFormatError))
    Swag.require((truncated is InvalidFormatError))
    Swag.require((noFrame is InvalidFormatError))
    Swag.require((mp4Header is InvalidFormatError))

    let rate = expect FrameRate.create(30, 1)
    var clip = expect Clip.create(2, 2, rate)
    var dimensionsOutcome: Swag.Error
    discard catch clip.addFrame(videoTestImage(1, 1, [0_u8, 0, 0])) into dimensionsOutcome
    let dimensions = dimensionsOutcome.value()
    var emptyOutcome: Swag.Error
    discard catch clip.encode("empty.y4m") into emptyOutcome
    let empty = emptyOutcome.value()
    var emptyMp4Outcome: Swag.Error
    discard catch clip.encode("empty.mp4") into emptyMp4Outcome
    let emptyMp4 = emptyMp4Outcome.value()
    Swag.require((dimensions is BadParameterError))
    Swag.require((empty is InvalidFormatError))
    Swag.require((emptyMp4 is InvalidFormatError))
}

// The registry is the only thing that decides which extensions the module reads and writes.
#test
{
    Swag.require(Reader.canOpen("clip.y4m") and Reader.canOpen("CLIP.Y4M"))
    Swag.require(Reader.canOpen("clip.avi") and Reader.canOpen("CLIP.AVI"))
    Swag.require(Reader.canOpen("clip.mp4") and
                 Reader.canOpen("clip.m4v") and
                 Reader.canOpen("clip.mov") and
                 Reader.canOpen("clip.3gp") and
                 Reader.canOpen("clip.f4v"))
    Swag.require(not Reader.canOpen("clip") and not Reader.canOpen(""))
    Swag.require(Writer.canCreate("clip.y4m") and
                 Writer.canCreate("clip.avi") and
                 Writer.canCreate("clip.mp4") and
                 not Writer.canCreate("clip.mkv"))

    // The three writable formats are readable in the same order, followed by the
    // read-only formats.
    let decodable = Reader.decodableFormats()
    let encodable = Writer.encodableFormats()
    Swag.require(decodable.count == 11 and encodable.count == 3)
    for index in encodable.count
    {
        Swag.require(decodable[index].name == encodable[index].name)
    }

    Swag.require(decodable[0].matches("a.y4m") and
                 decodable[1].matches("a.avi") and
                 decodable[2].matches("a.mp4") and
                 decodable[2].matches("a.MOV") and
                 decodable[2].matches("a.3gp") and
                 decodable[2].matches("a.F4V"))
    Swag.require(decodable[3].matches("a.mkv") and decodable[3].matches("a.WEBM"))
    Swag.require(decodable[4].matches("a.ivf"))
    Swag.require(decodable[5].matches("a.mjpeg") and decodable[5].matches("a.MJPG"))
    Swag.require(decodable[6].matches("a.h264") and decodable[6].matches("a.264"))
    Swag.require(decodable[7].matches("a.hevc") and decodable[7].matches("a.H265"))
    Swag.require(decodable[8].matches("a.m4e"))
    Swag.require(decodable[9].matches("a.mpg") and decodable[9].matches("a.VOB") and decodable[9].matches("a.m2v"))
    Swag.require(decodable[10].matches("a.ts") and
                 decodable[10].matches("a.M2TS") and
                 decodable[10].matches("a.mts"))
}
