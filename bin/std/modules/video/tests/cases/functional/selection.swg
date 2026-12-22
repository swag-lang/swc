#global private

using Core, Core.Errors

func requireFormat(name, stated, extension: string)
{
    let bytes  = expect File.readAllBytes(videoFixturePath(name))
    var reader = expect Reader.openMemory(stated, bytes.toSlice(), pictureOnly: true)
    let format = reader.streamFormat()
    Swag.require(format.matches(Format.toString("clip%", extension)), Format.toString("% as %", name, stated))
    var picture: PlanarFrame
    if reader.hasPlanarFrames()
    {
        expect reader.decodeFramePlanesInto(ref picture, 0)
    }
}

// A container opens without an extension, and under the one of another format. The movie of the
// first file ends past the bytes the selection reads.
#test
{
    const Fixtures = [
        {name: "ffmpeg-hevc-main444-10.mp4", extension: ".mp4"},
        {name: "ffmpeg-h264-baseline.mp4",   extension: ".mp4"},
        {name: "ffmpeg-h264-opus.mkv",       extension: ".mkv"},
        {name: "ffmpeg-mjpeg-420.avi",       extension: ".avi"},
        {name: "ffmpeg-mpeg2-ac3.vob",       extension: ".vob"},
        {name: "ffmpeg-ts-mpeg2-ac3.ts",     extension: ".ts"}]
    for fixture in Fixtures
    {
        for stated in ["clip", "clip.download", "clip.mp4", "clip.mkv", "clip.avi", "clip.h264", "clip.mjpeg"]
        {
            requireFormat(fixture.name, stated, fixture.extension)
        }
    }
}

// Bytes that identify no container leave the choice to the extension.
#test
{
    requireFormat("ffmpeg-mpeg1.m1v", "clip.m2v", ".m2v")

    var error: Swag.Error
    discard catch Reader.openMemory("clip", cast([..] const u8, "no video here")) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Reader.openMemory("clip.mkv", cast([..] const u8, "no video here")) into error
    Swag.require(error.value() is InvalidFormatError)
}
