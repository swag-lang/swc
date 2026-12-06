#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

const IdentityPicture = "edited-hevc-identity.heic"
const IdentityGrid    = "edited-hevc-identity-grid.heic"

func sourcePicture(name: string)->Image
{
    var reader = expect Reader.open(videoFixturePath(name), pictureOnly: true)
    var result: Image
    expect reader.decodeFrameInto(ref result, 0)
    return #move result
}

#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath(IdentityPicture)
    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    let image = expect Image.load(path)
    Swag.require(probe.width == 32 and probe.height == 48 and not probe.pixels.count)
    Swag.require(image.width == probe.width and image.height == probe.height)

    var reference = sourcePicture("ffmpeg-hevc-main.mp4")
    reference.orient(8)
    reference.crop(16, 24, 32, 48)
    reference.orient(2)
    reference.orient(3)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))

    // The final crop fits this budget, but the raster it derives from is larger.
    var rejected: Swag.Error
    discard catch Image.load(path, DecodeOptions{maxPixels: 1536}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

#test
{
    Heif.registerImageDecoder()
    let image  = expect Image.load(videoFixturePath(IdentityGrid))
    let first  = sourcePicture("ffmpeg-hevc-main.mp4")
    let second = sourcePicture("ffmpeg-hevc-sao-boundary-main.mp4")
    Swag.require(image.width == 60 and image.height == 22)

    // Both identity tiles begin at (32, 20) in their source. Stay clear of edges where
    // the grid interpolates chroma between the tiles or extends its own visible samples.
    for x in [3, 10, 23]
    {
        for y in [4, 10, 17]
        {
            Swag.require(image.pixelColor(x, y) == first.pixelColor(x + 32, y + 20))
            Swag.require(image.pixelColor(x + 32, y) == second.pixelColor(x + 32, y + 20))
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    let path     = videoFixturePath(IdentityPicture)
    var data     = expect File.readAllBytes(path)
    let geometry = DecodeOptions{decodePixels: false}
    var rejected: Swag.Error

    // The first dimg link normally points from identity 2 to its coded item 1.
    const Target = 0xB8_u64
    Swag.require(data[Target] == 0 and data[Target + 1] == 1)
    for replacement in [2_u8, 3, 4]
    {
        // Self-reference, a cycle through the other identity, and a missing source.
        data[Target + 1] = replacement
        discard catch Image.decode(path, data.toSlice(), geometry) into rejected
        Swag.require(rejected.value() is InvalidFormatError)
    }

    // Move the first reference onto identity 3, which gives it two sources.
    data[Target - 3] = 3
    data[Target + 1] = 1
    discard catch Image.decode(path, data.toSlice(), geometry) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    let grid  = videoFixturePath(IdentityGrid)
    var tiles = expect File.readAllBytes(grid)

    // Link identity 3 to its own grid (item 6), leaving the grid's outgoing link intact.
    const GridTarget = 0x105_u64
    Swag.require(tiles[GridTarget] == 0 and tiles[GridTarget + 1] == 2)
    tiles[GridTarget + 1] = 6
    discard catch Image.decode(grid, tiles.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// Both output tiles now refer to the same coded source and apply different crop chains.
#test
{
    Heif.registerImageDecoder()
    let path = videoFixturePath(IdentityGrid)
    var data = expect File.readAllBytes(path)
    const Target = 0x113_u64
    Swag.require(data[Target] == 0 and data[Target + 1] == 4)
    data[Target + 1] = 1
    let image     = expect Image.decode(path, data.toSlice())
    let reference = sourcePicture("ffmpeg-hevc-main.mp4")
    Swag.require(image.width == 60 and image.height == 22)
    for x in [3, 10, 23]
    {
        for y in [4, 10, 17]
        {
            let color = reference.pixelColor(x + 32, y + 20)
            Swag.require(image.pixelColor(x, y) == color and image.pixelColor(x + 32, y) == color)
        }
    }
}
