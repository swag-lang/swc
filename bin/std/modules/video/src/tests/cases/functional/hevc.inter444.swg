#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const FrameCount = 9_u64

func referenceSample(bytes: [*] const u8, offset, bytesPerSample: u64)->u16
{
    if bytesPerSample == 1
    {
        return bytes[offset]
    }

    return cast(u16, bytes[offset]) | (cast(u16, bytes[offset + 1]) << 8)
}

func verifyPlane(actual: [..] const u8, expected: [*] const u8, bytesPerSample, rank: u64, sampleShift: u32)
{
    if bytesPerSample == 1
    {
        Swag.require(Memory.compare(actual.buffer, expected, actual.count) == 0)
        return
    }

    let rounding = 1_u32 << (sampleShift - 1)
    for index in actual.count
    {
        let sample = cast(u32, referenceSample(expected, index * bytesPerSample, bytesPerSample))
        let wanted = cast(u8, Math.min((sample + rounding) >> sampleShift, 255_u32))
        if actual[index] != wanted
        {
            Swag.print("frame ", rank, " plane sample ", index, ": ", actual[index], " != ", wanted)
            Swag.require(false)
        }
    }
}

func verifyPlanar(picture: *const PlanarFrame, expected: [..] const u8, width, height: u32, bytesPerSample, rank: u64, sampleShift: u32)
{
    let lumaSize   = cast(u64, width) * height
    let chromaSize = lumaSize
    let offset     = rank * (lumaSize + 2 * chromaSize) * bytesPerSample
    let data       = expected.buffer + offset
    Swag.require(picture.width == cast(s32, width) and picture.height == cast(s32, height) and picture.isValid())
    Swag.require(picture.chromaShift == 0 and picture.chromaHeight() == cast(s32, height))
    Swag.require(picture.luma.count == lumaSize and
                 picture.chromaB.count == chromaSize and
                 picture.chromaR.count == chromaSize)
    verifyPlane(picture.luma.toSlice(), data, bytesPerSample, rank, sampleShift)
    verifyPlane(picture.chromaB.toSlice(), data + lumaSize * bytesPerSample, bytesPerSample, rank, sampleShift)
    verifyPlane(picture.chromaR.toSlice(), data + (lumaSize + chromaSize) * bytesPerSample, bytesPerSample, rank, sampleShift)
}

func checkReaderFixture(stem: string, width, height: u32, bytesPerSample: u64, extensions: [..] const string, sampleShift = 2_u32)
{
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    Swag.require(reference.count == FrameCount * cast(u64, width) * height * 3 * bytesPerSample)
    for extension in extensions
    {
        var reader = expect Reader.open(videoFixturePath(Format.toString("%.%",
                                                                         stem,
                                                                         extension).toString()))
        Swag.require(reader.hasPlanarFrames())

        var frame: PlanarFrame
        for rank in FrameCount
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            verifyPlanar(ref frame, reference.toSlice(), width, height, bytesPerSample, rank, sampleShift)
        }

        Swag.require(reader.frameCount() == FrameCount and reader.syncFrameAt(1) == 6)
        for rank in [1_u64, 6, 8, 0, 5]
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            verifyPlanar(ref frame, reference.toSlice(), width, height, bytesPerSample, rank, sampleShift)
        }
    }
}

#test
{
    checkReaderFixture("ffmpeg-hevc-main444-8", 107, 73, 1, ["mp4", "hevc"])
}

// The ten-bit fixture uses the default quantization matrices.
#test
{
    checkReaderFixture("ffmpeg-hevc-main444-10", 96, 64, 2, ["mp4", "hevc", "mkv"])
}

#test
{
    checkReaderFixture("ffmpeg-hevc-main444-12", 107, 73, 2, ["mp4", "hevc", "mkv"], 4)
}

func verifyNative(picture: *Hevc.Frame, expected: [..] const u8, bytesPerSample: u64, rank: u64)
{
    let width  = picture.visibleWidth
    let height = picture.visibleHeight
    var offset = rank * cast(u64, width) * height * 3 * bytesPerSample
    Swag.require(picture.subHeightC == 1 and picture.subWidthC == 1)
    for component in 3
    {
        let luma   = component == 0
        let stride = luma ? picture.strideLuma : picture.strideChroma
        let plane  = luma ? picture.luma.storage() : (component == 1 ? picture.chromaB.storage() : picture.chromaR.storage())
        let start  = (cast(u64, Hevc.FramePadding) + picture.cropTop) * stride +
                     cast(u64, Hevc.FramePadding) + picture.cropLeft
        for y in height
        {
            let row = plane + start + cast(u64, y) * stride
            for x in width
            {
                let sample = referenceSample(expected.buffer, offset, bytesPerSample)
                if row[x] != sample
                {
                    Swag.print("frame ", rank, ", component ", component, ", (", x, ", ", y, "): ", row[x], " != ", sample)
                    Swag.require(false)
                }

                offset += bytesPerSample
            }
        }
    }

    picture.outputNeeded = false
}

func checkNativeFixture(stem: string, bytesPerSample: u64, frameCount = FrameCount)
{
    let bytes     = expect File.readAllBytes(videoFixturePath(Format.toString("%.hevc", stem).toString()))
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    var source    = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var decoder: Hevc.Decoder
    var unit:    AnnexBNal
    var count = 0_u64
    var first = 0_u64
    while expect scanner.next(ref source, ref unit)
    {
        let started = expect decoder.readNalUnit(bytes.toSlice()[unit.payload until unit.payload + unit.size])
        if started and decoder.finishedFrame
        {
            let picture = decoder.finishedFrame
            if picture.isIrap
            {
                first = count
            }

            verifyNative(picture, reference.toSlice(), bytesPerSample, first + cast(u64, picture.poc))
            decoder.finishedFrame = null
            count += 1
        }
    }

    let last = unwrap expect decoder.finishPicture()
    let lastRank = last.isIrap ? count : first + cast(u64, last.poc)
    verifyNative(last, reference.toSlice(), bytesPerSample, lastRank)
    Swag.require(count + 1 == frameCount)
}

#test
{
    checkNativeFixture("ffmpeg-hevc-main444-8", 1)
    checkNativeFixture("ffmpeg-hevc-main444-10", 2)
    checkNativeFixture("ffmpeg-hevc-main444-12", 2)
}

// Checks the native transform output and the public planes of a short 4:4:4 fixture.
func checkNativeAndPlanarFixture(stem: string, width, height: u32, frameCount, bytesPerSample: u64, sampleShift: u32)
{
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    Swag.require(reference.count == frameCount * cast(u64, width) * height * 3 * bytesPerSample)
    checkNativeFixture(stem, bytesPerSample, frameCount)
    for extension in ["hevc", "mp4"]
    {
        let path   = videoFixturePath(Format.toString("%.%", stem, extension).toString())
        var reader = expect Reader.open(path)
        Swag.require(reader.hasPlanarFrames() and reader.frameCount() == frameCount)
        var frame: PlanarFrame
        for rank in [0_u64, frameCount - 1, 0, 1]
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            verifyPlanar(ref frame, reference.toSlice(), width, height, bytesPerSample, rank, sampleShift)
        }
    }
}

#test
{
    checkNativeAndPlanarFixture("hm-hevc-main444-12-transform-skip8", 64, 64, 2, 2, 4)
}

#test
{
    checkNativeAndPlanarFixture("hm-hevc-main444-12-rdpcm-skip", 128, 128, 5, 2, 4)
    checkNativeAndPlanarFixture("hm-hevc-main444-8-rdpcm-bypass", 128, 128, 5, 1, 0)
}

// A dependent substream restores all four adapted explicit RDPCM contexts.
#test
{
    var first, resumed: Hevc.CabacReader
    var saved:         Hevc.CabacState
    for initType in [1_u32, 2]
    {
        first.initContexts(initType, 22, explicitRdpcm: true)
        for index in 4_u32
        {
            let context = Hevc.CtxExplicitRdpcmFlag + index
            Swag.require(first.contexts[context] == 3)
            first.contexts[context] = cast(u8, 4 + index * 2)
        }

        first.save(ref saved)
        Swag.require(saved.valid)
        resumed.initContexts(initType, 38, explicitRdpcm: true)
        for index in 4_u32
        {
            Swag.require(resumed.contexts[Hevc.CtxExplicitRdpcmFlag + index] == 6)
        }

        resumed.restore(ref saved)
        for index in 4_u32
        {
            Swag.require(resumed.contexts[Hevc.CtxExplicitRdpcmFlag + index] == 4 + index * 2)
        }
    }
}

// The fractional vector requires a full-size chroma window outside the padding.
#test
{
    var sps: Hevc.Sps
    sps.width           = 64
    sps.height          = 64
    sps.subWidthC       = 1
    sps.subHeightC      = 1
    sps.chromaArrayType = 3
    sps.bitDepthLuma    = 10
    sps.bitDepthChroma  = 10
    var current, reference: Hevc.Frame
    current.prepare(ref sps)
    reference.prepare(ref sps)

    for y in 64_s32
    {
        for x in 64_s32
        {
            reference.chromaAtMutable(0, x, y)[0] = cast(u16, (100 + 3 * y + (y * y) % 29))
        }
    }

    reference.extendRows(0, 64)
    reference.extendBorders()
    var pps:     Hevc.Pps
    var decoder: Hevc.Decoder
    decoder.activeSps = ref sps
    decoder.activePps = ref pps
    decoder.current   = ref current
    decoder.refList.frames[0, 0] = ref reference

    var motion: Hevc.PuMotion
    motion.predFlags = 1
    motion.refIdx[0] = 0
    for mvY in [4_s16, -4, -6]
    {
        motion.mv[0, 0] = mvY == -6 ? -1201 : 0
        motion.mv[0, 1] = mvY
        decoder.interPredict(0, 0, 64, 64, ref motion)

        let whole    = cast(s32, mvY) >> 2
        let fraction = cast(u32, (cast(s32, mvY) & 3)) * 2
        for y in 64_s32
        {
            var sum = 0_s32
            for tap in 4_u32
            {
                let sourceY = Math.clamp(y + whole + cast(s32, tap) - 1, 0, 63)
                let sample  = cast(s32, reference.chromaAtMutable(0, 0, sourceY)[0])
                sum += sample * cast(s32, Hevc.ChromaFilter[fraction, tap])
            }

            for x in 64_s32
            {
                Swag.require(current.chromaAtMutable(0, x, y)[0] == cast(u16, ((sum + 32) >> 6)))
            }
        }
    }
}
