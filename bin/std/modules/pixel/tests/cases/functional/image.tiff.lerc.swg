#global private

using Swag, Core

const Width  = 37
const Height = 29

func loadFixture(name: string)->Image => expect Image.load(getTestFixturePath(name))

// The masked fixtures miss the pixels of a disk.
func isPresent(x, y: s32)->bool => (x - 18) * (x - 18) + (y - 14) * (y - 14) >= 36

// Lossy elevations stay within their tolerance, and missing ones are not numbers.
#test
{
    let image  = loadFixture("lerc-elevation-f32.tiff")
    let values = cast([*] const f32, image.pixels.storage())
    Swag.require(image.pixelFormat == .GrayF32 and image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let value = values[(Height - 1 - y) * Width + x]
            if isPresent(x, y)
            {
                Swag.require(Math.abs(value - cast(f32, x * 4 - y * 3 + 100)) <= 0.5)
            }
            else
            {
                Swag.require(Math.isNaN(value))
            }
        }
    }
}

// The lossless codings of floats and doubles restore every value.
#test
{
    for name in ["lerc-lossless-f32.tiff", "lerc-lossless-f64.tiff"]
    {
        let image  = loadFixture(name)
        let values = cast([*] const f32, image.pixels.storage())
        Swag.require(image.pixelFormat == .GrayF32 and image.width == Width and image.height == Height)
        for y in Height
        {
            for x in Width
            {
                let expected = cast(f32, x * 4 - y * 3 + 100) + cast(f32, x % 7) / 16
                Swag.require(values[(Height - 1 - y) * Width + x] == expected)
            }
        }
    }
}

// The mask of a blob is the alpha channel that the page declares.
#test
{
    let image = loadFixture("lerc-alpha-u8.tiff")
    Swag.require(image.pixelFormat == .RGBA8 and image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let color = image.pixelColor(x, y)
            Swag.require(color.a == (isPresent(x, y) ? 255_u8 : 0_u8))
            if color.a
            {
                Swag.require(color.r == x * 6 and color.g == y * 8 and color.b == (x + y) * 3)
            }
        }
    }
}

// Tiles of the second version have no checksum and pack their values from the high bits.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("lerc-tiles-s16.tiff"))
    let image  = expect reader.read(0)
    let crop   = expect reader.readRegion(0, 10, 8, 20, 15)
    let values = cast([*] const f32, image.pixels.storage())
    let inside = cast([*] const f32, crop.pixels.storage())
    for y in Height
    {
        for x in Width
        {
            Swag.require(values[(Height - 1 - y) * Width + x] == cast(f32, x * 100 - y * 150))
        }
    }

    for y in 15_s32
    {
        for x in 20_s32
        {
            Swag.require(inside[(14 - y) * 20 + x] == cast(f32, (x + 10) * 100 - (y + 8) * 150))
        }
    }
}

// Damaged and truncated blobs fail.
#test
{
    const BlobStart = 8_u64
    let source = expect File.readAllBytes(getTestFixturePath("lerc-lossless-f32.tiff"))
    for offset in [0_u64, 6, 14, 18, 40, 100, 300]
    {
        var bytes: Array!{u8}
        bytes.add(source.toSlice())
        bytes[BlobStart + offset] ^= 0x55
        var error: Swag.Error
        discard catch Image.decode("damaged.tiff", bytes.toSlice()) into error
        Swag.require(not error.isEmpty())
    }
}
