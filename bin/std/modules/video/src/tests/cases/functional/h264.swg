#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors, Pixel

struct ProgressWaitProbe
{
    frame:  *H264.Frame
    rows:   s32
    ready:  s32
    pixels: bool
}

func waitForFrameProgress(thread: *const Threading.Thread)
{
    let probe = cast(*ProgressWaitProbe, unwrap thread.userParam)
    probe.ready = probe.pixels ? probe.frame.awaitProgress(probe.rows) : probe.frame.awaitParsedRows(probe.rows)
}

// A completed row releases its borrower before the picture's final validation. Discarding
// the picture must also release waiters that still need its whole metadata or its pixels.
#test
{
    var frame: H264.Frame
    frame.prepare(2, 2, 1)
    var row    = ProgressWaitProbe{ref frame, 1, 0, false}
    var full   = ProgressWaitProbe{ref frame, frame.progressComplete(), 0, false}
    var pixels = ProgressWaitProbe{ref frame, 1, 0, true}
    var rowReader, fullReader, pixelReader: Threading.Thread
    expect rowReader.init(ref waitForFrameProgress, ref row)
    expect fullReader.init(ref waitForFrameProgress, ref full)
    expect pixelReader.init(ref waitForFrameProgress, ref pixels)
    expect rowReader.start()
    expect fullReader.start()
    expect pixelReader.start()

    var wait: Time.Stopwatch
    wait.start()
    while true
    {
        frame.progressLock.lock()
        let allWaiting = frame.progressWaiters == 3
        frame.progressLock.unlock()
        if allWaiting
        {
            break
        }

        Swag.require(wait.elapsedMilliseconds() < 5_000)
        Threading.Thread.yield()
    }

    frame.publishParsedRows(1)
    Swag.require(expect rowReader.waitFor(Time.Duration.fromSeconds(5)))
    Swag.require(row.ready == 1)
    frame.publishParsedRows(2)
    Swag.require(not (expect fullReader.waitFor(Time.Duration.fromMilliseconds(0))))

    var decoder: H264.Decoder
    decoder.current = ref frame
    decoder.discardAccessUnit()
    Swag.require(expect fullReader.waitFor(Time.Duration.fromSeconds(5)))
    Swag.require(expect pixelReader.waitFor(Time.Duration.fromSeconds(5)))
    Swag.require(full.ready == H264.FrameProgressFailed)
    Swag.require(pixels.ready == H264.FrameProgressFailed)
}

// The first slice has covered macroblock zero in a two-macroblock picture. A second slice that
// restarts at first_mb_in_slice zero must be rejected before it can overwrite that coverage.
#test
{
    var sps: H264.Sps
    sps.mbWidth  = 2
    sps.mbHeight = 1

    var decoder: H264.Decoder
    decoder.sps = ref sps
    decoder.mbInfo.resize(2)
    decoder.mbInfo[0].sliceId = 1

    var secondSlice: H264.Slice
    secondSlice.dec            = ref decoder
    secondSlice.sliceId        = 2
    secondSlice.header.firstMb = 0
    secondSlice.header.type    = H264.SliceTypeI

    var rejected: Swag.Error
    discard catch secondSlice.decodeData() into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// For picture-order type 1, delta_pic_order_cnt[1] adjusts the bottom count after the top
// count and offset_for_top_to_bottom_field. delta_pic_order_cnt_bottom belongs to type 0.
#test
{
    var sps: H264.Sps
    sps.pocType              = 1
    sps.log2MaxFrameNum      = 4
    sps.offsetForTopToBottom = 2
    sps.pocCycle.add(0)

    var decoder: H264.Decoder
    decoder.sps = ref sps
    decoder.isRefPicture = true

    var header: H264.SliceHeader
    header.frameNum  = 1
    header.deltaPoc1 = -5
    Swag.require(decoder.computePoc(ref header) == -3)
}

// With no POC cycle, type 1 still applies the non-reference and per-picture offsets.
#test
{
    var sps: H264.Sps
    sps.pocType              = 1
    sps.log2MaxFrameNum      = 4
    sps.offsetForNonRefPic   = -2
    sps.offsetForTopToBottom = 3

    var decoder: H264.Decoder
    decoder.sps = ref sps
    decoder.isRefPicture = false

    var header: H264.SliceHeader
    header.frameNum  = 5
    header.deltaPoc0 = 1
    header.deltaPoc1 = -5
    Swag.require(decoder.computePoc(ref header) == -3)
}

// The rebased top field seeds POC type 0 after MMCO 5, including across the half-modulo boundary.
#test
{
    var sps: H264.Sps
    sps.log2MaxFrameNum = 4
    sps.log2MaxPocLsb   = 4

    var decoder: H264.Decoder
    decoder.sps          = ref sps
    decoder.isRefPicture = true
    decoder.prevPocLsb   = 6

    var header: H264.SliceHeader
    header.pocLsb = 10
    Swag.require(decoder.computePoc(ref header) == 10)
    decoder.resetOrderAfterMarking(header.deltaPocBottom)
    header.pocLsb = 2
    Swag.require(decoder.computePoc(ref header) == 2)

    decoder.prevPocLsb    = 6
    header.pocLsb         = 10
    header.deltaPocBottom = -2
    Swag.require(decoder.computePoc(ref header) == 8)
    decoder.resetOrderAfterMarking(header.deltaPocBottom)
    header.pocLsb         = 9
    header.deltaPocBottom = 0
    Swag.require(decoder.computePoc(ref header) == 9)
}

// A picture of several slices is filtered by a wavefront over its macroblock rows. Two workers
// make two lanes for four rows, so each lane has a row that waits on the other lane, and
// `parallel for` may run the lanes one after the other: the filter must complete either way.
// The test comes first: a loop the scheduler has already timed tends to start both lanes at
// once, while a cold one runs a lane alone before the other, which is what exposes a lane
// waiting on a row nobody is filtering.
#test
{
    defer Swag.setWorkerCount(16)
    videoAssertReferenceStream("ffmpeg-h264-temporal", 96, 64, 60, workers: 2)
}

// A forward seek crosses directly to the nearest useful sync sample instead of decoding the
// whole stream prefix. The pyramid fixture carries a later clean decode point.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-pyramid.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)
    Swag.require(decoder.video.sampleAspectWidth == 1 and decoder.video.sampleAspectHeight == 1)

    var expectedSync = cast(u64, decoder.video.avc.sampleAtRank[57])
    while expectedSync > 0 and decoder.video.avc.syncFlags[expectedSync] == 0
    {
        expectedSync -= 1
    }

    decoder.video.avc.seekTo(57)
    Swag.require(expectedSync > 0 and decoder.video.avc.nextDecode == expectedSync)

    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-pyramid.yuv").toString())
    var frame: Image
    expect idecoder.decodeFrame(ref source, ref frame)
    videoAssertReferenceFrame(frame, reference.toSlice(), 57, 96, 64)
}

// A failed sample read releases the lane it reserved, so a later seek can still decode.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-pyramid.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)
    decoder.video.avc.laneCount = 1

    let offset = decoder.video.avc.frames[0].offset
    decoder.video.avc.frames[0].offset = source.size()
    var rejected: Swag.Error
    var frame:    Image
    discard catch idecoder.decodeFrame(ref source, ref frame) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    decoder.video.avc.frames[0].offset = offset
    decoder.video.avc.seekTo(57)
    expect idecoder.decodeFrame(ref source, ref frame)
    Swag.require(frame.width == 96 and frame.height == 64)
}

// All lookahead values must resolve as the syntax table specifies, including unused
// prefixes and short codes followed by arbitrary bits from the next symbol.
#test
{
    for table in 4_u64
    {
        for lookahead in 65_536_u32
        {
            var expected = 68_u64
            var consumed = 0_u32
            for symbol in 68_u64
            {
                let offset = table * 68 + symbol
                let length = cast(u32, H264.CoeffTokenLen[offset])
                if length and lookahead >> (16 - length) == H264.CoeffTokenBits[offset]
                {
                    expected = symbol
                    consumed = length
                    break
                }
            }

            let bytes = [cast(u8, (lookahead >> 8)), cast(u8, (lookahead & 255))]
            var bits: BitReader
            bits.init(bytes)
            let actual = H264.matchCoeffToken(ref bits, table)
            Swag.require(actual == expected and bits.bitPos == consumed and not bits.overran)
        }
    }
}

// Constrained Baseline: CAVLC entropy coding, I and P slices, several references.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-baseline", 64, 48, 20)
}

// The entropy producer keeps more than one successor parsed, so CABAC does not wait for the
// preceding picture's reconstruction, RGB conversion, and publication before starting again.
// The lane width follows the worker pool, picture size and memory budget. The producer must fill
// every lane the stream configured, whatever bound selected that width.
#test
{
    Swag.setWorkerCount(16)

    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-pyramid.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)

    var frame: Image
    for 20
    {
        expect idecoder.decodeFrame(ref source, ref frame)
    }

    decoder.video.avc.stopFrameThreads()

    let configuredLanes = decoder.video.avc.laneCount
    Swag.require(configuredLanes >= 1 and configuredLanes <= Math.clamp(Swag.workerCount(), 1_u32, 16_u32))
    Swag.require(decoder.video.avc.threadedHighWater == configuredLanes)
}

// High profile: CABAC, B frames with pyramid references, direct modes, weighted prediction,
// and the 8x8 transform.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-high", 64, 48, 20)
}

// High 4:4:4 Predictive with CABAC: the two colour planes carry a sample per pixel and are
// coded exactly as luma, with the luma prediction modes, the luma transforms, the residual
// categories of their own, the luma interpolation filter, and luma-style deblocking.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-c444", 96, 64, 20, chromaShift: 0)
}

// The same at full chroma resolution with CAVLC, whose nonzero-count prediction runs once per
// colour plane, and with the 8x8 transform off so every plane goes through 4x4 blocks.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-c444-cavlc", 96, 64, 20, chromaShift: 0)
}

// High 4:2:2 with CABAC, two slices per picture, B frames, and the 8x8 luma transform.
#test
{
    assertReference422("ffmpeg-h264-c422-cabac", 4)
}

// High 4:2:2 with CAVLC, I and P frames, and 4x4 transforms.
#test
{
    assertReference422("ffmpeg-h264-c422-cavlc", 1)
}

func assertReference422(name: string, workers: u32)
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(workers)

    var reader = expect Reader.open(videoFixturePath(Format.toString("%.mp4", name).toString()))
    Swag.require(reader.hasPlanarFrames())
    Swag.require(reader.width() == 50 and reader.height() == 35 and reader.frameCount() == 8)
    let rate = reader.frameRate()
    Swag.require(rate.numerator() == 25 * rate.denominator())
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", Format.toString("%.yuv", name).toString())
    let bytes         = expect File.readAllBytes(referencePath.toString())
    const LumaSize   = 50_u64 * 35
    const ChromaSize = 25_u64 * 35
    const FrameSize  = LumaSize + ChromaSize * 2
    Swag.require(bytes.count == 8 * FrameSize)

    var picture: PlanarFrame
    for index in [0_u64, 1, 2, 3, 4, 5, 6, 7, 5, 2, 7]
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) <= 0.000000001)
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.isValid() and picture.chromaShift == 1 and picture.fullHeightChroma)
        Swag.require(picture.strideLuma == 50 and picture.strideChroma == 25 and picture.chromaHeight() == 35)
        let reference = bytes.storage() + index * FrameSize
        let planes    = [picture.luma.toSlice(), picture.chromaB.toSlice(), picture.chromaR.toSlice()]
        let offsets   = [0_u64, LumaSize, LumaSize + ChromaSize]
        let counts    = [LumaSize, ChromaSize, ChromaSize]
        for samples, plane in planes
        {
            Swag.require(samples.count == counts[plane])
            if Memory.compare(samples.buffer, reference + offsets[plane], samples.count) != 0
            {
                for value, offset in samples where value != reference[offsets[plane] + offset]
                {
                    Swag.print(name, " frame ", index, " plane ", plane, " sample ", offset, " decoded ", value, " expected ", reference[offsets[plane] + offset], "\n")
                    break
                }

                Swag.require(false, "H.264 4:2:2 reference plane differs")
            }
        }
    }

    var image: Image
    expect reader.decodeFrameInto(ref image, 3)
    let expected = videoReferenceFrame(bytes.toSlice(), 3, 50, 35, 1, chromaFullHeight: true)
    Swag.require(image.width == 50 and image.height == 35 and image.pixelFormat == .RGB8)
    Swag.require(image.byteCount == expected.byteCount)
    Swag.require(Memory.compare(image.pixels.storage(), expected.pixels.storage(), expected.byteCount) == 0)
}

func assertAvc3ParameterSets(source: *ByteSource, entry: SampleEntry, lengthSize: u32)
{
    var sample: Array!{u8}
    sample.resize(entry.size)
    expect source.seek(entry.offset)
    expect source.readExact(sample.toSlice())

    var offset = 0_u64
    var hasSps = false
    var hasPps = false
    var hasIdr = false
    while offset < sample.count
    {
        Swag.require(offset + cast(u64, lengthSize) <= sample.count)
        var nalSize = 0_u64
        for lengthSize
        {
            nalSize = (nalSize << 8) | cast(u64, sample[offset])
            offset  += 1
        }

        Swag.require(nalSize and nalSize <= sample.count - offset)
        let nalType = sample[offset] & 31
        if nalType == 7
        {
            hasSps = true
        }
        else if nalType == 8
        {
            hasPps = true
        }
        else if nalType == 5
        {
            hasIdr = true
        }

        offset += nalSize
    }

    Swag.require(hasSps and hasPps and hasIdr)
}

// MP4 `avc3` samples may carry SPS and PPS NAL units in-band as well as in `avcC`.
#test
{
    let path  = videoFixturePath("ffmpeg-h264-avc3.mp4")
    let bytes = expect File.readAllBytes(path)
    Swag.require(Slice.findSubslice(bytes.toSlice(), "avc3") < bytes.count)

    var source = expect ByteSource.openFile(path)
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)
    Swag.require(decoder.video.avc.frames.count == 8)
    Swag.require(decoder.video.avc.decoders[0].nalLengthSize == 4)
    for sampleIndex in [0_u64, 4]
    {
        assertAvc3ParameterSets(ref source,
                                decoder.video.avc.frames[sampleIndex],
                                decoder.video.avc.decoders[0].nalLengthSize)
    }

    var reader = expect Reader.open(path)
    Swag.require(reader.width() == 64 and reader.height() == 48 and reader.frameCount() == 8)
    let rate = reader.frameRate()
    Swag.require(rate.numerator() == 25 * rate.denominator() and reader.hasPlanarFrames())

    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", "ffmpeg-h264-avc3.yuv")
    let reference     = expect File.readAllBytes(referencePath.toString())
    const LumaSize   = 64_u64 * 48
    const ChromaSize = 32_u64 * 24
    const FrameSize  = LumaSize + ChromaSize * 2
    Swag.require(reference.count == 8 * FrameSize)

    var picture: PlanarFrame
    for index in [0_u64, 1, 2, 3, 4, 5, 6, 7, 7, 0, 4, 2]
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) <= 0.000000001)
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.isValid() and picture.chromaShift == 1 and not picture.fullHeightChroma)
        Swag.require(picture.strideLuma == 64 and picture.strideChroma == 32 and picture.chromaHeight() == 24)

        let expected = reference.storage() + index * FrameSize
        Swag.require(picture.luma.count == LumaSize and
                     picture.chromaB.count == ChromaSize and
                     picture.chromaR.count == ChromaSize)
        Swag.require(Memory.compare(picture.luma.storage(), expected, LumaSize) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), expected + LumaSize, ChromaSize) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), expected + LumaSize + ChromaSize, ChromaSize) == 0)
    }
}

// A low quantizer with a positive chroma offset leaves luma below the level where the loop
// filter starts and the colour planes above it. Every plane reads its own thresholds: luma
// declining an edge says nothing about the planes beside it.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-c444-lowqp", 160, 128, 12, chromaShift: 0)
}

// Frame cropping: a 60x34 picture inside 64x48 coded macroblocks.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-crop", 60, 34, 8)
}

// High profile at x264 defaults: intra 8x8 prediction modes, a reference-B pyramid, and
// multi-partition B macroblocks whose motion feeds the entropy contexts across partitions.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-pyramid", 96, 64, 60)
}

// Main profile with temporal direct modes, several references, and three CABAC slices per
// picture, so the contexts restart and neighbor availability stops at slice boundaries.
#test
{
    videoAssertReferenceStream("ffmpeg-h264-temporal", 96, 64, 60)
}

// A player that falls behind skips display ranks. Frames decoded for skipped ranks must be
// released, or a long playback starves the decoder's frame pool.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-pyramid.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)

    var frame: Image
    var index = 0_u64
    while index < 60
    {
        expect idecoder.seekFrame(ref source, index)
        expect idecoder.decodeFrame(ref source, ref frame)
        index += 3
    }

    Swag.require(decoder.video.avc.pending.count <= 4)
}

// Random access decodes through the nearest sync sample and still matches, both across and
// inside groups of pictures.
#test
{
    var reader    = expect Reader.open(videoFixturePath("ffmpeg-h264-high.mp4"))
    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-high.yuv").toString())
    Swag.require(reader.frameRate() == expect FrameRate.create(12_800, 512))

    const Frames: [5] u64 = [17, 3, 12, 0, 19]
    var frame: Image
    for index in Frames
    {
        expect reader.decodeFrameInto(ref frame, index)
        videoAssertReferenceFrame(frame, reference.toSlice(), index, 64, 48)
    }
}

// A stream can begin in the middle of a group: the pictures its first slices refer back to were
// cut away with the file they came from. Nothing before the first sample the container marks can
// be reconstructed, so that is what the reader answers with until the stream reaches it, and from
// there on it decodes what every other decoder decodes.
#test
{
    var reader = expect Reader.open(videoFixturePath("edited-mid-group-start.mkv"))
    Swag.require(reader.width() == 96 and reader.height() == 64)

    let reference = expect File.readAllBytes(videoFixturePath("edited-mid-group-start.yuv").toString())
    let bytes     = reference.toSlice()
    let frameSize = 96 * 64 * 3 / 2

    // A picture before the first sample the container marks cannot be reconstructed, and is
    // answered with the first that can. Asking for one is also what settles where that is.
    var early: PlanarFrame
    expect reader.decodeFramePlanesInto(ref early, 0)
    let first = reader.syncFrameAt(0)
    Swag.require(first > 0)

    var frame: PlanarFrame
    for rank in 12_u64
    {
        expect reader.decodeFramePlanesInto(ref frame, first + rank)
        for y in 64_u64
        {
            for x in 96_u64
            {
                Swag.require(frame.luma[y * cast(u64, frame.strideLuma) + x] == bytes[rank * frameSize + y * 96 + x])
            }
        }
    }

    expect reader.decodeFramePlanesInto(ref frame, first)
    for y in 64_u64
    {
        for x in 96_u64
        {
            Swag.require(early.luma[y * cast(u64, early.strideLuma) + x] == frame.luma[y * cast(u64, frame.strideLuma) + x])
        }
    }
}

// Two CAVLC PCM IDRs have identical input samples. The second PPS switches the
// positive offset from Cr to Cb. Luma stays below both deblocking thresholds.
#test
{
    for name in ["h264-c420-chroma-qp-offsets", "h264-c444-chroma-qp-offsets"]
    {
        var reader   = expect Reader.open(videoFixturePath(Format.toString("%.h264", name).toString()))
        let golden   = Path.combine(testSourceRoot(#curlocation), "goldens", Format.toString("%.yuv", name).toString())
        let expected = expect File.readAllBytes(golden.toString())
        Swag.require(reader.width() == 32 and reader.height() == 32 and reader.frameCount() == 2)

        var picture: PlanarFrame
        var offset = 0_u64
        for rank in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            Swag.require(picture.isValid())
            for samples in [picture.luma.toSlice(), picture.chromaB.toSlice(), picture.chromaR.toSlice()]
            {
                Swag.require(offset + samples.count <= expected.count)
                Swag.require(Memory.compare(samples.buffer, expected.storage() + offset, samples.count) == 0)
                offset += samples.count
            }
        }

        Swag.require(offset == expected.count)
    }
}

// Three I_PCM macroblocks use zero deblocking QP. The following Intra_16x16
// macroblock dequantizes one DC coefficient at the unchanged slice QP of 40.
#test
{
    var reader   = expect Reader.open(videoFixturePath("h264-pcm-deblock-qp.h264"))
    let golden   = Path.combine(testSourceRoot(#curlocation), "goldens", "h264-pcm-deblock-qp.yuv")
    let expected = expect File.readAllBytes(golden.toString())
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
    Swag.require(picture.width == 32 and picture.height == 32 and expected.count == 1536)
    Swag.require(picture.luma[24 * 32 + 24] == 132)
    Swag.require(Memory.compare(picture.luma.storage(), expected.storage(), 1024) == 0)
    Swag.require(Memory.compare(picture.chromaB.storage(), expected.storage() + 1024, 256) == 0)
    Swag.require(Memory.compare(picture.chromaR.storage(), expected.storage() + 1280, 256) == 0)
}
