#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

using Core, Pixel

// The picture decoder must map the file held by its byte source after the name is replaced.
#[Swag.TestTag("integration.filesystem")]
#test
{
    let path        = videoTempPath("matroska-identity", "mkv")
    let replacement = videoTempPath("matroska-replacement", "mkv")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)

    let contents = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-two-aac.mkv"))
    discard expect File.writeAllBytes(path, contents.toSlice())
    discard expect File.writeAllText(replacement, "Replacement with no pictures")
    var source = expect ByteSource.openFile(path)
    let opened = expect source.fileVersion()
    expect File.move(path, replacement)
    Swag.require(opened.sameFile(expect source.fileVersion()))
    Swag.require(not opened.sameFile(expect File.version(path)))

    var decoder:  Matroska.Decoder
    let pictures: IPictureOnlyDecoder = ref decoder
    let stream:   IDecoder = ref decoder
    pictures.skipOtherTracks()
    discard expect stream.open(ref source)
    expect stream.seekFrame(ref source, 0)

    var image: Image
    expect stream.decodeFrame(ref source, ref image)
    Swag.require(image.width == 64 and image.height == 48)
}
