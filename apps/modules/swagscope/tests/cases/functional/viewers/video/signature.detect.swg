#global #[Swag.StrictSafety]

#global private

using Core, Video, Viewers

#test
{
    for fixture in ["avi/sample.avi", "y4m/sample.y4m", "mkv/ffmpeg-h264-two-aac.mkv"]
    {
        let encoded = expect File.readAllBytes(scopeTestFixturePath(fixture))
        var format: StreamFormat
        Swag.require(Reader.tryDetectFormat(encoded.toSlice(), ref format))
        Swag.require(format.matches(fixture))
    }

    Swag.require(not Reader.tryDetectFormat("RIFF0000WAVE"))
    Swag.require(not Reader.tryDetectFormat("YUV4MPEG2 notes about a new video\n"))
}
