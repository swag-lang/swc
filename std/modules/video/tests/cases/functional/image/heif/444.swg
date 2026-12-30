#global #[Swag.StrictSafety]

#global private

using Swag, Core, Pixel

func decodeFirstFrame(fileName: string)->Image
{
    let path  = videoFixturePath(fileName)
    var video = expect Reader.open(path, pictureOnly: true)
    var image: Image
    expect video.decodeFrameInto(ref image, 0)
    return #move image
}

#test
{
    Heif.registerImageDecoder()
    let path      = videoFixturePath("edited-hevc-444-still.heic")
    let still     = expect Image.load(path)
    let thumbnail = expect Heif.loadThumbnail(path)
    let first8    = decodeFirstFrame("ffmpeg-hevc-main444-8.mp4")
    let first10   = decodeFirstFrame("ffmpeg-hevc-main444-10.mp4")

    Swag.require(still.width == 107 and still.height == 73 and still.pixelFormat == .RGB8)
    Swag.require(thumbnail.width == 96 and thumbnail.height == 64 and thumbnail.pixelFormat == .RGB8)
    Swag.require(Slice.equals(still.pixels.toSlice(), first8.pixels.toSlice()))
    Swag.require(Slice.equals(thumbnail.pixels.toSlice(), first10.pixels.toSlice()))
}

#test
{
    Heif.registerImageDecoder()
    let grid   = expect Image.load(videoFixturePath("edited-hevc-444-grid.heic"))
    let source = decodeFirstFrame("ffmpeg-hevc-main444-8.mp4")

    // A one-pixel clean aperture and an odd-width tile need no chroma alignment in 4:4:4.
    Swag.require(grid.width == 207 and grid.height == 69 and grid.pixelFormat == .RGB8)
    for y in grid.height
    {
        for x in grid.width
        {
            Swag.require(grid.pixelColor(x, y) == source.pixelColor(x % 105 + 1, y + 1))
        }
    }
}
