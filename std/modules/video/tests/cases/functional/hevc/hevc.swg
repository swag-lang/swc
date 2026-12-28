#global private

using Core, Core.Errors, Pixel

// CABAC look-ahead must zero-pad at a substream boundary, regardless of the bytes
// that follow it in the same RBSP. Check both the initial load and a refill.
#test
{
    const Lengths    = [2_u64, 4, 6]
    const Bins       = [24_u64, 1_616_276, 105_924_311_481]
    const PaddedBins = [43305_u32, 47417, 47417]
    let bytes = [0x31_u8, 0x21, 0xD6, 0x49, 0xFF, 0xFF, 0xF4, 0xFA]
    for size, index in Lengths
    {
        var reader: Hevc.CabacReader
        expect reader.start(bytes.buffer, size)
        let available  = cast(u32, (size * 8 - 9))
        let firstCount = Math.min(available, 24_u32)
        let remaining  = available - firstCount
        let first      = cast(u64, reader.bypassBits(firstCount))
        let decoded    = (first << remaining) | reader.bypassBits(remaining)
        Swag.require(decoded == Bins[index] and not reader.hasOverrun())

        let padded = reader.bypassBits(16)
        Swag.require(padded == PaddedBins[index] and reader.hasOverrun())
    }
}

// The two reserved nine-bit offsets exceed the initial arithmetic range.
#test
{
    for second in [0_u8, 0x80]
    {
        let bytes = [0xFF_u8, second]
        var reader: Hevc.CabacReader
        requireError(try reader.start(bytes.buffer, bytes.count), InvalidFormatError)
    }
}

// The VUI stores standard aspect ratios as an id and other ratios as two 16-bit values.
#test
{
    var sps:      Hevc.Sps
    var standard: BitReader
    standard.init([14_u8])
    Hevc.readSampleAspectRatio(ref standard, ref sps)
    Swag.require(sps.sampleAspectWidth == 4 and sps.sampleAspectHeight == 3)

    var extended: BitReader
    extended.init([255_u8, 0x03, 0x00, 0x02, 0x00])
    Hevc.readSampleAspectRatio(ref extended, ref sps)
    Swag.require(sps.sampleAspectWidth == 768 and sps.sampleAspectHeight == 512)
}

private func assertInvalidSps(payload: [..] const u8)
{
    var reader: BitReader
    reader.init(payload)
    var sps: Hevc.Sps
    requireError(try sps.read(ref reader), Errors.InvalidFormatError)
}

private func assertInvalidDefaultReferences(payload: [..] const u8)
{
    var reader: BitReader
    reader.init(payload)

    var sps: Hevc.Sps
    sps.widthInCtbs  = 1
    sps.heightInCtbs = 1

    var pps: Hevc.Pps
    requireError(try pps.read(ref reader, ref sps), Errors.InvalidFormatError)
}

// Long-term picture counts must be bounded before their sum is used to size or index arrays.
#[Swag.TestTag("hevc.slice.long-term-count")]
#test
{
    var reader: BitReader
    reader.init([0xB0_u8, 0, 0, 0, 0x1F, 0xFF, 0xFF, 0xFF, 0xE0])

    var sps: Hevc.Sps
    sps.longTermRefPics       = true
    sps.numLongTermRefPicsSps = 2
    var header: Hevc.SliceHeader
    requireError(try header.readReferencePictureFields(ref reader, ref sps), Errors.InvalidFormatError)
}

// Every CTB can begin a slice segment, so its slice index must retain all picture-scale values.
#[Swag.TestTag("stress")]
#test
{
    var pps:     Hevc.Pps
    var decoder: Hevc.Decoder
    decoder.activePps     = ref pps
    decoder.tileId        = Hevc.Decoder.sized(ref decoder.tables.tileId, 1)
    decoder.ctbRsToTs     = Hevc.Decoder.sized(ref decoder.tables.ctbRsToTs, 2)
    decoder.ctbSliceIndex = Hevc.Decoder.sized(ref decoder.tables.ctbSliceIndex, 2)
    decoder.ctbSliceAddr  = Hevc.Decoder.sized(ref decoder.tables.ctbSliceAddr, 2)
    decoder.sliceParams   = Hevc.Decoder.sized(ref decoder.tables.sliceParams, 65_537)

    // A wrapped 16-bit index would select entry zero and wrongly allow this edge across slices.
    decoder.sliceParams[0].loopFilterAcrossSlices = true
    decoder.ctbSliceIndex[0] = 65_536
    decoder.ctbSliceAddr[0]  = 1
    decoder.ctbSliceAddr[1]  = 2
    Swag.require(not decoder.canFilterAcrossBlocks(0, 1))
}

private func assertInvalidTilePps(payload: [..] const u8, widthInCtbs, heightInCtbs: u32)
{
    var reader: BitReader
    reader.init(payload)

    var sps: Hevc.Sps
    sps.widthInCtbs  = widthInCtbs
    sps.heightInCtbs = heightInCtbs

    var pps: Hevc.Pps
    requireError(try pps.read(ref reader, ref sps), Errors.InvalidFormatError)
}

// The default active-reference count is one more than its syntax value and must fit the decoder's
// fixed reference lists before that addition is accepted.
#test
{
    const TooManyL0References = [0xC0_u8, 0x04, 0x71, 0x80, 0x10, 0x00]
    const TooManyL1References = [0xC0_u8, 0x42, 0x31, 0x80, 0x10, 0x00]
    assertInvalidDefaultReferences(TooManyL0References)
    assertInvalidDefaultReferences(TooManyL1References)
}

// Tile rows and columns must be positive and fit inside the coded picture before scan tables are built.
#test
{
    const TooManyUniformColumns  = [0xC0_u8, 0x71, 0x84, 0xB8, 0x48]
    const ExplicitColumnsTooWide = [0xC0_u8, 0x71, 0x84, 0xA7, 0x09]
    const TooManyUniformRows     = [0xC0_u8, 0x71, 0x85, 0x58, 0x48]
    const ExplicitRowsTooHigh    = [0xC0_u8, 0x71, 0x85, 0x47, 0x09]
    assertInvalidTilePps(TooManyUniformColumns, 1, 1)
    assertInvalidTilePps(ExplicitColumnsTooWide, 3, 1)
    assertInvalidTilePps(TooManyUniformRows, 1, 1)
    assertInvalidTilePps(ExplicitRowsTooHigh, 1, 3)
}

// An inter-predicted RPS that would add a seventeenth negative delta is rejected before writing
// past the fixed reference-picture list.
#test
{
    var sets: [2] Hevc.ShortTermRps
    sets[0].negativeCount = Hevc.MaxRefPics
    for index in Hevc.MaxRefPics
    {
        sets[0].negativeDelta[index] = -cast(s32, index + 1)
    }

    var reader: BitReader
    reader.init([0xFF_u8, 0xFF, 0xF8])
    requireError(try Hevc.readShortTermRps(ref reader, ref sets[0], 1, 2), Errors.InvalidFormatError)
}

// A complete reference NAL must not let the reference check hide a truncated following length.
#test
{
    var stream: Hevc.HevcStream
    stream.lengthSize = 4

    let accessUnit  = [0_u8, 0, 0, 2, 0x02, 0x01]
    let truncated   = [0_u8, 0, 0, 2, 0x02, 0x01, 0x00]
    let isReference = expect stream.isReferenceAccessUnit(cast([..] const u8, accessUnit))
    Swag.require(isReference)

    requireError(try stream.isReferenceAccessUnit(cast([..] const u8, truncated)), Errors.InvalidFormatError)
}

// The decoder rejects malformed NAL headers and slices that refer to parameter sets it has not
// received before attempting picture reconstruction.
#test
{
    var decoder: Hevc.Decoder

    requireError(try decoder.readNalUnit([0x02_u8, 0x01]), Errors.InvalidFormatError)

    requireError(try decoder.readNalUnit([0x80_u8, 0x01, 0x00]), Errors.InvalidFormatError)

    // The base layer decodes alone, so a unit of another layer is ignored, clause 7.4.2.2.
    Swag.require(not expect decoder.readNalUnit([0x02_u8, 0x09, 0x00]))

    // The field temporal_id_plus1 cannot be zero.
    requireError(try decoder.readNalUnit([0x02_u8, 0x00, 0x00]), Errors.InvalidFormatError)

    // IDR_W_RADL, temporal_id_plus1 = 1, first segment, no prior-picture flag, PPS id zero.
    requireError(try decoder.readNalUnit([0x26_u8, 0x01, 0xA0]), Errors.InvalidFormatError)
}

// The fixture SPS has log2_max_pic_order_cnt_lsb_minus4 = 4. Replacing only that UE field with
// 13 or U32.Max - 1 must fail before adding the syntax bias and deriving POC shifts.
#test
{
    const ValidSps: [33] u8 = [0x01, 0x01, 0x60, 0x00, 0x00, 0x00, 0x90, 0x00, 0x00, 0x00, 0x00,
                               0x00, 0x1E, 0xA0, 0x30, 0x81, 0x05, 0x96, 0x56, 0x69, 0x24, 0xCA,
                               0xE6, 0x80, 0x80, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x0C, 0x84]
    const PocLsbTooWide: [34] u8 = [0x01, 0x01, 0x60, 0x00, 0x00, 0x00, 0x90, 0x00, 0x00, 0x00,
                                    0x00, 0x00, 0x1E, 0xA0, 0x30, 0x81, 0x05, 0x8E, 0x95, 0x9A,
                                    0x49, 0x32, 0xB9, 0xA0, 0x20, 0x00, 0x00, 0x00, 0x20, 0x00,
                                    0x00, 0x03, 0x21, 0x00]
    const PocLsbOverflow: [41] u8 = [0x01, 0x01, 0x60, 0x00, 0x00, 0x00, 0x90, 0x00, 0x00, 0x00,
                                     0x00, 0x00, 0x1E, 0xA0, 0x30, 0x81, 0x05, 0x80, 0x00, 0x00,
                                     0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x95, 0x9A, 0x49, 0x32, 0xB9,
                                     0xA0, 0x20, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x03, 0x21,
                                     0x00]

    var validReader: BitReader
    validReader.init(ValidSps)
    var valid: Hevc.Sps
    expect valid.read(ref validReader)
    Swag.require(valid.valid and valid.log2MaxPocLsb == 8)

    assertInvalidSps(PocLsbTooWide)
    assertInvalidSps(PocLsbOverflow)
}

// The conformance window is rejected before oversized crop values can wrap picture dimensions.
#test
{
    const CropLeftOverflow: [41] u8 = [0x01, 0x01, 0x60, 0x00, 0x00, 0x00, 0x90, 0x00, 0x00, 0x00,
                                       0x00, 0x00, 0x1E, 0xA0, 0x30, 0x81, 0x06, 0x00, 0x00, 0x00,
                                       0x04, 0x00, 0x00, 0x00, 0x1F, 0x96, 0x56, 0x69, 0x24, 0xCA,
                                       0xE6, 0x80, 0x80, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x0C,
                                       0x84]
    const CropTopOverflow: [41] u8 = [0x01, 0x01, 0x60, 0x00, 0x00, 0x00, 0x90, 0x00, 0x00, 0x00,
                                      0x00, 0x00, 0x1E, 0xA0, 0x30, 0x81, 0x07, 0x80, 0x00, 0x00,
                                      0x01, 0x00, 0x00, 0x00, 0x07, 0x96, 0x56, 0x69, 0x24, 0xCA,
                                      0xE6, 0x80, 0x80, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x0C,
                                      0x84]

    assertInvalidSps(CropLeftOverflow)
    assertInvalidSps(CropTopOverflow)
}

// Prediction-weight chroma offsets stay in their eight-bit syntax domain for Main 10. The
// reconstruction path applies the bit-depth scale exactly once after this derivation.
#test
{
    Swag.require(Hevc.deriveChromaOffset(0, 3, 1, 128) == -64)
    Swag.require(Hevc.deriveChromaOffset(300, 3, 1, 128) == 127)
    Swag.require(Hevc.deriveChromaOffset(-300, 1, 1, 128) == -128)
}

// A maximum-width entry-point offset is rejected instead of wrapping to zero.
#test
{
    var reader: BitReader
    reader.init([0xEE_u8, 0x81, 0x07, 0xFF, 0xFF, 0xFF, 0xFC])
    var sps: Hevc.Sps
    var pps: Hevc.Pps
    pps.tilesEnabled = true
    var header, previous: Hevc.SliceHeader
    requireError(try header.read(ref reader, ref sps, ref pps, Hevc.NalIdrWRadl, ref previous), Errors.InvalidFormatError)
    Swag.require(header.numEntryPointOffsets == 1 and reader.bitPos == 53)
}

// The same access units, muxed two ways, decode to the same pictures.
//
// `ffmpeg-hevc-main.mkv` is a stream copy of `ffmpeg-hevc-main.mp4`, so a difference between these
// two results is the container reader and never the decoder.
#test
{
    videoAssertReferenceStream("ffmpeg-hevc-main", 96, 64, 60)
}

#test
{
    videoAssertReferenceStream("ffmpeg-hevc-main", 96, 64, 60, "mkv")
}

// The decoder can use every packet in its current window before the container appends more.
// The next picture still uses references from that window.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-hevc-main.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)

    const WindowCount = 9_u64
    let stream  = ref decoder.video.hevc
    let samples = stream.frames.toSlice()
    var first, following: Array!{SampleEntry}
    first.add(samples[0 until WindowCount])
    following.add(samples[WindowCount until samples.count])
    expect stream.replaceFrames(#move first)

    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main.yuv").toString())
    var frame: Image
    for index in WindowCount + following.count
    {
        if index == WindowCount
        {
            expect stream.appendFrames(following.toSlice())
        }

        expect stream.IPictureDecoder.decodeNext(ref source, ref frame)
        videoAssertReferenceFrame(frame, reference.toSlice(), index, 96, 64)
    }
}

// An `hev1` sample entry, whose access units repeat the parameter sets the entry already carries,
// with three slices per picture so entropy contexts restart inside a frame.
#test
{
    videoAssertReferenceStream("ffmpeg-hevc-inband", 96, 64, 60)
}

// A forward seek crosses to the nearest sync sample instead of decoding the whole stream prefix,
// and the picture it lands on is the one that display rank names.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-hevc-main.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)
    Swag.require(decoder.video.geometry().sampleAspectWidth == 1 and decoder.video.geometry().sampleAspectHeight == 1)

    var expectedSync = cast(u64, decoder.video.hevc.sampleAtRank[47])
    while expectedSync > 0 and decoder.video.hevc.syncFlags[expectedSync] == 0
    {
        expectedSync -= 1
    }

    decoder.video.hevc.IPictureTrack.seekTo(47)
    Swag.require(expectedSync > 0 and decoder.video.hevc.nextDecode == expectedSync)

    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main.yuv").toString())
    var frame: Image
    expect idecoder.decodeFrame(ref source, ref frame)
    videoAssertReferenceFrame(frame, reference.toSlice(), 47, 96, 64)
    Swag.require(decoder.video.hevc.skippedNonReference > 0)
}

// A failed sample read releases the lane it reserved, so a later seek can still decode.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-hevc-main.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)
    decoder.video.hevc.lanes.count = 1

    let offset = decoder.video.hevc.frames[0].offset
    decoder.video.hevc.frames[0].offset = source.size()
    var frame: Image
    requireError(try idecoder.decodeFrame(ref source, ref frame), Errors.InvalidFormatError)

    decoder.video.hevc.frames[0].offset = offset
    decoder.video.hevc.IPictureTrack.seekTo(47)
    expect idecoder.decodeFrame(ref source, ref frame)
    Swag.require(frame.width == 96 and frame.height == 64)
}

// A picture that fails on its lane frees that lane too, so a later seek can still decode.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-hevc-main.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)
    let stream = ref decoder.video.hevc
    stream.lanes.count = 1

    // The headers of the picture are read when it is queued. The rest of it is zeroed, which only
    // its lane finds out.
    let first = stream.frames[0]
    var bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main.mp4").toString())
    Memory.clear(ref bytes[first.offset + first.size - 64], 64)
    var damaged = ByteSource.openMemory(bytes.toSlice())
    var frame: Image
    requireError(try idecoder.decodeFrame(ref damaged, ref frame), Errors.InvalidFormatError)

    stream.IPictureTrack.seekTo(47)
    expect idecoder.decodeFrame(ref source, ref frame)
    Swag.require(frame.width == 96 and frame.height == 64)
}

// A player that falls behind may advance by several display ranks. That is a forward decode, not
// a random seek back through the group of pictures; references and already queued frames survive.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-hevc-main.mp4").toString())
    var decoder:  Mp4.Decoder
    let idecoder: IDecoder = ref decoder
    discard expect idecoder.open(ref source)

    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main.yuv").toString())
    var frame: Image
    var index     = 0_u64
    while index < 60
    {
        expect idecoder.seekFrame(ref source, index)
        expect idecoder.decodeFrame(ref source, ref frame)
        videoAssertReferenceFrame(frame, reference.toSlice(), index, 96, 64)
        index += 3
    }

    Swag.require(decoder.video.hevc.pending.count <= 4)
}

// The reader reports the track geometry from the decoder configuration record, before any access
// unit is read.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-hevc-main.mp4"))
    Swag.require(reader.width() == 96 and reader.height() == 64)
    Swag.require(reader.frameCount() == 60)
    Swag.require(reader.hasPlanarFrames())
}

// Identity weights at integer positions go directly from the reference pictures to the result.
// This covers both the packed two-reference average and the packed ten-to-eight-bit handoff.
#test
{
    var sps: Hevc.Sps
    sps.width              = 32
    sps.height             = 32
    sps.subWidthC          = 2
    sps.subHeightC         = 2
    sps.chromaArrayType    = 1
    sps.bitDepthLuma       = 10
    sps.bitDepthChroma     = 10
    sps.matrixCoefficients = 1
    sps.fullRange          = true

    var current, reference0, reference1: Hevc.Frame
    current.prepare(ref sps)
    reference0.prepare(ref sps)
    reference1.prepare(ref sps)
    for y in 32_s32
    {
        for x in 32_s32
        {
            reference0.lumaAtMutable(x, y)[0] = cast(u16, (x + y))
            reference1.lumaAtMutable(x, y)[0] = cast(u16, (100 + 2 * x + y))
        }
    }

    for y in 16_s32
    {
        for x in 16_s32
        {
            reference0.chromaAtMutable(0, x, y)[0] = cast(u16, (20 + x + y))
            reference1.chromaAtMutable(0, x, y)[0] = cast(u16, (60 + 2 * x + y))
            reference0.chromaAtMutable(1, x, y)[0] = cast(u16, (40 + x + y))
            reference1.chromaAtMutable(1, x, y)[0] = cast(u16, (80 + 2 * x + y))
        }
    }

    var pps: Hevc.Pps
    pps.weightedBipred = true
    var decoder: Hevc.Decoder
    decoder.activeSps            = ref sps
    decoder.activePps            = ref pps
    decoder.current              = ref current
    decoder.header.sliceType     = Hevc.SliceTypeB
    decoder.header.hasWeights    = true
    decoder.refList.frames[0, 0] = ref reference0
    decoder.refList.frames[1, 0] = ref reference1
    for list in Hevc.ListCount
    {
        decoder.header.weights[list, 0].lumaWeight      = 1
        decoder.header.weights[list, 0].chromaWeight[0] = 1
        decoder.header.weights[list, 0].chromaWeight[1] = 1
    }

    var motion: Hevc.PuMotion
    motion.predFlags = 3
    motion.refIdx    = [0, 0]

    // Exercise the direct prediction paths at several block widths.
    for blockWidth in [4_u32, 8, 16, 32]
    {
        for blockY in 32 / blockWidth
        {
            for blockX in 32 / blockWidth
            {
                decoder.interPredict(cast(s32, (blockX * blockWidth)), cast(s32, (blockY * blockWidth)), blockWidth, blockWidth, ref motion)
            }
        }

        var picture: PlanarFrame
        current.writePlanar(ref picture)
        Swag.require(picture.matrix == .Bt709 and not picture.studioRange)
        for y in 32_s32
        {
            for x in 32_s32
            {
                let reconstructed = (x + y + 100 + 2 * x + y + 1) >> 1
                Swag.require(picture.luma[cast(u64, y) * cast(u64, picture.strideLuma) + cast(u64, x)] == cast(u8, ((reconstructed + 2) >> 2)))
            }
        }

        for y in 16_s32
        {
            for x in 16_s32
            {
                let blue  = (20 + x + y + 60 + 2 * x + y + 1) >> 1
                let red   = (40 + x + y + 80 + 2 * x + y + 1) >> 1
                let index = cast(u64, y) * cast(u64, picture.strideChroma) + cast(u64, x)
                Swag.require(picture.chromaB[index] == cast(u8, ((blue + 2) >> 2)))
                Swag.require(picture.chromaR[index] == cast(u8, ((red + 2) >> 2)))
            }
        }
    }

    for bitDepth in [8_u32, 10]
    {
        sps.bitDepthLuma   = bitDepth
        sps.bitDepthChroma = bitDepth

        // Non-identity weights force integer-position samples through the interpolation buffer.
        decoder.header.weights[0, 0].lumaWeight      = 2
        decoder.header.weights[0, 0].chromaWeight[0] = 2
        decoder.header.weights[0, 0].chromaWeight[1] = 2
        motion.predFlags                             = 1
        motion.mv[0, 0]                              = 0
        motion.mv[0, 1]                              = 0
        for blockWidth in [4_u32, 8, 16, 32]
        {
            for blockY in 32 / blockWidth
            {
                for blockX in 32 / blockWidth
                {
                    decoder.interPredict(cast(s32, (blockX * blockWidth)), cast(s32, (blockY * blockWidth)), blockWidth, blockWidth, ref motion)
                }
            }

            for y in 32_s32
            {
                for x in 32_s32
                {
                    Swag.require(current.lumaAtMutable(x, y)[0] == cast(u16, (2 * (x + y))))
                }
            }

            for y in 16_s32
            {
                for x in 16_s32
                {
                    Swag.require(current.chromaAtMutable(0, x, y)[0] == cast(u16, (2 * (20 + x + y))))
                    Swag.require(current.chromaAtMutable(1, x, y)[0] == cast(u16, (2 * (40 + x + y))))
                }
            }
        }

        // A motion vector beyond the padded reference exercises the gathered window as well.
        motion.mv[0, 0] = -800
        for blockWidth in [4_u32, 8, 16, 32]
        {
            for blockY in 32 / blockWidth
            {
                for blockX in 32 / blockWidth
                {
                    decoder.interPredict(cast(s32, (blockX * blockWidth)), cast(s32, (blockY * blockWidth)), blockWidth, blockWidth, ref motion)
                }
            }

            for y in 32_s32
            {
                for x in 32_s32
                {
                    Swag.require(current.lumaAtMutable(x, y)[0] == cast(u16, (2 * y)))
                }
            }

            for y in 16_s32
            {
                for x in 16_s32
                {
                    Swag.require(current.chromaAtMutable(0, x, y)[0] == cast(u16, (2 * (20 + y))))
                    Swag.require(current.chromaAtMutable(1, x, y)[0] == cast(u16, (2 * (40 + y))))
                }
            }
        }

        // Exercise scalar remainders and fractional interpolation on gathered references.
        for motionX in [0_s16, -800, -799]
        {
            motion.mv[0, 0] = motionX
            for blockWidth in [5_u32, 7, 12, 13]
            {
                decoder.interPredict(0, 0, blockWidth, blockWidth, ref motion)
                for y in cast(s32, blockWidth)
                {
                    for x in cast(s32, blockWidth)
                    {
                        let sourceX = motionX == 0 ? x : 0
                        Swag.require(current.lumaAtMutable(x, y)[0] == cast(u16, (2 * (sourceX + y))))
                    }
                }

                for y in cast(s32, (blockWidth / 2))
                {
                    for x in cast(s32, (blockWidth / 2))
                    {
                        let sourceX = motionX == 0 ? x : 0
                        Swag.require(current.chromaAtMutable(0, x, y)[0] == cast(u16, (2 * (20 + sourceX + y))))
                        Swag.require(current.chromaAtMutable(1, x, y)[0] == cast(u16, (2 * (40 + sourceX + y))))
                    }
                }
            }
        }

        // Both fractional filters read a gathered reference clamped to its top-left sample.
        motion.mv[0, 0] = -799
        motion.mv[0, 1] = -799
        for blockWidth in [4_u32, 5, 8, 12, 16, 32]
        {
            for index in 64_u32 * 64
            {
                decoder.predSamples[index] = 0x5A5A
            }

            for index in 32_u32 * 32
            {
                decoder.residual[index] = 0x35353535
            }

            decoder.interPredict(0, 0, blockWidth, blockWidth, ref motion)
            for y in cast(s32, blockWidth)
            {
                for x in cast(s32, blockWidth)
                {
                    Swag.require(current.lumaAtMutable(x, y)[0] == 0)
                }
            }

            for y in cast(s32, (blockWidth / 2))
            {
                for x in cast(s32, (blockWidth / 2))
                {
                    Swag.require(current.chromaAtMutable(0, x, y)[0] == 40)
                    Swag.require(current.chromaAtMutable(1, x, y)[0] == 80)
                }
            }
        }
    }
}

// Bidirectional luma filtering uses decoder scratch when the window fits, and a separate
// buffer when it does not. Cover both sides of the capacity boundary with stale scratch.
#test
{
    var sps: Hevc.Sps
    sps.width           = 64
    sps.height          = 64
    sps.subWidthC       = 2
    sps.subHeightC      = 2
    sps.chromaArrayType = 1
    sps.bitDepthLuma    = 8
    sps.bitDepthChroma  = 8

    var current, reference: Hevc.Frame
    current.prepare(ref sps)
    reference.prepare(ref sps)
    for y in 64_s32
    {
        for x in 64_s32
        {
            reference.lumaAtMutable(x, y)[0] = 49
        }
    }

    for y in 32_s32
    {
        for x in 32_s32
        {
            reference.chromaAtMutable(0, x, y)[0] = 24
            reference.chromaAtMutable(1, x, y)[0] = 36
        }
    }

    var pps: Hevc.Pps
    pps.weightedBipred = true
    var decoder: Hevc.Decoder
    decoder.activeSps                            = ref sps
    decoder.activePps                            = ref pps
    decoder.current                              = ref current
    decoder.header.sliceType                     = Hevc.SliceTypeB
    decoder.header.hasWeights                    = true
    decoder.header.weights[0, 0].lumaWeight      = 2
    decoder.header.weights[0, 0].chromaWeight[0] = 2
    decoder.header.weights[0, 0].chromaWeight[1] = 2
    decoder.refList.frames[0, 0]                 = ref reference

    var motion: Hevc.PuMotion
    motion.predFlags = 1
    motion.refIdx    = [0, 0]
    motion.mv[0, 0]  = -799
    motion.mv[0, 1]  = -799
    for bitDepth in [8_u32, 10]
    {
        sps.bitDepthLuma   = bitDepth
        sps.bitDepthChroma = bitDepth
        for height in [56_u32, 57, 64]
        {
            for index in 64_u32 * 64
            {
                decoder.predSamples[index] = 0x5A5A
            }

            decoder.interPredict(0, 0, 64, height, ref motion)
            for y in cast(s32, height)
            {
                for x in 64_s32
                {
                    Swag.require(current.lumaAtMutable(x, y)[0] == 98)
                }
            }

            for y in cast(s32, (height / 2))
            {
                for x in 32_s32
                {
                    Swag.require(current.chromaAtMutable(0, x, y)[0] == 48)
                    Swag.require(current.chromaAtMutable(1, x, y)[0] == 72)
                }
            }
        }
    }
}

// Strong smoothing interpolates each edge in opposite storage directions and
// preserves both endpoints and the corner, including the 10-bit maximum.
#test
{
    var reference: Hevc.IntraReference
    reference.size  = 32
    reference.count = 129
    var seed = 0x43A0CB16_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = (1_u32 << bitDepth) - 1
        for iteration in 128_u32
        {
            seed = seed * #wrap 1664525 + #wrap 1013904223
            let corner = iteration == 0 ? maximum : (seed >> 16) & maximum
            seed = seed * #wrap 1664525 + #wrap 1013904223
            let top = iteration == 0 ? maximum : (seed >> 16) & maximum
            seed = seed * #wrap 1664525 + #wrap 1013904223
            let left = iteration == 0 ? maximum : (seed >> 16) & maximum
            reference.setCorner(cast(u16, corner))
            reference.setTop(63, cast(u16, top))
            reference.setLeft(63, cast(u16, left))
            Hevc.smoothStrongReference(ref reference, cast(u16, corner), cast(u16, top), cast(u16, left))
            for index in 63_u32
            {
                let weight       = index + 1
                let expectedTop  = ((64 - weight) * corner + weight * top + 32) >> 6
                let expectedLeft = ((64 - weight) * corner + weight * left + 32) >> 6
                Swag.require(reference.top(index) == cast(u16, expectedTop))
                Swag.require(reference.left(index) == cast(u16, expectedLeft))
            }

            Swag.require(reference.corner() == cast(u16, corner))
            Swag.require(reference.top(63) == cast(u16, top))
            Swag.require(reference.left(63) == cast(u16, left))
        }
    }
}

// Normal intra reference smoothing is the same symmetric three-tap filter
// across the reversed left edge, the corner and the forward top edge.
#test
{
    var sps:     Hevc.Sps
    var decoder: Hevc.Decoder
    decoder.activeSps = ref sps
    var reference: Hevc.IntraReference
    var original:  [129] u16
    var seed = 0xAB72D851_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = (1_u32 << bitDepth) - 1
        for log2Size in [3_u32, 4, 5]
        {
            let size = 1_u32 << log2Size
            reference.size  = size
            reference.count = 4 * size + 1
            for iteration in 32_u32
            {
                for index in reference.count
                {
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    let value = iteration == 0 ? maximum : (seed >> 16) & maximum
                    reference.samples[index] = cast(u16, value)
                    original[index] = cast(u16, value)
                }

                decoder.filterReference(ref reference, size, log2Size, 0, 0, bitDepth)
                Swag.require(reference.samples[0] == original[0])
                for index in 1 until reference.count - 1
                {
                    let value = cast(u32, original[index - 1]) + 2 * cast(u32, original[index]) + cast(u32, original[index + 1]) + 2
                    Swag.require(reference.samples[index] == cast(u16, (value >> 2)))
                }

                Swag.require(reference.samples[reference.count - 1] == original[reference.count - 1])
            }
        }
    }
}

// Reference gathering, substitution and smoothing must not depend on the
// previous contents of the shared intra scratch, even at picture boundaries.
#test
{
    // The place of a sample in the z-order of its coding tree block, clause 6.5.2.
    func zOrder(x, y: s32)->u32
    {
        var result: u32
        for bit in 2 until 6_u32
        {
            result |= ((cast(u32, x) >> bit) & 1) << (2 * bit)
            result |= ((cast(u32, y) >> bit) & 1) << (2 * bit + 1)
        }

        return result
    }

    var sps: Hevc.Sps
    sps.width                = 64
    sps.height               = 64
    sps.widthInCtbs          = 1
    sps.ctbLog2Size          = 6
    sps.subWidthC            = 2
    sps.subHeightC           = 2
    sps.chromaArrayType      = 1
    sps.strongIntraSmoothing = true
    sps.bitDepthLuma         = 8
    sps.bitDepthChroma       = 8
    var pps:   Hevc.Pps
    var frame: Hevc.Frame
    frame.prepare(ref sps)
    for y in 64_s32
    {
        for x in 64_s32
        {
            frame.lumaAtMutable(x, y)[0] = cast(u16, ((x * 13 + y * 7) & 255))
        }
    }

    for y in 32_s32
    {
        for x in 32_s32
        {
            frame.chromaAtMutable(0, x, y)[0] = cast(u16, ((x * 17 + y * 11) & 255))
            frame.chromaAtMutable(1, x, y)[0] = cast(u16, ((x * 19 + y * 3) & 255))
        }
    }

    var decoder: Hevc.Decoder
    decoder.activeSps    = ref sps
    decoder.activePps    = ref pps
    decoder.current      = ref frame
    decoder.gridWidth    = 16
    decoder.ctbRsToTs    = Hevc.Decoder.sized(ref decoder.tables.ctbRsToTs, 1)
    decoder.tileId       = Hevc.Decoder.sized(ref decoder.tables.tileId, 1)
    decoder.ctbSliceAddr = Hevc.Decoder.sized(ref decoder.tables.ctbSliceAddr, 1)
    var expected: [32 * 32] u16
    for log2Size in [2_u32, 3, 4, 5]
    {
        let size = 1_u32 << log2Size
        for position in 4_u32
        {
            for component in [0_u32, 1, 2]
            {
                // Blocks lie on the grid of their own size, and only 4:4:4 codes 32 chroma samples.
                let side = cast(s32, component == 0 ? size : size * 2)
                if side == 64
                {
                    continue
                }

                let xLuma = (position & 1) != 0 ? Math.max(side, 16) : 0_s32
                let yLuma = (position & 2) != 0 ? Math.max(side, 16) : 0_s32
                let x     = component == 0 ? xLuma : xLuma / 2
                let y     = component == 0 ? yLuma : yLuma / 2
                var reference: Hevc.IntraReference
                decoder.gatherReference(ref reference, x, y, xLuma, yLuma, size, component, 8)
                let step  = component == 0 ? 4_u32 : 2_u32
                let scale = component == 0 ? 1_s32 : 2_s32
                for index in 2 * size
                {
                    let group     = (index / step) * step
                    let xTop      = xLuma + cast(s32, group) * scale
                    let available = yLuma > 0 and xTop < 64 and zOrder(xTop, yLuma - 1) < zOrder(xLuma, yLuma)
                    Swag.require(reference.available[2 * size + 1 + index] == available)
                    if available
                    {
                        let sampleX = x + cast(s32, index)
                        let sample  = component == 0 ? frame.lumaAtMutable(sampleX, y - 1)[0] : frame.chromaAtMutable(component - 1, sampleX, y - 1)[0]
                        Swag.require(reference.top(index) == sample)
                    }
                }

                for index in 2 * size
                {
                    let group     = (index / step) * step
                    let yLeft     = yLuma + cast(s32, group) * scale
                    let available = xLuma > 0 and yLeft < 64 and zOrder(xLuma - 1, yLeft) < zOrder(xLuma, yLuma)
                    Swag.require(reference.available[2 * size - 1 - index] == available)
                    if available
                    {
                        let sampleY = y + cast(s32, index)
                        let sample  = component == 0 ? frame.lumaAtMutable(x - 1, sampleY)[0] : frame.chromaAtMutable(component - 1, x - 1, sampleY)[0]
                        Swag.require(reference.left(index) == sample)
                    }
                }

                for mode in 35_u32
                {
                    for index in decoder.residual.count
                    {
                        decoder.residual[index] = 0x35353535
                    }

                    decoder.intraPredict(x, y, xLuma, yLuma, log2Size, component, mode)
                    for index in size * size
                    {
                        expected[index] = decoder.predSamples[index]
                    }

                    for index in decoder.residual.count
                    {
                        decoder.residual[index] = -0x5A5A5A5A
                    }

                    decoder.intraPredict(x, y, xLuma, yLuma, log2Size, component, mode)
                    for index in size * size
                    {
                        Swag.require(decoder.predSamples[index] == expected[index])
                    }
                }
            }
        }
    }
}

// The angular reference copy preserves corner and edge order for both
// orientations and does not write past the selected reference length.
#test
{
    var reference: Hevc.IntraReference
    var main:      [66] u16
    var seed = 0x5690A13B_u32
    for size in [4_u32, 8, 16, 32]
    {
        reference.size = size
        for index in 4 * size + 1
        {
            seed = seed * #wrap 1664525 + #wrap 1013904223
            reference.samples[index] = cast(u16, ((seed >> 16) & 1023))
        }

        for vertical in [false, true]
        {
            for extended in [false, true]
            {
                for index in main.count
                {
                    main[index] = 0x5A5A
                }

                let count = extended ? 2 * size : size
                Hevc.prepareAngularMain(ref reference, ref main[0], size, vertical, extended)
                Swag.require(main[0] == reference.corner())
                for index in count
                {
                    let expected = vertical ? reference.top(index) : reference.left(index)
                    Swag.require(main[index + 1] == expected)
                }

                Swag.require(main[count + 1] == 0x5A5A)
            }
        }
    }
}

// Angular prediction must not depend on old residual scratch, including the
// extra lanes read by vector loads and the negative-angle reference extension.
#test
{
    var reference: Hevc.IntraReference
    var decoder:   Hevc.Decoder
    var expected:  [32 * 32] u16
    var seed = 0x91C2E86D_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = (1_u32 << bitDepth) - 1
        for log2Size in [2_u32, 3, 4, 5]
        {
            let size = 1_u32 << log2Size
            reference.size = size
            for index in 4 * size + 1
            {
                seed = seed * #wrap 1664525 + #wrap 1013904223
                reference.samples[index] = cast(u16, ((seed >> 16) & maximum))
            }

            for mode in 2_u32 to 34
            {
                for component in [0_u32, 1]
                {
                    for index in decoder.residual.count
                    {
                        decoder.residual[index] = 0x35353535
                    }

                    decoder.predictAngular(ref reference, size, component, mode, bitDepth)
                    for index in size * size
                    {
                        expected[index] = decoder.predSamples[index]
                    }

                    for index in decoder.residual.count
                    {
                        decoder.residual[index] = -0x5A5A5A5A
                    }

                    decoder.predictAngular(ref reference, size, component, mode, bitDepth)
                    for index in size * size
                    {
                        Swag.require(decoder.predSamples[index] == expected[index])
                    }
                }
            }
        }
    }
}

// Vertical angular rows cover integral and fractional displacements in both
// directions, with exact four-column stores and a sentinel after the block.
#test
{
    var main:   [160] u16
    var output: [32 * 32 + 1] u16
    var seed = 0x18BFA293_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = (1_u32 << bitDepth) - 1
        for size in [4_u32, 8, 16, 32]
        {
            for angle in [-32_s32, -26, -17, -9, -2, 0, 2, 9, 17, 26, 32]
            {
                for i in main.count
                {
                    seed    = seed * #wrap 1664525 + #wrap 1013904223
                    main[i] = cast(u16, (angle == 17 ? maximum : (seed >> 16) & maximum))
                }

                output[size * size] = 0x5A5A
                Hevc.predictAngularVertical(ref main[64], ref output[0], size, angle)
                for row in size
                {
                    let step  = cast(s32, (row + 1)) * angle
                    let shift = step >> 5
                    let blend = step & 31
                    for x in size
                    {
                        let base     = cast(u32, (64 + shift + 1 + cast(s32, x)))
                        let first    = cast(u32, main[base])
                        let second   = cast(u32, main[base + 1])
                        let expected = ((32 - cast(u32, blend)) * first + cast(u32, blend) * second + 16) >> 5
                        Swag.require(output[row * size + x] == cast(u16, expected))
                    }
                }

                Swag.require(output[size * size] == 0x5A5A)
                if angle == 0
                {
                    Hevc.predictAngularHorizontalZero(ref main[64], ref output[0], size)
                }
                else if size == 4
                {
                    Hevc.predictAngularHorizontal4(ref main[64], ref output[0], angle)
                }
                else
                {
                    Hevc.predictAngularHorizontalPacked(ref main[64], ref output[0], size, angle)
                }

                for column in size
                {
                    let step  = cast(s32, (column + 1)) * angle
                    let shift = step >> 5
                    let blend = step & 31
                    for y in size
                    {
                        let base     = cast(u32, (64 + shift + 1 + cast(s32, y)))
                        let first    = cast(u32, main[base])
                        let second   = cast(u32, main[base + 1])
                        let expected = ((32 - cast(u32, blend)) * first + cast(u32, blend) * second + 16) >> 5
                        Swag.require(output[y * size + column] == cast(u16, expected))
                    }
                }

                Swag.require(output[size * size] == 0x5A5A)
            }
        }
    }
}

// The horizontal angular edge correction rounds signed differences and clips
// to the bit-depth range without writing beyond the row.
#test
{
    var reference: Hevc.IntraReference
    var output:    [16 * 16 + 1] u16
    var seed = 0x7DB21349_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = cast(s32, ((1_u32 << bitDepth) - 1))
        for size in [4_u32, 8, 16]
        {
            reference.size = size
            for iteration in 128_u32
            {
                seed = seed * #wrap 1664525 + #wrap 1013904223
                let corner = iteration == 0 ? maximum : cast(s32, ((seed >> 16) & cast(u32, maximum)))
                seed = seed * #wrap 1664525 + #wrap 1013904223
                let left = iteration == 0 ? 0 : cast(s32, ((seed >> 16) & cast(u32, maximum)))
                reference.setCorner(cast(u16, corner))
                reference.setLeft(0, cast(u16, left))
                for x in size
                {
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    reference.setTop(x, cast(u16, ((seed >> 16) & cast(u32, maximum))))
                    if x != 0
                    {
                        seed = seed * #wrap 1664525 + #wrap 1013904223
                        reference.setLeft(x, cast(u16, ((seed >> 16) & cast(u32, maximum))))
                    }
                }

                output[size] = 0x5A5A
                Hevc.blendAngularTopEdge(ref reference, ref output[0], size, maximum)
                for x in size
                {
                    let expected = Math.clamp(left + ((cast(s32, reference.top(x)) - corner) >> 1), 0, maximum)
                    Swag.require(output[x] == cast(u16, expected))
                }

                Swag.require(output[size] == 0x5A5A)
                for index in size * size + 1
                {
                    output[index] = 0x5A5A
                }

                Hevc.blendAngularLeftEdge(ref reference, ref output[0], size, maximum)
                let top = cast(s32, reference.top(0))
                for y in size
                {
                    let expected = Math.clamp(top + ((cast(s32, reference.left(y)) - corner) >> 1), 0, maximum)
                    Swag.require(output[y * size] == cast(u16, expected))
                    for x in 1 until size
                    {
                        Swag.require(output[y * size + x] == 0x5A5A)
                    }
                }

                Swag.require(output[size * size] == 0x5A5A)
            }
        }
    }
}

// DC prediction fills the whole block, then blends only the luma edges of
// blocks smaller than 32 samples. Keep the next sample untouched.
#test
{
    var reference: Hevc.IntraReference
    var decoder:   Hevc.Decoder
    var seed = 0x62EA417F_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = (1_u32 << bitDepth) - 1
        for log2Size in [2_u32, 3, 4, 5]
        {
            let size = 1_u32 << log2Size
            reference.size = size
            for iteration in 32_u32
            {
                var sum = size
                for index in size
                {
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    let top = iteration == 0 ? maximum : (seed >> 16) & maximum
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    let left = iteration == 0 ? maximum : (seed >> 16) & maximum
                    reference.setTop(index, cast(u16, top))
                    reference.setLeft(index, cast(u16, left))
                    sum += top + left
                }

                let dc = sum >> (log2Size + 1)
                for component in [0_u32, 1, 2]
                {
                    decoder.predSamples[size * size] = 0x5A5A
                    decoder.predictDc(ref reference, size, log2Size, component)
                    for y in size
                    {
                        for x in size
                        {
                            var expected = dc
                            if component == 0 and size < 32
                            {
                                if x == 0 and y == 0
                                {
                                    expected = (cast(u32, reference.left(0)) + 2 * dc + cast(u32, reference.top(0)) + 2) >> 2
                                }
                                else if y == 0
                                {
                                    expected = (cast(u32, reference.top(x)) + 3 * dc + 2) >> 2
                                }
                                else if x == 0
                                {
                                    expected = (cast(u32, reference.left(y)) + 3 * dc + 2) >> 2
                                }
                            }

                            Swag.require(decoder.predSamples[y * size + x] == cast(u16, expected))
                        }
                    }

                    Swag.require(decoder.predSamples[size * size] == 0x5A5A)
                }
            }
        }
    }
}

// Planar prediction uses unsigned 16-bit sums up to the Main10 maximum.
// Compare all output samples and preserve the sentinel beyond the block.
#test
{
    var reference:   Hevc.IntraReference
    var destination: [32 * 32 + 1] u16
    var seed = 0x63A21F89_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = (1_u32 << bitDepth) - 1
        for log2Size in [2_u32, 3, 4, 5]
        {
            let size = 1_u32 << log2Size
            reference.size = size
            for iteration in 32_u32
            {
                for index in size + 1
                {
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    let top = iteration == 0 ? maximum : (seed >> 16) & maximum
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    let left = iteration == 0 ? maximum : (seed >> 16) & maximum
                    reference.setTop(index, cast(u16, top))
                    reference.setLeft(index, cast(u16, left))
                }

                destination[size * size] = 0x5A5A
                if size == 4
                {
                    Hevc.predictPlanar4(ref reference, ref destination[0])
                }
                else
                {
                    Hevc.predictPlanarPacked(ref reference, ref destination[0], size, log2Size)
                }

                let right  = cast(u32, reference.top(size))
                let bottom = cast(u32, reference.left(size))
                for y in size
                {
                    let left = cast(u32, reference.left(y))
                    for x in size
                    {
                        let value = (size - 1 - x) * left + (x + 1) * right + (size - 1 - y) * cast(u32, reference.top(x)) + (y + 1) * bottom + size
                        Swag.require(destination[y * size + x] == cast(u16, (value >> (log2Size + 1))))
                    }
                }

                Swag.require(destination[size * size] == 0x5A5A)
            }
        }
    }
}

// Bypass and skipped transforms preserve signed coefficients, scaling and
// rounding for every block size without writing past the residual block.
#test
{
    var sps:     Hevc.Sps
    var pps:     Hevc.Pps
    var decoder: Hevc.Decoder
    decoder.activeSps = ref sps
    decoder.activePps = ref pps
    var seed = 0x825B9F31_u32
    for bitDepth in [8_u32, 10]
    {
        sps.bitDepthLuma   = bitDepth
        sps.bitDepthChroma = bitDepth
        for log2Size in [2_u32, 3, 4, 5]
        {
            let size  = 1_u32 << log2Size
            let count = size * size
            var block: Hevc.TransformBlock
            block.size     = size
            block.log2Size = log2Size
            block.qp       = 20
            decoder.coefficientColumns = cast(u32, ((1_u64 << size) - 1))
            for x in size
            {
                decoder.coefficientRows[x] = decoder.coefficientColumns
            }

            for index in count
            {
                seed = seed * #wrap 1664525 + #wrap 1013904223
                decoder.coefficients[index] = cast #wrap(s16, (seed >> 16))
                decoder.residual[index]     = 0x35353535
            }

            if count < 1024
            {
                decoder.residual[count] = 0x35353535
            }

            block.bypass = true
            decoder.reconstructResidual(ref block)
            for index in count
            {
                Swag.require(decoder.residual[index] == cast(s32, decoder.coefficients[index]))
            }

            if count < 1024
            {
                Swag.require(decoder.residual[count] == 0x35353535)
            }

            block.bypass        = false
            block.transformSkip = true
            decoder.reconstructResidual(ref block)
            let tsShift = 5 + cast(s32, log2Size)
            let bdShift = 20 - cast(s32, bitDepth)
            for index in count
            {
                let value = ((cast(s32, decoder.coefficients[index]) << tsShift) + (1 << (bdShift - 1))) >> bdShift
                Swag.require(decoder.residual[index] == value)
            }

            if count < 1024
            {
                Swag.require(decoder.residual[count] == 0x35353535)
            }
        }
    }
}

// Four-sample residual rows clip exactly in both reconstruction paths and leave the
// surrounding samples untouched, including at an unaligned block position.
#test
{
    var sps: Hevc.Sps
    sps.width           = 16
    sps.height          = 16
    sps.subWidthC       = 2
    sps.subHeightC      = 2
    sps.chromaArrayType = 1
    sps.bitDepthLuma    = 8
    sps.bitDepthChroma  = 8
    var frame: Hevc.Frame
    frame.prepare(ref sps)
    var decoder: Hevc.Decoder
    decoder.activeSps = ref sps
    decoder.current   = ref frame
    var seed = 0x2A72F8D5_u32
    for bitDepth in [8_u32, 10]
    {
        sps.bitDepthLuma   = bitDepth
        sps.bitDepthChroma = bitDepth
        let maximum = cast(s32, ((1_u32 << bitDepth) - 1))
        for component in 3_u32
        {
            var block: Hevc.TransformBlock
            block.x         = component == 0 ? 1 : 2
            block.y         = component == 0 ? 1 : 2
            block.size      = 4
            block.component = component
            let origin = component == 0 ? frame.lumaAtMutable(0, 0) : frame.chromaAtMutable(component - 1, 0, 0)
            let stride = component == 0 ? frame.strideLuma : frame.strideChroma
            for _ in 64
            {
                var expected: [6, 6] u16
                for y in 6_u64
                {
                    for x in 6_u64
                    {
                        seed = seed * #wrap 1664525 + #wrap 1013904223
                        let value = cast(u16, ((seed >> 16) & cast(u32, maximum)))
                        origin[y * stride + x] = value
                        expected[y, x]         = value
                    }
                }

                for y in 4_u64
                {
                    for x in 4_u64
                    {
                        seed = seed * #wrap 1664525 + #wrap 1013904223
                        let residual = cast(s32, ((seed >> 16) & 4095)) - 2048
                        decoder.residual[y * 4 + x]    = residual
                        decoder.predSamples[y * 4 + x] = expected[y + 1, x + 1]
                        expected[y + 1, x + 1]         = cast(u16, Math.clamp(cast(s32, expected[y + 1, x + 1]) + residual, 0, maximum))
                    }
                }

                decoder.addResidualInPlace(ref block)
                for y in 6_u64
                {
                    for x in 6_u64
                    {
                        Swag.require(origin[y * stride + x] == expected[y, x])
                    }
                }

                for y in 4_u64
                {
                    for x in 4_u64
                    {
                        origin[(y + 1) * stride + x + 1] = 0x5A5A
                    }
                }

                decoder.addResidual(ref block, true)
                for y in 6_u64
                {
                    for x in 6_u64
                    {
                        Swag.require(origin[y * stride + x] == expected[y, x])
                    }
                }

                decoder.addResidual(ref block, false)
                for y in 4_u64
                {
                    for x in 4_u64
                    {
                        Swag.require(origin[(y + 1) * stride + x + 1] == decoder.predSamples[y * 4 + x])
                    }
                }
            }
        }
    }
}

// Horizontal chroma deblocking processes two adjacent samples without reading or
// writing their neighbours. Compare the packed result to the normative scalar formula.
#test
{
    const Stride = 7_u64
    var samples:  [Stride * 4] u16
    var expected: [Stride * 4] u16
    var seed = 0x931BE27D_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = cast(s32, ((1_u32 << bitDepth) - 1))
        for tc in [1_s32, 2, 4, 16, 96]
        {
            for _ in 256
            {
                for index in samples.count
                {
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    samples[index]  = cast(u16, ((seed >> 16) & cast(u32, maximum)))
                    expected[index] = samples[index]
                }

                for lane in 2_u64
                {
                    let p1    = cast(s32, expected[1 + lane])
                    let p0    = cast(s32, expected[Stride + 1 + lane])
                    let q0    = cast(s32, expected[2 * Stride + 1 + lane])
                    let q1    = cast(s32, expected[3 * Stride + 1 + lane])
                    let delta = Math.clamp((((q0 - p0) << 2) + p1 - q1 + 4) >> 3, -tc, tc)
                    expected[Stride + 1 + lane]     = cast(u16, Math.clamp(p0 + delta, 0, maximum))
                    expected[2 * Stride + 1 + lane] = cast(u16, Math.clamp(q0 - delta, 0, maximum))
                }

                Hevc.filterChromaPair(ref samples[2 * Stride + 1], cast(s64, Stride), tc, maximum)
                Swag.require(samples == expected)
            }
        }
    }
}

// The vertical pair reads two rows and writes only p0 and q0 in each.
#test
{
    const Stride = 7_u64
    var samples:  [Stride * 2] u16
    var expected: [Stride * 2] u16
    var seed = 0x817F3C21_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = cast(s32, ((1_u32 << bitDepth) - 1))
        for tc in [1_s32, 2, 4, 16, 96]
        {
            for _ in 256
            {
                for index in samples.count
                {
                    seed = seed * #wrap 1664525 + #wrap 1013904223
                    samples[index]  = cast(u16, ((seed >> 16) & cast(u32, maximum)))
                    expected[index] = samples[index]
                }

                for row in 2_u64
                {
                    let base  = row * Stride
                    let p1    = cast(s32, expected[base])
                    let p0    = cast(s32, expected[base + 1])
                    let q0    = cast(s32, expected[base + 2])
                    let q1    = cast(s32, expected[base + 3])
                    let delta = Math.clamp((((q0 - p0) << 2) + p1 - q1 + 4) >> 3, -tc, tc)
                    expected[base + 1] = cast(u16, Math.clamp(p0 + delta, 0, maximum))
                    expected[base + 2] = cast(u16, Math.clamp(q0 - delta, 0, maximum))
                }

                Hevc.filterChromaVerticalPair(ref samples[2], cast(s64, Stride), tc, maximum)
                Swag.require(samples == expected)
            }
        }
    }
}

// Compare all four transposed luma lines to the scalar filter, including the
// weak-filter rejection and both optional sides. Sentinel samples surround each row.
#test
{
    const Stride = 13_u64
    var decoder:  Hevc.Decoder
    var samples:  [Stride * 4] u16
    var expected: [Stride * 4] u16
    var seed = 0x15BDE271_u32
    for bitDepth in [8_u32, 10]
    {
        let maximum = cast(s32, ((1_u32 << bitDepth) - 1))
        for tc in [1_s32, 2, 16, 96]
        {
            for strong in [false, true]
            {
                for filterP in [false, true]
                {
                    for filterQ in [false, true]
                    {
                        for _ in 128
                        {
                            for index in samples.count
                            {
                                seed = seed * #wrap 1664525 + #wrap 1013904223
                                samples[index]  = cast(u16, ((seed >> 16) & cast(u32, maximum)))
                                expected[index] = samples[index]
                            }

                            for row in 4_u64
                            {
                                let base = row * Stride + 5
                                let p3   = cast(s32, expected[base - 4])
                                let p2   = cast(s32, expected[base - 3])
                                let p1   = cast(s32, expected[base - 2])
                                let p0   = cast(s32, expected[base - 1])
                                let q0   = cast(s32, expected[base])
                                let q1   = cast(s32, expected[base + 1])
                                let q2   = cast(s32, expected[base + 2])
                                let q3   = cast(s32, expected[base + 3])
                                if strong
                                {
                                    let limit = 2 * tc
                                    expected[base - 1] = cast(u16, Math.clamp((p2 + 2 * p1 + 2 * p0 + 2 * q0 + q1 + 4) >> 3, p0 - limit, p0 + limit))
                                    expected[base - 2] = cast(u16, Math.clamp((p2 + p1 + p0 + q0 + 2) >> 2, p1 - limit, p1 + limit))
                                    expected[base - 3] = cast(u16, Math.clamp((2 * p3 + 3 * p2 + p1 + p0 + q0 + 4) >> 3, p2 - limit, p2 + limit))
                                    expected[base]     = cast(u16, Math.clamp((p1 + 2 * p0 + 2 * q0 + 2 * q1 + q2 + 4) >> 3, q0 - limit, q0 + limit))
                                    expected[base + 1] = cast(u16, Math.clamp((p0 + q0 + q1 + q2 + 2) >> 2, q1 - limit, q1 + limit))
                                    expected[base + 2] = cast(u16, Math.clamp((p0 + q0 + q1 + 3 * q2 + 2 * q3 + 4) >> 3, q2 - limit, q2 + limit))
                                }
                                else
                                {
                                    var delta = (9 * (q0 - p0) - 3 * (q1 - p1) + 8) >> 4
                                    if Math.abs(delta) < tc * 10
                                    {
                                        delta = Math.clamp(delta, -tc, tc)
                                        expected[base - 1] = cast(u16, Math.clamp(p0 + delta, 0, maximum))
                                        expected[base]     = cast(u16, Math.clamp(q0 - delta, 0, maximum))
                                        if filterP
                                        {
                                            let half = tc >> 1
                                            let move = Math.clamp((((p2 + p0 + 1) >> 1) - p1 + delta) >> 1, -half, half)
                                            expected[base - 2] = cast(u16, Math.clamp(p1 + move, 0, maximum))
                                        }

                                        if filterQ
                                        {
                                            let half = tc >> 1
                                            let move = Math.clamp((((q2 + q0 + 1) >> 1) - q1 - delta) >> 1, -half, half)
                                            expected[base + 1] = cast(u16, Math.clamp(q1 + move, 0, maximum))
                                        }
                                    }
                                }
                            }

                            decoder.filterLumaVerticalQuad(ref samples[5], cast(s64, Stride), strong, filterP, filterQ, tc, maximum)
                            Swag.require(samples == expected)
                        }
                    }
                }
            }
        }
    }
}

// A stream can begin at a clean random access point whose leading pictures predict from what came
// before it. Those pictures are decoded from references that were never there, and clause 8.1.3
// says not to show them: they precede the point in output order, so keeping them would put wrong
// pictures before the first real one. The rank each would have had is answered by the first
// picture that is shown, and everything after it is what any other decoder produces.
#test
{
    var reader = expect Reader.open(videoFixturePath("edited-open-group-start.mkv"))
    Swag.require(reader.width() == 96 and reader.height() == 64)

    let reference = expect File.readAllBytes(videoFixturePath("edited-open-group-start.yuv").toString())
    let bytes     = reference.toSlice()
    let frameSize = 96 * 64 * 3 / 2
    const Skipped = 4_u64

    var frame: PlanarFrame
    for rank in 12_u64
    {
        expect reader.decodeFramePlanesInto(ref frame, Skipped + rank)
        for y in 64_u64
        {
            for x in 96_u64
            {
                Swag.require(frame.luma[y * cast(u64, frame.strideLuma) + x] == bytes[rank * frameSize + y * 96 + x])
            }
        }
    }

    // Every rank the skipped pictures would have taken answers with the first one that is shown.
    var early: PlanarFrame
    expect reader.decodeFramePlanesInto(ref early, 0)
    for y in 64_u64
    {
        for x in 96_u64
        {
            Swag.require(early.luma[y * cast(u64, early.strideLuma) + x] == bytes[y * 96 + x])
        }
    }
}
