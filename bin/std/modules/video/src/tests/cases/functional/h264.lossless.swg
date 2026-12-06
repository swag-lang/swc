#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const Width        = 50_s32
const Height       = 34_s32
const Luma         = cast(u64, Width * Height)
const Chroma       = Luma / 4
const PictureBytes = Luma + 2 * Chroma
const PictureCount = 10_u64

func requireLosslessPicture(reader: *Reader, picture: *PlanarFrame, nv12: [..] const u8, rank: u64)
{
    expect reader.decodeFramePlanesInto(picture, rank)
    let offset = rank * PictureBytes
    Swag.require(picture.width == Width and picture.height == Height)
    Swag.require(picture.luma.count == Luma and
                 picture.chromaB.count == Chroma and
                 picture.chromaR.count == Chroma)
    Swag.require(Memory.compare(picture.luma.storage(), nv12.buffer + offset, Luma) == 0)
    for sample in Chroma
    {
        let at = offset + Luma + sample * 2
        Swag.require(picture.chromaB[sample] == nv12[at] and picture.chromaR[sample] == nv12[at + 1])
    }
}

// The 4:2:0 transform-bypass pictures preserve the original NV12 samples in both GOPs.
#test
{
    let input = expect File.readAllBytes(videoFixturePath("h264-transform-bypass.nv12"))
    Swag.require(input.count == PictureCount * PictureBytes)
    for name in ["ffmpeg-h264-bypass-cabac.h264", "ffmpeg-h264-bypass-cavlc.h264", "ffmpeg-h264-bypass-cabac.mp4"]
    {
        var reader = expect Reader.open(videoFixturePath(name))
        Swag.require(reader.hasPlanarFrames() and reader.frameCount() == PictureCount)
        Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == 5)

        var picture: PlanarFrame
        for rank in PictureCount
        {
            requireLosslessPicture(ref reader, ref picture, input.toSlice(), rank)
        }

        for rank in [8_u64, 0, 9, 4, 5, 2]
        {
            requireLosslessPicture(ref reader, ref picture, input.toSlice(), rank)
        }
    }
}
