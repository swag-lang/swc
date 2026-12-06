#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

func verifyGray(image: *const Image, x, y, expected: s32)
{
    let pixel = image.pixelColor(x, y)
    Swag.require(pixel.r == expected and pixel.g == expected and pixel.b == expected)
}

#test
{
    Heif.registerImageDecoder()
    let path      = videoFixturePath("edited-hevc-monochrome-still.heic")
    let still     = expect Image.load(path)
    let thumbnail = expect Heif.loadThumbnail(path)
    Swag.require(still.width == 40 and still.height == 32 and still.pixelFormat == .RGB8)
    Swag.require(thumbnail.width == 40 and thumbnail.height == 32 and thumbnail.pixelFormat == .RGB8)
    for y in still.height
    {
        for x in still.width
        {
            let ramp = 3 * x + 4 * y
            verifyGray(ref still, x, y, ramp)

            // Main 10 contributes two low bits of rounding, and studio range expands
            // levels 16 through 235 into the display range.
            let limited = Math.max(0, ramp + 1 - 16)
            let display = Math.min(255, (298 * limited + 128) >> 8)
            verifyGray(ref thumbnail, x, y, display)
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    let grid = expect Image.load(videoFixturePath("edited-hevc-monochrome-grid.heic"))
    Swag.require(grid.width == 73 and grid.height == 29 and grid.pixelFormat == .RGB8)
    for y in grid.height
    {
        for x in grid.width
        {
            // Each tile starts one sample into the coded picture.
            let sample = 3 * (x % 37 + 1) + 4 * (y + 1)
            verifyGray(ref grid, x, y, x < 37 ? sample : 255 - sample)
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    let path      = videoFixturePath("edited-hevc-main400-12-still.heic")
    let frames    = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main400-12.gray"))
    let still     = expect Image.load(path)
    let thumbnail = expect Heif.loadThumbnail(path)
    let area      = still.cropped(29, 18, 49, 37)
    Swag.require(still.width == 107 and still.height == 73 and still.pixelFormat == .RGB8)
    Swag.require(thumbnail.width == 49 and thumbnail.height == 37 and thumbnail.pixelFormat == .RGB8)
    Swag.require(Slice.equals(area.pixels.toSlice(), thumbnail.pixels.toSlice()))
    for y in still.height
    {
        for x in still.width
        {
            let index  = 2 * cast(u64, y * still.width + x)
            let sample = cast(s32, frames[index]) | (cast(s32, frames[index + 1]) << 8)
            verifyGray(ref still, x, y, Math.min(255, (sample + 8) >> 4))
        }
    }
}
