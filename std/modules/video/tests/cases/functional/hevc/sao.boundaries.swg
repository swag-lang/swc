#global private

using Core

// Four 32x32 coding tree blocks make every side and diagonal neighbour explicit.
#[Swag.NoCopy]
struct SaoPicture
{
    sps:     Hevc.Sps
    pps:     Hevc.Pps
    frame:   Hevc.Frame
    decoder: Hevc.Decoder
}

impl SaoPicture
{
    mtd initialize(width = 64_s32, height = 64_s32)
    {
        .sps.width          = cast(u32, width)
        .sps.height         = cast(u32, height)
        .sps.ctbSize        = 32
        .sps.widthInCtbs    = (cast(u32, width) + 31) / 32
        .sps.heightInCtbs   = (cast(u32, height) + 31) / 32
        .sps.sizeInCtbs     = .sps.widthInCtbs * .sps.heightInCtbs
        .sps.subWidthC      = 2
        .sps.subHeightC     = 2
        .sps.bitDepthLuma   = 8
        .sps.bitDepthChroma = 8
        .sps.saoEnabled     = true
        .frame.prepare(ref .sps)

        for y in height
        {
            for x in width
            {
                .frame.lumaAtMutable(x, y)[0] = 100
            }
        }

        .decoder.activeSps = ref .sps
        .decoder.activePps = ref .pps
        .decoder.current   = ref .frame
        .decoder.saoUsed   = true
        let blocks = cast(u64, .sps.sizeInCtbs)
        .decoder.sao           = Hevc.Decoder.sized(ref .decoder.tables.sao, blocks)
        .decoder.ctbRsToTs     = Hevc.Decoder.sized(ref .decoder.tables.ctbRsToTs, blocks)
        .decoder.tileId        = Hevc.Decoder.sized(ref .decoder.tables.tileId, blocks)
        .decoder.ctbSliceAddr  = Hevc.Decoder.sized(ref .decoder.tables.ctbSliceAddr, blocks)
        .decoder.ctbSliceIndex = Hevc.Decoder.sized(ref .decoder.tables.ctbSliceIndex, blocks)
        for block in blocks
        {
            .decoder.ctbRsToTs[block] = cast(u32, block)
        }

        .decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, true, 0, 0})
        .decoder.sliceParams = .decoder.tables.sliceParams.toSlice()
    }

    mtd enableEdge(block: u32, kind: u8)
    {
        .decoder.sao[block].typeIdx[0]    = 2
        .decoder.sao[block].eoClass[0]    = kind
        .decoder.sao[block].offsets[0, 2] = 2
        .decoder.sao[block].offsets[0, 3] = -2
    }
}

// The tile map is in tile-scan order, while the SAO parameters and slice map use raster order.
#test
{
    for acrossTiles in [false, true]
    {
        var picture: SaoPicture
        picture.initialize()
        picture.pps.tilesEnabled          = true
        picture.pps.loopFilterAcrossTiles = acrossTiles
        picture.decoder.ctbRsToTs[1]      = 2
        picture.decoder.ctbRsToTs[2]      = 1
        picture.decoder.tileId[2]         = 1
        picture.decoder.tileId[3]         = 1
        picture.enableEdge(0, 0)
        picture.enableEdge(1, 0)

        for y in 64_s32
        {
            for x in 32_s32 until 64
            {
                picture.frame.lumaAtMutable(x, y)[0] = 110
            }
        }

        picture.decoder.applySampleAdaptiveOffset()
        Swag.require(picture.frame.lumaAtMutable(31, 15)[0] == (acrossTiles ? 102 : 100))
        Swag.require(picture.frame.lumaAtMutable(32, 15)[0] == (acrossTiles ? 108 : 110))
    }
}

// An L-shaped slice has one unavailable diagonal and two available side neighbours.
#test
{
    for acrossSlices in [false, true]
    {
        var picture: SaoPicture
        picture.initialize()
        picture.decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, acrossSlices, 0, 0})
        picture.decoder.sliceParams = picture.decoder.tables.sliceParams.toSlice()
        for block in 1 until 4
        {
            picture.decoder.ctbSliceAddr[block]  = 1
            picture.decoder.ctbSliceIndex[block] = 1
        }

        picture.enableEdge(3, 2)
        picture.frame.lumaAtMutable(31, 31)[0] = 110
        picture.decoder.applySampleAdaptiveOffset()
        Swag.require(picture.frame.lumaAtMutable(32, 32)[0] == (acrossSlices ? 102 : 100))
    }
}

// A block of an earlier slice obeys the slice that follows it across their boundary.
#test
{
    for acrossSlices in [false, true]
    {
        var picture: SaoPicture
        picture.initialize()
        picture.decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, acrossSlices, 0, 0})
        picture.decoder.sliceParams = picture.decoder.tables.sliceParams.toSlice()
        for block in 1 until 4
        {
            picture.decoder.ctbSliceAddr[block]  = 1
            picture.decoder.ctbSliceIndex[block] = 1
        }

        picture.enableEdge(0, 0)
        picture.frame.lumaAtMutable(32, 15)[0] = 110
        picture.decoder.applySampleAdaptiveOffset()
        Swag.require(picture.frame.lumaAtMutable(31, 15)[0] == (acrossSlices ? 102 : 100))
    }
}

// A forbidden top edge still admits a corner whose diagonal neighbour is in the same slice.
#test
{
    var picture: SaoPicture
    picture.initialize()
    picture.decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, false, 0, 0})
    picture.decoder.sliceParams = picture.decoder.tables.sliceParams.toSlice()
    for block in 1 until 4
    {
        picture.decoder.ctbSliceAddr[block]  = 1
        picture.decoder.ctbSliceIndex[block] = 1
    }

    picture.enableEdge(2, 3)
    picture.frame.lumaAtMutable(32, 31)[0] = 110
    picture.frame.lumaAtMutable(29, 31)[0] = 110
    picture.decoder.applySampleAdaptiveOffset()
    Swag.require(picture.frame.lumaAtMutable(31, 32)[0] == 102)
    Swag.require(picture.frame.lumaAtMutable(28, 32)[0] == 100)
}

// Row filtering leaves inactive blocks untouched and preserves each shared unfiltered edge.
#test
{
    var picture: SaoPicture
    picture.initialize()
    picture.enableEdge(0, 0)
    picture.enableEdge(2, 1)
    picture.frame.lumaAtMutable(32, 31)[0] = 110
    picture.frame.lumaAtMutable(32, 32)[0] = 111

    picture.decoder.applySaoCtbRow(0)
    Swag.require(picture.frame.lumaAtMutable(31, 31)[0] == 102)
    Swag.require(picture.frame.lumaAtMutable(32, 31)[0] == 110)

    picture.decoder.applySaoCtbRow(1)
    Swag.require(picture.frame.lumaAtMutable(31, 32)[0] == 100)
    Swag.require(picture.frame.lumaAtMutable(32, 32)[0] == 111)
}

// A vertical edge at the parallel split must read the same unfiltered sample from each half.
#test
{
    const Width  = 1280_s32
    const Height = 720_s32
    const X      = 131_s32
    var picture: SaoPicture
    picture.initialize(Width, Height)

    let split  = picture.sps.heightInCtbs / 2
    let y      = cast(s32, split * picture.sps.ctbSize)
    let before = (split - 1) * picture.sps.widthInCtbs + cast(u32, X / 32)
    let after  = before + picture.sps.widthInCtbs
    picture.enableEdge(before, 1)
    picture.enableEdge(after, 1)
    picture.frame.lumaAtMutable(X, y)[0]     = 110
    picture.frame.lumaAtMutable(X, y + 1)[0] = 110

    picture.decoder.sao[after].typeIdx[1]             = 1
    picture.decoder.sao[after].bandPosition[1]        = 12
    picture.decoder.sao[after].offsets[1, 1]          = 3
    picture.frame.chromaAtMutable(0, X / 2, y / 2)[0] = 100
    let unchanged = picture.frame.chromaR.storage()

    picture.decoder.applySampleAdaptiveOffset()
    Swag.require(picture.frame.lumaAtMutable(X, y - 1)[0] == 102)
    Swag.require(picture.frame.lumaAtMutable(X, y)[0] == 108)
    Swag.require(picture.frame.chromaAtMutable(0, X / 2, y / 2)[0] == 103)
    Swag.require(picture.frame.chromaR.storage() == unchanged)
}

func requireSaoReferencePlane(actual: [..] const u8, expected: [*] const u8, main10: bool)
{
    if not main10
    {
        Swag.require(Memory.compare(actual.buffer, expected, actual.count) == 0)
        return
    }

    for index in actual.count
    {
        let offset = index * 2
        let sample = cast(u32, expected[offset]) | (cast(u32, expected[offset + 1]) << 8)
        Swag.require(actual[index] == Math.min((sample + 2) >> 2, 255_u32))
    }
}

// FFmpeg 9.1 reference planes for a sequence with a horizontal slice boundary at luma y=32.
#test
{
    const Luma   = 96 * 64
    const Chroma = Luma / 4
    for main10 in [false, true]
    {
        let stem           = main10 ? "ffmpeg-hevc-sao-boundary-main10" : "ffmpeg-hevc-sao-boundary-main"
        let expected       = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
        let bytesPerSample = main10 ? 2_u64 : 1
        for extension in ["hevc", "mp4"]
        {
            var reader = expect Reader.open(videoFixturePath(Format.toString("%.%",
                                                                             stem,
                                                                             extension).toString()))
            Swag.require(reader.width() == 96 and reader.height() == 64)
            Swag.require(reader.frameCount() == 5 and expected.count == 5 * (Luma + 2 * Chroma) * bytesPerSample)
            var picture: PlanarFrame
            for index in reader.frameCount()
            {
                expect reader.decodeFramePlanesInto(ref picture, index)
                let offset = expected.storage() + index * (Luma + 2 * Chroma) * bytesPerSample
                requireSaoReferencePlane(picture.luma.toSlice(), offset, main10)
                requireSaoReferencePlane(picture.chromaB.toSlice(), offset + Luma * bytesPerSample, main10)
                requireSaoReferencePlane(picture.chromaR.toSlice(), offset + (Luma + Chroma) * bytesPerSample, main10)
            }
        }
    }
}

func requireNativeSaoFrame(picture: *Hevc.Frame, expected: [..] const u8, index: u64)
{
    Swag.require(picture.bitDepth == 10)
    var offset = index * 96 * 64 * 3
    for component in 3
    {
        let width  = component == 0 ? 96 : 48
        let height = component == 0 ? 64 : 32
        let stride = component == 0 ? picture.strideLuma : picture.strideChroma
        let plane  = component == 0 ? picture.luma.storage() : (component == 1 ? picture.chromaB.storage() : picture.chromaR.storage())
        let start  = cast(u64, Hevc.FramePadding) * (stride + 1)
        for y in height
        {
            let row = plane + start + cast(u64, y) * stride
            for x in width
            {
                let sample = cast(u16, expected[offset]) | (cast(u16, expected[offset + 1]) << 8)
                Swag.require(row[x] == sample)
                offset += 2
            }
        }
    }

    picture.outputNeeded = false
}

// Preserving the planar API's output also preserves every native ten-bit sample.
#test
{
    let name      = "ffmpeg-hevc-sao-boundary-main10"
    let stream    = expect File.readAllBytes(videoFixturePath(Format.toString("%.hevc", name).toString()))
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", name).toString()))
    var source    = ByteSource.openMemory(stream.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var decoder: Hevc.Decoder
    var unit:    AnnexBNal
    var index = 0_u64
    while expect scanner.next(ref source, ref unit)
    {
        let started = expect decoder.readNalUnit(stream.toSlice()[unit.payload until unit.payload + unit.size])
        if started and decoder.finishedFrame
        {
            requireNativeSaoFrame(decoder.finishedFrame, reference.toSlice(), index)
            decoder.finishedFrame = null
            index += 1
        }
    }

    let last = unwrap expect decoder.finishPicture()
    requireNativeSaoFrame(last, reference.toSlice(), index)
    Swag.require(index + 1 == 5)
}
