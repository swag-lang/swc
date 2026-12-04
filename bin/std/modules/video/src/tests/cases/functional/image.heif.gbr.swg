#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

const GbrPicture = "edited-hevc-gbr-still.heic"

#test
{
    Heif.registerImageDecoder()
    let path      = videoFixturePath(GbrPicture)
    let primary   = expect Image.load(path)
    let thumbnail = expect Heif.loadThumbnail(path)
    const Expected = "600595E651A5C538B967CAF23FE5B154"
    Swag.require(primary.width == 40 and primary.height == 32 and primary.pixelFormat == .RGB8)
    Swag.require(thumbnail.width == 40 and thumbnail.height == 32 and thumbnail.pixelFormat == .RGB8)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(primary.pixels.toSlice())) == Expected)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(thumbnail.pixels.toSlice())) == Expected)
}

#test
{
    Heif.registerImageDecoder()
    let primary = expect Image.load(videoFixturePath(GbrPicture))
    let grid    = expect Image.load(videoFixturePath("edited-hevc-gbr-grid.heic"))
    Swag.require(grid.width == 73 and grid.height == 29 and grid.pixelFormat == .RGB8)
    for y in grid.height
    {
        for x in grid.width
        {
            Swag.require(grid.pixelColor(x, y) == primary.pixelColor(x % 37 + 1, y + 1))
        }
    }
}
