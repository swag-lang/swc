#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const Width        = 96_u64
const Height       = 64_u64
const FrameCount   = 12_u64
const PictureBytes = Width * Height * 3

func sampleAt(bytes: [*] const u8, offset: u64)->u16
{
    return cast(u16, bytes[offset]) | (cast(u16, bytes[offset + 1]) << 8)
}

func requireNativePicture(picture: *Hevc.Frame, reference: [..] const u8)
{
    Swag.require(picture.bitDepth == 12 and picture.visibleWidth == Width and picture.visibleHeight == Height)
    let rank = cast(u64, picture.poc)
    Swag.require(rank < FrameCount)
    var offset = rank * PictureBytes
    for component in 3_u32
    {
        let width  = component ? Width / 2 : Width
        let height = component ? Height / 2 : Height
        let stride = component ? picture.strideChroma : picture.strideLuma
        let plane  = component ? picture.chromaAtMutable(component - 1, 0, 0) : unwrap picture.lumaAt(0, 0)
        for y in height
        {
            for x in width
            {
                let expected = sampleAt(reference.buffer, offset)
                let actual   = plane[y * stride + x]
                if actual != expected
                {
                    Swag.print("frame ", rank, ", component ", component, ", (", x, ", ", y, "): ", actual, " != ", expected)
                    Swag.require(false)
                }

                offset += 2
            }
        }
    }

    picture.outputNeeded = false
}

// Checks reconstructed pictures in decode order, using POC to select the native-depth reference.
func requireNativeMain12(stem: string)
{
    let bytes     = expect File.readAllBytes(videoFixturePath(Format.toString("%.hevc", stem).toString()))
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    Swag.require(reference.count == FrameCount * PictureBytes)

    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    var decoder: Hevc.Decoder
    var unit:    AnnexBNal
    var seen   = 0_u32
    expect scanner.open(ref source)
    while expect scanner.next(ref source, ref unit)
    {
        let started = expect decoder.readNalUnit(bytes.toSlice()[unit.payload until unit.payload + unit.size])
        if started and decoder.finishedFrame
        {
            let picture = decoder.finishedFrame
            requireNativePicture(picture, reference.toSlice())
            seen |= 1_u32 << cast(u32, picture.poc)
            decoder.finishedFrame = null
        }
    }

    let picture = unwrap expect decoder.finishPicture()
    requireNativePicture(picture, reference.toSlice())
    seen |= 1_u32 << cast(u32, picture.poc)
    Swag.require(seen == (1_u32 << FrameCount) - 1)
}

func requireReducedPlane(plane: [..] const u8, reference: [*] const u8)
{
    for value, index in plane
    {
        let expected = Math.min((cast(u32, sampleAt(reference, index * 2)) + 8) >> 4, 255_u32)
        Swag.require(value == expected)
    }
}

func requireReaderMain12(stem: string)
{
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    for extension in ["hevc", "mp4"]
    {
        let path   = videoFixturePath(Format.toString("%.%", stem, extension).toString())
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == FrameCount and reader.hasPlanarFrames())
        var picture: PlanarFrame
        for index in [0_u64, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 3, 8, 0, 11]
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            let frame = reference.storage() + index * PictureBytes
            requireReducedPlane(picture.luma.toSlice(), frame)
            requireReducedPlane(picture.chromaB.toSlice(), frame + Width * Height * 2)
            requireReducedPlane(picture.chromaR.toSlice(), frame + Width * Height * 5 / 2)
        }
    }
}

#test
{
    requireNativeMain12("ffmpeg-hevc-main12")
    requireReaderMain12("ffmpeg-hevc-main12")
}

#test
{
    requireNativeMain12("ffmpeg-hevc-main12-sao-scale")
    requireReaderMain12("ffmpeg-hevc-main12-sao-scale")
}

// Opposite half-pel kernels reach 33271 and -16893 before combination.
#test
{
    var sps: Hevc.Sps
    sps.width           = 16
    sps.height          = 16
    sps.subWidthC       = 2
    sps.subHeightC      = 2
    sps.chromaArrayType = 1
    sps.bitDepthLuma    = 12
    sps.bitDepthChroma  = 12
    var current, first, second: Hevc.Frame
    current.prepare(ref sps)
    first.prepare(ref sps)
    second.prepare(ref sps)
    for y in 8_u32
    {
        for x in 8_u32
        {
            let positive = (Hevc.LumaFilter[2, x] > 0) == (Hevc.LumaFilter[2, y] > 0)
            let u        = cast(s32, x + 1)
            let v        = cast(s32, y + 1)
            first.lumaAtMutable(u, v)[0]  = positive ? 4095 : 0
            second.lumaAtMutable(u, v)[0] = positive ? 0 : 4095
        }
    }

    var pps:     Hevc.Pps
    var decoder: Hevc.Decoder
    decoder.activeSps            = ref sps
    decoder.activePps            = ref pps
    decoder.current              = ref current
    decoder.refList.frames[0, 0] = ref first
    decoder.refList.frames[1, 0] = ref second
    var motion: Hevc.PuMotion
    motion.predFlags = 3
    motion.refIdx[0] = 0
    motion.refIdx[1] = 0
    motion.mv[0, 0]  = 2
    motion.mv[0, 1]  = 2
    motion.mv[1, 0]  = 2
    motion.mv[1, 1]  = 2

    decoder.interPredict(4, 4, 8, 8, ref motion)
    Swag.require(current.lumaAtMutable(4, 4)[0] == 2047)

    pps.weightedBipred                      = true
    decoder.header.hasWeights               = true
    decoder.header.sliceType                = Hevc.SliceTypeB
    decoder.header.lumaLog2WeightDenom      = 1
    decoder.header.weights[0, 0].lumaWeight = 2
    decoder.header.weights[1, 0].lumaWeight = 1
    decoder.header.weights[0, 0].lumaOffset = 5
    decoder.header.weights[1, 0].lumaOffset = -2
    decoder.interPredict(4, 4, 8, 8, ref motion)
    Swag.require(current.lumaAtMutable(4, 4)[0] == 3127)
}

// The weak luma filter clips a delta whose numerator is larger than signed sixteen bits.
#test
{
    var decoder: Hevc.Decoder
    var rows:    [4, 8] u16
    for row in 4_u32
    {
        rows[row, 2] = 4095
        rows[row, 4] = 4095
    }

    decoder.filterLumaVerticalQuad(ref rows[0, 4], 8, false, false, false, 384, 4095)
    for row in 4_u32
    {
        Swag.require(rows[row, 3] == 384 and rows[row, 4] == 3711)
    }
}

// High QP scales the level before clipping it to the ordinary transform range.
#test
{
    var sps: Hevc.Sps
    sps.bitDepthLuma = 12
    var pps:     Hevc.Pps
    var decoder: Hevc.Decoder
    decoder.activeSps          = ref sps
    decoder.activePps          = ref pps
    decoder.coefficients[0]    = 32767
    decoder.coefficientColumns = 1
    decoder.coefficientRows[0] = 1
    let block = Hevc.TransformBlock{size: 4, log2Size: 2, qp: 75}
    decoder.reconstructResidual(ref block)
    Swag.require(decoder.coefficients[0] == 32767 and decoder.residual[0] == 4096)
}

// A strong reference interpolation can exceed sixteen bits before its final shift.
#test
{
    var sps = Hevc.Sps{chromaFormatIdc: 1, bitDepthLuma: 12, bitDepthChroma: 12, strongIntraSmoothing: true}
    var decoder: Hevc.Decoder
    decoder.activeSps = ref sps
    var reference = Hevc.IntraReference{size: 32, count: 129}
    for index in reference.count
    {
        reference.samples[index] = 4095
    }

    reference.setTop(5, 3000)

    decoder.filterReference(ref reference, 32, 5, 0, Hevc.IntraPlanar, 12)
    for index in reference.count
    {
        Swag.require(reference.samples[index] == 4095)
    }
}
