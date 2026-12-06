#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

#test
{
    var image = Image.create(137, 83, .RGB8)
    for i in image.pixels.count
    {
        image.pixels[i] = cast(u8, (i * 73 + (i / 29) * 157) & 255)
    }

    let high   = expect image.encodeToBytes("image.jp2", Jp2.EncodeOptions{compression: .Lossy, quality: 100, tileSide: 64})
    let low    = expect image.encodeToBytes("image.jp2", Jp2.EncodeOptions{compression: .Lossy, quality: 25, tileSide: 64})
    let actual = expect Image.decode("image.jp2", high.toSlice())
    Swag.require(actual.width == 137 and actual.height == 83 and actual.pixelFormat == .RGB8)
    Swag.require(low.count < high.count)
    for i in image.pixels.count
    {
        Swag.require(Math.abs(cast(s32, image.pixels[i]) - actual.pixels[i]) <= 2)
    }

    let coarse = expect Image.decode("image.jp2", low.toSlice())
    Swag.require(coarse.pixelFormat == .RGB8 and coarse.width == 137 and coarse.height == 83)
}

#test
{
    var image  = Image.create(29, 1, .Gray16)
    let pixels = cast([*] u16, image.pixels.storage())
    for i in 29
    {
        pixels[i] = cast(u16, 2000 * i)
    }

    let encoded = expect image.encodeToBytes("scan.jp2", Jp2.EncodeOptions{compression: .Lossy, quality: 100})
    let actual  = expect Image.decode("scan.jp2", encoded.toSlice())
    Swag.require(actual.width == 29 and actual.height == 1 and actual.pixelFormat == .Gray16)
    let sample = cast([*] const u16, actual.pixels.storage())
    for i in 29
    {
        Swag.require(Math.abs(cast(s32, pixels[i]) - sample[i]) <= 32)
    }

    var error: Swag.Error
    discard catch image.encodeToBytes("scan.jp2", Jp2.EncodeOptions{compression: .Lossy, quality: 0}) into error
    Swag.require(error.value() is BadParameterError)
}

#test
{
    let source   = Image.create(9, 7, .RGB8)
    let settings = Jp2.EncodeOptions{maximumLevels: 0}
    for suffix in ["image.J2K", "image.j2c", "image.jpc"]
    {
        Swag.require(Image.canSave(suffix))
        let bytes = expect source.encodeToBytes(suffix, settings)
        Swag.require(bytes[0] == 255 and bytes[1] == 79)
        let actual = expect Image.decode(suffix, bytes.toSlice())
        Swag.require(actual.width == 9 and actual.height == 7 and actual.pixelFormat == .RGB8)
        Swag.require(Slice.equals(source.pixels.toSlice(), actual.pixels.toSlice()))
    }

    let alpha = Image.create(11, 9, .GrayAlpha8)
    var error: Swag.Error
    discard catch alpha.encodeToBytes("image.j2k") into error
    Swag.require(error.value() is UnsupportedFormatError)
}

private func checkLossyAlpha!{T}(alpha, color: PixelFormat)
{
    const Width  = 137
    const Height = 83
    let channels = alpha.bitsPerPixel() / (#sizeof(T) * 8)
    var source   = Image.create(Width, Height, alpha)
    var opaque   = Image.create(Width, Height, color)
    let mask     = #sizeof(T) == 1 ? 255_u64 : 65535_u64
    let input    = cast([*] T, source.pixels.storage())
    let rgb      = cast([*] T, opaque.pixels.storage())
    for i in cast(u64, Width * Height)
    {
        for c in channels
        {
            let code = cast(T, (i * 371 + c * 2971 + (i / cast(u64, Width)) * (97 + c)) & mask)
            input[i * channels + c] = code
            if c + 1 < channels
            {
                rgb[i * (channels - 1) + c] = code
            }
        }
    }

    let options = Jp2.EncodeOptions{compression: .Lossy, quality: 25, tileSide: 64}
    let bytes   = expect source.encodeToBytes("alpha.jp2", options)
    let actual  = expect Image.decode("alpha.jp2", bytes.toSlice())
    let encoded = expect opaque.encodeToBytes("opaque.jp2", options)
    let colors  = expect Image.decode("opaque.jp2", encoded.toSlice())
    Swag.require(actual.width == Width and actual.height == Height and actual.pixelFormat == alpha)
    let samples = cast([*] const T, actual.pixels.storage())
    let lossy   = cast([*] const T, colors.pixels.storage())
    for i in cast(u64, Width * Height)
    {
        for c in channels - 1
        {
            Swag.require(samples[i * channels + c] == lossy[i * (channels - 1) + c])
        }

        let last = (i + 1) * channels - 1
        Swag.require(samples[last] == input[last])
    }
}

#test
{
    checkLossyAlpha!{u8}(.GrayAlpha8, .Gray8)
    checkLossyAlpha!{u8}(.RGBA8, .RGB8)
    checkLossyAlpha!{u16}(.GrayAlpha16, .Gray16)
    checkLossyAlpha!{u16}(.RGBA16, .RGB16)
}
