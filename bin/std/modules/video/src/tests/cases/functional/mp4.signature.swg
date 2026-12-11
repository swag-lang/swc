#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Both a fast-start movie and a complete movie after small media data fit the prefix.
#test
{
    for name in ["ffmpeg-h264-avc3.mp4", "ffmpeg-h264-baseline.mp4",
                 "ffmpeg-hevc-sao-boundary-main.mp4", "ffmpeg-mjpeg.mp4"]
    {
        let bytes = expect File.readAllBytes(videoFixturePath(name))
        var format: StreamFormat
        Swag.require(Reader.tryDetectFormat(bytes.toSlice(), ref format) and format.matches(name), name)
    }
}

// A file-type brand says nothing about a track, and a partial movie is inconclusive.
#test
{
    let bytes    = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-baseline.mp4"))
    var source   = ByteSource.openMemory(bytes.toSlice())
    let fileType = expect Mp4.readBox(ref source, bytes.count)
    Swag.require(fileType.kind == Mp4.FileTypeId)
    var format = StreamFormat{"Previous format", ".previous"}
    Swag.require(not Reader.tryDetectFormat(bytes.toSlice()[until fileType.end], ref format))
    Swag.require(not Reader.tryDetectFormat(bytes.toSlice()[until bytes.count - 1], ref format))
    Swag.require(format.matches("clip.previous"))

    // This real movie ends its metadata at byte 4112, beyond the 4096-byte prefix.
    let outside = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main444-10.mp4"))
    Swag.require(outside.count == 4112 and not Reader.tryDetectFormat(outside.toSlice()))
}

// Audio-only movies and still-image containers have their own readers.
#test
{
    for name in ["audio-only-aac.mp4", "edited-hevc-identity.heic",
                 "generated-avif-libaom-monochrome-palette.avif"]
    {
        let bytes = expect File.readAllBytes(videoFixturePath(name))
        Swag.require(not Reader.tryDetectFormat(bytes.toSlice()), name)
    }

    var video = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-baseline.mp4"))
    let movie = Utf8.indexOf(video.toSlice(), "moov")
    Swag.require(movie != Swag.U64.Max)
    let codec = Utf8.indexOf(video.toSlice(), "avc1", movie + 4)
    Swag.require(codec != Swag.U64.Max)

    // The movie now declares a codec the ISO-BMFF video reader does not support.
    video[codec]     = 'v'
    video[codec + 1] = 'p'
    video[codec + 2] = '0'
    video[codec + 3] = '9'
    Swag.require(not Reader.tryDetectFormat(video.toSlice()))
}
