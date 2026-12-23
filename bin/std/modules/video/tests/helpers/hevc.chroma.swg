#global internal

using Core

// How many pictures the `ffmpeg-hevc-main4xx` fixtures hold.
const HevcFixtureFrames = 9_u64

// The checks below serve the formats whose chroma has every row: `chromaShift` is 1 for 4:2:2, where
// it has half the columns, and 0 for 4:4:4.

// Returns how many samples one picture holds.
func chromaPictureSize(width, height, chromaShift: u32)->u64
{
    let lumaSize = cast(u64, width) * height
    return lumaSize + 2 * (lumaSize >> chromaShift)
}

private func referenceSample(bytes: [*] const u8, offset, bytesPerSample: u64)->u16
{
    if bytesPerSample == 1
    {
        return bytes[offset]
    }

    return cast(u16, bytes[offset]) | (cast(u16, bytes[offset + 1]) << 8)
}

private func verifyPlane(actual: [..] const u8, expected: [*] const u8, bytesPerSample, rank: u64, sampleShift: u32)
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

// Requires `picture` to hold picture `rank` of `expected`, whose samples lose `sampleShift` bits.
func verifyPlanar(picture: *const PlanarFrame, expected: [..] const u8, width, height, chromaShift: u32, bytesPerSample, rank: u64, sampleShift: u32)
{
    let lumaSize   = cast(u64, width) * height
    let chromaSize = lumaSize >> chromaShift
    let offset     = rank * chromaPictureSize(width, height, chromaShift) * bytesPerSample
    let data       = expected.buffer + offset
    Swag.require(picture.width == cast(s32, width) and picture.height == cast(s32, height) and picture.isValid())
    Swag.require(picture.chromaShift == chromaShift and picture.chromaHeight() == cast(s32, height))
    Swag.require(picture.luma.count == lumaSize and
                 picture.chromaB.count == chromaSize and
                 picture.chromaR.count == chromaSize)
    verifyPlane(picture.luma.toSlice(), data, bytesPerSample, rank, sampleShift)
    verifyPlane(picture.chromaB.toSlice(), data + lumaSize * bytesPerSample, bytesPerSample, rank, sampleShift)
    verifyPlane(picture.chromaR.toSlice(), data + (lumaSize + chromaSize) * bytesPerSample, bytesPerSample, rank, sampleShift)
}

// Reads a fixture in each of its containers, forward and by seeking, and compares every picture.
func checkReaderFixture(stem: string, width, height, chromaShift: u32, bytesPerSample: u64, extensions: [..] const string, sampleShift = 2_u32)
{
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    Swag.require(reference.count == HevcFixtureFrames * chromaPictureSize(width, height, chromaShift) * bytesPerSample)
    for extension in extensions
    {
        var reader = expect Reader.open(videoFixturePath(Format.toString("%.%",
                                                                         stem,
                                                                         extension).toString()))
        Swag.require(reader.hasPlanarFrames())

        var frame: PlanarFrame
        for rank in HevcFixtureFrames
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            verifyPlanar(ref frame, reference.toSlice(), width, height, chromaShift, bytesPerSample, rank, sampleShift)
        }

        Swag.require(reader.frameCount() == HevcFixtureFrames and reader.syncFrameAt(1) == 6)
        for rank in [1_u64, 6, 8, 0, 5]
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            verifyPlanar(ref frame, reference.toSlice(), width, height, chromaShift, bytesPerSample, rank, sampleShift)
        }
    }
}

private func verifyNative(picture: *Hevc.Frame, expected: [..] const u8, chromaShift: u32, bytesPerSample, rank: u64)
{
    let width  = picture.visibleWidth
    let height = picture.visibleHeight
    var offset = rank * chromaPictureSize(width, height, chromaShift) * bytesPerSample
    Swag.require(picture.subHeightC == 1 and picture.subWidthC == 1 << chromaShift)
    for component in 3
    {
        let luma   = component == 0
        let stride = luma ? picture.strideLuma : picture.strideChroma
        let plane  = luma ? picture.luma.storage() : (component == 1 ? picture.chromaB.storage() : picture.chromaR.storage())
        let shift  = luma ? 0_u32 : chromaShift
        let start  = (cast(u64, Hevc.FramePadding) + picture.cropTop) * stride +
                     cast(u64, Hevc.FramePadding) + (picture.cropLeft << (chromaShift - shift))
        for y in height
        {
            let row = plane + start + cast(u64, y) * stride
            for x in width >> shift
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

// Decodes the elementary stream of a fixture and compares the samples at their coded depth.
func checkNativeFixture(stem: string, chromaShift: u32, bytesPerSample: u64, frameCount = HevcFixtureFrames)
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

            verifyNative(picture, reference.toSlice(), chromaShift, bytesPerSample, first + cast(u64, picture.poc))
            decoder.finishedFrame = null
            count += 1
        }
    }

    let last     = unwrap expect decoder.finishPicture()
    let lastRank = last.isIrap ? count : first + cast(u64, last.poc)
    verifyNative(last, reference.toSlice(), chromaShift, bytesPerSample, lastRank)
    Swag.require(count + 1 == frameCount)
}

// Predicts a 64x64 block with vectors that reach beyond the padding, and requires the chroma filter
// of the format down its full height.
func checkTallChromaPrediction(chromaShift: u32)
{
    var sps: Hevc.Sps
    sps.width           = 64
    sps.height          = 64
    sps.subWidthC       = 1 << chromaShift
    sps.subHeightC      = 1
    sps.chromaArrayType = 3 - chromaShift
    sps.bitDepthLuma    = 10
    sps.bitDepthChroma  = 10
    var current, reference: Hevc.Frame
    current.prepare(ref sps)
    reference.prepare(ref sps)

    for y in 64_s32
    {
        for x in 64_s32 >> chromaShift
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

            for x in 64_s32 >> chromaShift
            {
                Swag.require(current.chromaAtMutable(0, x, y)[0] == cast(u16, ((sum + 32) >> 6)))
            }
        }
    }
}
