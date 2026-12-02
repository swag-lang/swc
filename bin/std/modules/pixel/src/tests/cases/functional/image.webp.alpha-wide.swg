#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Width  = 1025
    const Height = 1027
    var image = Image.create(Width, Height, .RGBA8)
    let data  = cast([*] u32, image.pixels.storage())
    for y in Height
    {
        let row = data + y * Width
        for x in Width
        {
            let light = cast(u32, ((5 * x + 3 * y + x * y / 32) & 255))
            let alpha = cast(u32, (255 - (x / 256) % 3))
            row[x] = light * 0x010101 | (alpha << 24)
        }
    }

    // Vertical prediction normally leaves alpha unchanged. Force one long
    // symbol in each of the four trees within that same predictive image.
    const At = 172 * Width + 411
    data[At] = data[At + Width] ^ 0x80008000

    let encoded = expect image.encodeToBytes("wide-alpha.webp")
    Swag.require(encoded.count > 25 and (encoded[25] & 7) == 1)
    let decoded = expect Image.decode("wide-alpha.webp", encoded.toSlice())
    Swag.require(decoded.width == Width and decoded.height == Height and decoded.pixelFormat == .RGBA8)
    Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
}
