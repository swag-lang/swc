#global if #command == Swag.CompilerCommand.Test
#global private

using Core

func checkBypassSamplingPicture(picture: *const PlanarFrame, width, height, chromaShift: s32, monochrome: bool, rank: u64)
{
    const Phases = [0, 0, 1, 3, 5, 5, 7, 9]
    let phase = Phases[rank]
    Swag.require(picture.width == width and picture.height == height and picture.chromaShift == chromaShift)
    Swag.require(picture.fullHeightChroma == (not monochrome and chromaShift == 1))
    Swag.require(picture.isValid())

    let planes = [picture.luma.toSlice(), picture.chromaB.toSlice(), picture.chromaR.toSlice()]
    for plane in 3_s32
    {
        let cols   = plane == 0 ? width : (width + chromaShift) >> chromaShift
        let rows   = plane == 0 ? height : picture.chromaHeight()
        let stride = cast(u64, plane == 0 ? picture.strideLuma : picture.strideChroma)
        for y in rows
        {
            for x in cols
            {
                var expected = 128_u8
                if plane == 0 or not monochrome
                {
                    let column = x + phase
                    var value  = 0_s32
                    switch (column / 16 + y / 16 + plane) % 4
                    {
                    case 0: value = 2 * column
                    case 1: value = 3 * y
                    case 2: value = 13 * (column / 4) + 17 * (y / 5) + phase
                    case 3: value = 8 * (column / 8) - 5 * (y / 4)
                    }

                    expected = cast(u8, 16 + (value + 108 + plane * 29) % 220)
                }

                let actual = planes[plane][cast(u64, y) * stride + cast(u64, x)]
                if actual != expected
                {
                    Swag.print("Frame ", rank, " plane ", plane, " column ", x, " row ", y, " decoded ", actual, " expected ", expected, "\n")
                    Swag.require(false, "H.264 transform bypass sample differs")
                }
            }
        }
    }
}

func checkBypassSampling(names: [..] const string, width, height, chromaShift: s32, monochrome = false)
{
    for name in names
    {
        var reader = expect Reader.open(videoFixturePath(name))
        Swag.require(reader.hasPlanarFrames() and reader.frameCount() == 8)
        Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == 4)

        var picture: PlanarFrame
        for rank in [0_u64, 1, 2, 3, 4, 5, 6, 7, 3, 0, 6, 4, 1, 7]
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            checkBypassSamplingPicture(ref picture, width, height, chromaShift, monochrome, rank)
        }
    }
}

#test
{
    checkBypassSampling(["ffmpeg-h264-bypass-400-cabac.h264", "ffmpeg-h264-bypass-400-cavlc.mp4"], 53, 37, 1, monochrome: true)
}

#test
{
    checkBypassSampling(["ffmpeg-h264-bypass-422-cabac.h264", "ffmpeg-h264-bypass-422-cavlc.mp4"], 54, 37, 1)
}

#test
{
    checkBypassSampling(["ffmpeg-h264-bypass-444-cabac.h264", "ffmpeg-h264-bypass-444-cavlc.mp4"], 53, 37, 0)
}
