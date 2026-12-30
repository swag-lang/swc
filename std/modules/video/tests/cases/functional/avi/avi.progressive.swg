#global private
#global #[Swag.StrictSafety]

using Core, Pixel

// AVI carries one progressive JPEG picture per sample; every output channel is checked against
// an FFmpeg reference through the full multi-scan decode path.
#test
{
    const Width      = 48_s32
    const Height     = 32_s32
    const FrameCount = 5_u64
    const FrameBytes = cast(u64, Width * Height * 3)

    func compareFrame(reader: *Reader, reference: [..] const u8, rank: u64)
    {
        let frame = expect reader.decodeFrame(rank)
        Swag.require(frame.width == Width and frame.height == Height)
        Swag.require(frame.pixelFormat == .RGB8 and frame.pixels.count == FrameBytes)

        let frameBase = rank * FrameBytes
        for channel, position in frame.pixels
        {
            let expected   = cast(s32, reference[frameBase + position])
            let difference = Math.abs(cast(s32, channel) - expected)
            Swag.require(difference <= 4)
        }
    }

    let path   = videoFixturePath("swag-candidate-progressive-mjpeg.avi")
    var reader = expect Reader.open(path.toString(), pictureOnly: true)
    Swag.require(reader.streamInfo().codecName == "Motion JPEG")
    Swag.require(reader.width() == Width and reader.height() == Height)
    Swag.require(reader.frameRate() == expect FrameRate.create(5, 1))
    Swag.require(reader.frameCount() == FrameCount)
    Swag.require(reader.audioTrackCount() == 0 and reader.subtitleTrackCount() == 0)

    let reference = expect File.readAllBytes(videoFixturePath("swag-candidate-progressive-mjpeg.rgb").toString())
    Swag.require(reference.count == FrameCount * FrameBytes)
    for rank in FrameCount
    {
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 5, 0.000001))
        compareFrame(ref reader, reference.toSlice(), rank)
    }

    for rank in [4_u64, 1, 3, 0, 2]
    {
        compareFrame(ref reader, reference.toSlice(), rank)
    }
}
