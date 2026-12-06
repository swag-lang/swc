#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// Converts one planar sample the way the packed path does, so the two outputs are comparable.
func planarPixel(picture: *const PlanarFrame, x, y: s32)->Color
{
    let luma = cast(s32, picture.luma[cast(u64, y) * cast(u64, picture.strideLuma) + cast(u64, x)])
    let cb   = videoReferenceChroma(picture.chromaB.storage(), picture.strideChroma, (picture.width + 1) / 2, (picture.height + 1) / 2, picture.width, picture.height, x, y)
    let cr   = videoReferenceChroma(picture.chromaR.storage(), picture.strideChroma, (picture.width + 1) / 2, (picture.height + 1) / 2, picture.width, picture.height, x, y)
    let d    = cast(s32, cb) - 128
    let e    = cast(s32, cr) - 128
    let c    = Math.max(luma - 16, 0) * 298

    return Color.fromRgb(cast(u8, Math.clamp((c + 409 * e + 128) >> 8, 0, 255)),
                         cast(u8, Math.clamp((c - 100 * d - 208 * e + 128) >> 8, 0, 255)),
                         cast(u8, Math.clamp((c + 516 * d + 128) >> 8, 0, 255)))
}

// Asserts that the planar output of `reader` carries exactly the picture its packed output does.
//
// The two paths share every stage but the last, so comparing them sample by sample is what pins
// the plane geometry, the crop and the half-resolution chroma of the planar one. Which picture it
// is remains the business of `h264.swg`.
func assertPlanarMatchesPacked(reader: *Reader, index: u64)
{
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, index)
    Swag.require(picture.isValid())
    Swag.require(picture.width == reader.width() and picture.height == reader.height())
    Swag.require(picture.strideLuma == cast(u32, reader.width()))
    Swag.require(picture.strideChroma == cast(u32, ((reader.width() + 1) / 2)))
    Swag.require(picture.chromaHeight() == (reader.height() + 1) / 2)
    Swag.require(picture.luma.count == cast(u64, picture.width) * cast(u64, picture.height))

    var packed: Image
    expect reader.decodeFrameInto(ref packed, index)
    for y in picture.height
    {
        for x in picture.width
        {
            let planar = planarPixel(ref picture, x, y)
            let target = packed.pixelColor(x, y)
            Swag.require(planar.r == target.r and planar.g == target.g and planar.b == target.b)
        }
    }
}

// Chroma plane geometry rounds odd sizes up without overflowing signed dimensions.
#test
{
    var picture: PlanarFrame
    picture.resize(3, 3)
    Swag.require(picture.strideChroma == 2 and picture.chromaHeight() == 2)
    Swag.require(picture.luma.count == 9 and picture.chromaB.count == 4 and picture.chromaR.count == 4)

    picture.resize(3, 3, fullHeightChroma: true)
    Swag.require(picture.isValid() and picture.view().fullHeightChroma)
    Swag.require(picture.strideChroma == 2 and picture.chromaHeight() == 3)
    Swag.require(picture.luma.count == 9 and picture.chromaB.count == 6 and picture.chromaR.count == 6)

    picture.resize(4, 2)
    Swag.require(picture.strideChroma == 2 and picture.chromaHeight() == 1)
    Swag.require(picture.luma.count == 8 and picture.chromaB.count == 2 and picture.chromaR.count == 2)

    picture.resize(Swag.S32.Max, 0)
    Swag.require(picture.strideChroma == 1_073_741_824 and picture.luma.isEmpty() and picture.chromaB.isEmpty())

    picture.resize(0, Swag.S32.Max)
    Swag.require(picture.chromaHeight() == 1_073_741_824 and picture.chromaB.isEmpty())
}

// Resizing repairs either chroma plane independently when callers change its public storage.
#test
{
    var picture: PlanarFrame
    picture.resize(3, 3)
    picture.chromaR.resize(0)
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    Swag.require(picture.isValid())
    Swag.require(picture.chromaB.count == 4 and picture.chromaR.count == 4)
}

// A planar picture is valid only when every plane covers its visible rows and supported chroma mode.
#test
{
    var picture: PlanarFrame
    picture.resize(3, 3)
    Swag.require(picture.isValid())

    picture.luma.resize(0)
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    picture.chromaB.resize(0)
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    picture.chromaR.resize(0)
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    picture.chromaR.resize(3)
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    picture.luma.resize(8)
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    picture.strideLuma = 2
    Swag.require(not picture.isValid())

    picture.resize(3, 3)
    picture.strideChroma = 1
    Swag.require(not picture.isValid())

    picture.chromaShift = 2
    Swag.require(not picture.isValid())

    picture.resize(3, 3, 0)
    Swag.require(picture.isValid())

    picture.resize(3, 3)
    picture.strideLuma   = 4
    picture.strideChroma = 3
    picture.luma.resize(11)
    picture.chromaB.resize(5)
    picture.chromaR.resize(5)
    Swag.require(picture.isValid())
}

// A High-profile stream hands its pictures over unconverted.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-high.mp4"))
    Swag.require(reader.hasPlanarFrames())
    for index in 3_u64
    {
        assertPlanarMatchesPacked(ref reader, index)
    }
}

// A cropped stream hands over the visible window, not the coded one.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-crop.mp4"))
    Swag.require(reader.hasPlanarFrames())
    assertPlanarMatchesPacked(ref reader, 0)
    assertPlanarMatchesPacked(ref reader, 1)
}

// Motion JPEG rides in the same container and does not reconstruct planes, so the reader says so
// instead of pretending, and the call fails rather than answering an empty picture.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-mjpeg.mp4"))
    Swag.require(not reader.hasPlanarFrames())

    var picture: PlanarFrame
    var planarErrorOutcome: Swag.Error
    catch reader.decodeFramePlanesInto(ref picture, 0) into planarErrorOutcome
    let planarError = planarErrorOutcome.value()
    Swag.require(planarError != null)
}
