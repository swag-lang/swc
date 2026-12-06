#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors, Pixel

const MonoWidth  = 51_s32
const MonoHeight = 35_s32
const MonoLuma   = cast(u64, MonoWidth * MonoHeight)
const MonoChroma = 26_u64 * 18
const MonoBytes  = MonoLuma + 2 * MonoChroma

func checkMonochrome(input, reference: string, studioRange: bool)
{
    var reader        = expect Reader.open(videoFixturePath(input))
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", reference)
    let expected      = expect File.readAllBytes(referencePath.toString())
    Swag.require(reader.width() == MonoWidth and reader.height() == MonoHeight)
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == 8)
    Swag.require(expected.count == 8 * MonoBytes)

    var picture: PlanarFrame
    for rank in [0_u64, 1, 2, 3, 4, 5, 6, 7, 1, 7, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 25.0, 0.000001))
        Swag.require(picture.isValid() and picture.chromaShift == 1 and not picture.fullHeightChroma)
        Swag.require(picture.studioRange == studioRange)
        Swag.require(picture.luma.count == MonoLuma and
                     picture.chromaB.count == MonoChroma and
                     picture.chromaR.count == MonoChroma)
        let source = expected.storage() + rank * MonoBytes
        Swag.require(Memory.compare(picture.luma.storage(), source, MonoLuma) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), source + MonoLuma, MonoChroma) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), source + MonoLuma + MonoChroma, MonoChroma) == 0)
    }

    var expectedRgb: Image
    picture.view().convertToRgb(ref expectedRgb)
    let rgb = expect reader.decodeFrame(0)
    Swag.require(rgb.pixelFormat == .RGB8 and rgb.width == MonoWidth and rgb.height == MonoHeight)
    Swag.require(Slice.equals(rgb.pixels.toSlice(), expectedRgb.pixels.toSlice()))
}

// The full-range CABAC stream uses weighted P pictures and reordered B pictures.
#test
{
    checkMonochrome("x264-high-gray-cabac.mp4", "x264-high-gray-cabac.yuv", studioRange: false)
    checkMonochrome("x264-high-gray-cabac.h264", "x264-high-gray-cabac.yuv", studioRange: false)
}

// The studio-range CAVLC stream uses two slices per picture and odd visible dimensions.
#test
{
    checkMonochrome("x264-high-gray-cavlc.mp4", "x264-high-gray-cavlc.yuv", studioRange: true)
    checkMonochrome("x264-high-gray-cavlc.h264", "x264-high-gray-cavlc.yuv", studioRange: true)
}

// A monochrome Intra16x16 macroblock can signal only a luma coded block pattern.
#test
{
    var sps:   H264.Sps
    var pps:   H264.Pps
    var dec:   H264.Decoder
    var slice: H264.Slice
    var mb:    H264.Mb
    dec.sps   = ref sps
    dec.pps   = ref pps
    slice.dec = ref dec

    var rejected: Swag.Error
    discard catch slice.parseIntraMb(ref mb, 5, fromCabac: true) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}
