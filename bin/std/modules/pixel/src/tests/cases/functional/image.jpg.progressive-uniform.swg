#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#[Swag.TestTag("stress")]
#test
{
    const Width  = 769
    const Height = 687
    var image  = Image.create(Width, Height, .RGBA8)
    let pixels = image.pixels.storage()
    for i in Width * Height
    {
        let x     = i % Width
        let y     = i / Width
        let v     = x < 97 and y >= 16 and y < 32 ? cast(u8, (i & 255)) : (x < 389 ? 24_u8 : 231_u8)
        let pixel = pixels + i * 4
        pixel[0] = v
        pixel[1] = 255 - v
        pixel[2] = v
        pixel[3] = cast(u8, (i & 255))
    }

    for chroma in [Jpg.EncodeChromaMode.Yuv422, .Yuv420]
    {
        let sequential  = expect image.encodeToBytes("uniform.jpg", Jpg.EncodeOptions{quality: 100, chroma: chroma})
        let progressive = expect image.encodeToBytes("uniform.jpg", Jpg.EncodeOptions{quality: 100, chroma: chroma, progressive: true})
        let first       = expect Image.decode("uniform.jpg", sequential.toSlice())
        let second      = expect Image.decode("uniform.jpg", progressive.toSlice())
        Swag.require(first.width == second.width and first.height == second.height)
        Swag.require(Slice.equals(first.pixels.toSlice(), second.pixels.toSlice()))
    }
}
