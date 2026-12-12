#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Returns an RGBA8 image of smooth color and alpha gradients with a few hard edges, `width` by
// `height`, whose texel at row `y` of the buffer (bottom first) depends on its position.
func gradientImage(width, height: s32)->Image
{
    var result = Image.create(width, height, .RGBA8)
    let texels = result.pixels.storage()
    for y in height
    {
        for x in width
        {
            let index = cast(u64, y * width + x) * 4
            texels[index]     = cast(u8, (x * 255) / Math.max(width - 1, 1))
            texels[index + 1] = cast(u8, (y * 255) / Math.max(height - 1, 1))
            texels[index + 2] = (x / 9 + y / 7) % 2 ? 200 : 40
            texels[index + 3] = cast(u8, 255 - (x + y) * 2 % 256)
        }
    }

    return result
}

// Returns the peak signal-to-noise ratio of `decoded` against `source`, over every channel.
func psnr(source, decoded: Image)->f64
{
    Swag.require(source.width == decoded.width and source.height == decoded.height)
    var squared = 0_f64
    let count = source.pixels.count
    for index in count
    {
        let delta = cast(f64, source.pixels[index]) - cast(f64, decoded.pixels[index])
        squared += delta * delta
    }

    if squared == 0
    {
        return 99
    }

    return 10 * Math.log10(255 * 255 / (squared / cast(f64, count)))
}

// An RGBA image whose sides are not multiples of four encodes to BC7 mode 6 blocks, top row of
// blocks first, that decode back close to the source in the same orientation.
#test
{
    let image   = gradientImage(67, 33)
    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    Swag.require(encoded.format == .BC7 and encoded.width == 67 and encoded.height == 33 and encoded.hasAlpha)
    Swag.require(encoded.isTopDown() and encoded.data().count == 17 * 9 * 16)
    for block in 17 * 9
    {
        Swag.require((encoded.data()[block * 16] & 0x7F) == 0x40, "every block is in mode 6")
    }

    let decoded = expect encoded.decode()
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(psnr(image, decoded) > 36)
}

// A block of one color decodes within one code of it, and RGB images encode as opaque blocks.
#test
{
    var image  = Image.create(8, 4, .RGB8)
    let texels = image.pixels.storage()
    for index in 32
    {
        texels[index * 3]     = 13
        texels[index * 3 + 1] = 128
        texels[index * 3 + 2] = 250
    }

    let encoded = expect CompressedTextureSource.encode(image, .BC7)
    let decoded = expect encoded.decode()
    for index in 32
    {
        let pixel = decoded.pixels.toSlice()[index * 4 until index * 4 + 4]
        Swag.require(Math.abs(cast(s32, pixel[0]) - 13) <= 1 and Math.abs(cast(s32, pixel[1]) - 128) <= 1)
        Swag.require(Math.abs(cast(s32, pixel[2]) - 250) <= 1 and pixel[3] == 255)
    }
}

// Only BC7 is encoded.
#test
{
    var error: Swag.Error
    discard catch CompressedTextureSource.encode(gradientImage(4, 4), .BC1) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}
