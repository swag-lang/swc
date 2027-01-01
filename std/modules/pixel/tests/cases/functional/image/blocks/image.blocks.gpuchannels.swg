#global #[Swag.StrictSafety]
#global private

using Core

func checkChannels(encoder: *GpuTextureEncoder, image: Image)
{
    let red = expect encoder.encodeBc4(image)
    let rg  = expect encoder.encodeBc5(image)
    let rgb = expect encoder.encodeNormalPlanes(image)
    let cpuRed = expect CompressedTextureSource.encode(image, .BC4)
    let cpuRg  = expect CompressedTextureSource.encode(image, .BC5)
    let cpuRgb = expect CompressedTextureSource.encodeNormalPlanes(image)
    Swag.require(red.isTopDown() and rg.isTopDown() and not red.hasAlpha and not rg.hasAlpha)
    Swag.require(red.format == .BC4 and rg.format == .BC5)
    Swag.require(Slice.equals(red.data(), cpuRed.data()))
    Swag.require(Slice.equals(rg.data(), cpuRg.data()))
    Swag.require(Slice.equals(rgb.toSlice(), cpuRgb.toSlice()))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()
    var image = Image.create(67, 35, .RGBA8)
    for i in image.pixels.count
    {
        image.pixels[i] = cast(u8, (i * 73 + i / 11) & 255)
    }

    checkChannels(ref encoder, image)
    checkChannels(ref encoder, image.convertedSamplesTo(.RGB8))
    var small = Image.create(4, 4, .RGBA8)
    for i in 16_u64
    {
        small.pixels[4 * i]     = i == 0 ? 0 : i == 1 ? 255 : 42
        small.pixels[4 * i + 1] = i & 1 == 0 ? 0 : 255
        small.pixels[4 * i + 2] = 123
    }

    checkChannels(ref encoder, small)
    checkChannels(ref encoder, Image.create(1, 1, .RGBA8))
}
