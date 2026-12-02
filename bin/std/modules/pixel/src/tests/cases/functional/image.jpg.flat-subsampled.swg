#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#[Swag.TestTag("stress")]
#test
{
    const Width  = 769
    const Height = 687
    var rgba   = Image.create(Width, Height, .RGBA8)
    let source = rgba.pixels.storage()
    for i in Width * Height
    {
        let pixel = source + i * 4
        let level = i % Width < 389 ? 0_u8 : 255_u8
        pixel[0], pixel[1], pixel[2] = level
        pixel[3] = cast(u8, (i & 255))
    }

    let rgb = rgba.convertedTo(.RGB8)
    for mode in [Jpg.EncodeChromaMode.Yuv422, .Yuv420]
    {
        let options = Jpg.EncodeOptions{quality: 100, chroma: mode}
        let opaque  = expect rgb.encodeToBytes("uniform-regions.jpg", options)
        let alpha   = expect rgba.encodeToBytes("uniform-regions.jpg", options)
        Swag.require(Slice.equals(opaque.toSlice(), alpha.toSlice()))

        let decoded = expect Image.decode("uniform-regions.jpg", alpha.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        let dark   = decoded.pixelColor(32, 32)
        let bright = decoded.pixelColor(Width - 32, Height - 32)
        Swag.require(dark.r == 0 and dark.g == 0 and dark.b == 0)
        Swag.require(bright.r == 255 and bright.g == 255 and bright.b == 255)
    }
}
