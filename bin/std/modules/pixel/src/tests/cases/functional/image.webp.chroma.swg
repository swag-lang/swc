#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Width  = 1229
    const Height = 857
    var rgba = Image.create(Width, Height, .RGBA8)
    let data = cast([*] u32, rgba.pixels.storage())
    for y in Height
    {
        let row = data + (Height - 1 - y) * Width
        for x in Width
        {
            let green = (5 * x + 3 * y + x * y / 32) & 255
            let red   = (green + (x / 67 + y / 23) % 11) & 255
            let blue  = (green + (x / 89 + y / 31) % 17) & 255
            let alpha = (y & 31) < 14 ? 255 : (x + y) & 255
            row[x] = cast(u32, red | (green << 8) | (blue << 16)) | (cast(u32, alpha) << 24)
        }
    }

    for format in [PixelFormat.RGB8, .BGRA8]
    {
        let image    = rgba.convertedTo(format)
        let expected = image.convertedTo(.RGBA8)
        let encoded  = expect image.encodeToBytes("chroma.webp")
        let limit    = format == .RGB8 ? 600_000_u64 : 850_000
        Swag.require(encoded.count > 25 and encoded.count < limit)
        let decoded = expect Image.decode("chroma.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height and decoded.pixelFormat == .RGBA8)
        Swag.require(decoded.byteCount == expected.byteCount)
        Swag.require(Memory.compare(decoded.pixels.storage(), expected.pixels.storage(), expected.byteCount) == 0)
    }
}
