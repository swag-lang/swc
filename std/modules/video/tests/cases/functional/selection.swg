#global private
#global #[Swag.StrictSafety]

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
        {name: "ffmpeg-ts-mpeg2-ac3.ts",     extension: ".ts"},
        {name: "ffmpeg-flv-hevc-mp3.flv",    extension: ".flv"},
        {name: "ffmpeg-mxf-prores.mxf",      extension: ".mxf"}]
    for fixture in Fixtures
    {
        for stated in ["clip", "clip.download", "clip.mp4", "clip.mkv", "clip.avi", "clip.h264", "clip.mjpeg"]
        {
            requireFormat(fixture.name, stated, fixture.extension)
        }
    }
}

// A container without a decoder is named.
#test
{
    for sample in [{name: "Ogg", bytes: "OggS"}, {name: "RealMedia", bytes: ".RMF"}, {name: "NUT", bytes: "nut/multimedia container"}]
    {
        var rejected: Swag.Error
        discard catch Reader.openMemory("clip", sample.bytes) into rejected
        Swag.require(rejected.value() != null)
        let message = Format.toString("video reader does not support the '%' container", sample.name)
        Swag.require(Core.Errors.message(rejected.value()) == message.toString())
    }
}

// The zero bytes that MPEG video allows before its first start code hide nothing.
#test
{
    let stream = expect File.readAllBytes(videoFixturePath("ffmpeg-mpeg1.m1v").toString())
    var bytes: Array!{u8}
    bytes.resize(8)
    bytes.fill(0)
    bytes.add(stream.toSlice())
    var reader = expect Reader.openMemory("clip.bs", bytes.toSlice())
    Swag.require((expect reader.decodeFrame(0)).isValid())
}

// Bytes that identify no container leave the choice to the extension.
#test
{
    requireFormat("ffmpeg-mpeg1.m1v", "clip.m2v", ".m2v")

    requireError(try Reader.openMemory("clip", cast([..] const u8, "no video here")), UnsupportedFormatError)
    requireError(try Reader.openMemory("clip.mkv", cast([..] const u8, "no video here")), InvalidFormatError)
}
