#global #[Swag.StrictSafety]
#global private

using Core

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

    requireChannelBlocks(ref encoder, image)
    requireChannelBlocks(ref encoder, image.convertedSamplesTo(.RGB8))
    requireChannelBlocks(ref encoder, image.convertedSamplesTo(.Gray8))

    // Every possible SIMD remainder, including row padding for packed samples.
    for width in 32_s32 until 64
    {
        var gray = Image.create(width, 5, .Gray8)
        var rgb  = Image.create(width, 5, .RGB8)
        for i in gray.pixels.count
        {
            gray.pixels[i]        = cast(u8, (i * 13) & 255)
            rgb.pixels[i * 3]     = gray.pixels[i]
            rgb.pixels[i * 3 + 1] = cast(u8, (i * 7) & 255)
            rgb.pixels[i * 3 + 2] = cast(u8, (i * 31) & 255)
        }

        requireChannelBlocks(ref encoder, gray)
        requireChannelBlocks(ref encoder, rgb)
        requireChannelBlocks(ref encoder, rgb.convertedSamplesTo(.RGBA8))
    }

    var small = Image.create(4, 4, .RGBA8)
    for i in 16_u64
    {
        small.pixels[4 * i]     = i == 0 ? 0 : i == 1 ? 255 : 42
        small.pixels[4 * i + 1] = i & 1 == 0 ? 0 : 255
        small.pixels[4 * i + 2] = 123
    }

    // Switching between packed channels and RGBA must preserve the layout
    // even when the smaller image fits the retained buffers.
    let before = expect encoder.encodeBc7(small)
    requireChannelBlocks(ref encoder, small)
    let after = expect encoder.encodeBc7(small)
    Swag.require(Slice.equals(before.data(), after.data()))
    requireChannelBlocks(ref encoder, Image.create(1, 1, .RGBA8))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    requireChannelBlocks(ref encoder, channelSpanImage())
    requireChannelBlocks(ref encoder, channelEndpointImage())
}
