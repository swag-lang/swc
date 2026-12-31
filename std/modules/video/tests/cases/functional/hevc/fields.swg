#global #[Swag.StrictSafety]
#global private

using Core

// The containers that hold each field of a frame as a sample of its own.
const Names = ["ffmpeg-hevc-fields.mkv", "ffmpeg-hevc-fields.mp4", "ffmpeg-hevc-fields.ts"]

func checkFrames(reader: *Reader, name: string)
{
    Swag.require(reader.width() == 64 and reader.height() == 96, name)
    Swag.require(reader.frameRate().framesPerSecond() == 25, name)
    Swag.require(reader.frameCount() == 11, name)
    videoRequirePictures(reader, "ffmpeg-hevc-fields")
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - index * 0.04) < 0.0011, name)
        Swag.require(reader.frameAtTime(index * 0.04 + 0.03) == index, name)
    }
}

// The two fields of a frame are shown together, at the time of the first one.
#test
{
    for name in Names
    {
        let path   = videoFixturePath(name)
        var reader = expect Reader.open(path)
        checkFrames(ref reader, name)

        // The second key picture opens the seventh frame.
        Swag.require(reader.syncFrameAt(1) == 6, name)

        // A first seek decodes what the frame needs and nothing before it.
        for index in reader.frameCount()
        {
            var fresh = expect Reader.open(path)
            var first, second: PlanarFrame
            expect fresh.decodeFramePlanesInto(ref first, index)
            expect reader.decodeFramePlanesInto(ref second, index)
            Swag.require(first.luma.toSlice() == second.luma.toSlice() and first.chromaB.toSlice() == second.chromaB.toSlice(), name)
            Swag.require(first.fieldOrder == .TopFirst, name)
        }
    }
}

// A film read from memory gives the same frames.
#test
{
    for name in Names[until 2]
    {
        let bytes  = expect File.readAllBytes(videoFixturePath(name))
        var reader = expect Reader.openMemory(name, bytes.toSlice())
        checkFrames(ref reader, name)
    }
}
