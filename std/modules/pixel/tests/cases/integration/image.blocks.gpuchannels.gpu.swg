#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanChannels(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var encoder: GpuTextureEncoder
    try encoder.open(device)
    defer encoder.close()

    for size in [[4, 4], [2, 8], [8, 2], [5, 3], [1, 1], [9, 7], [37, 30], [256, 130]]
    {
        requireChannelBlocks(ref encoder, lineBlocksImage(size[0], size[1]))
    }

    requireChannelBlocks(ref encoder, channelSpanImage())
    requireChannelBlocks(ref encoder, channelEndpointImage())

    // Cross the band threshold with partial rows on both axes. Successive
    // formats reuse the same slots with different packed strides.
    let large = lineBlocksImage(1031, 1025)
    requireChannelBlocks(ref encoder, large)
    requireChannelBlocks(ref encoder, large.convertedSamplesTo(.RGB8))

    // With two default bands the first BC4 upload exceeds the result
    // at height 1025. At 1024 each upload fills the result exactly.
    for height in [1025, 1024]
    {
        let aligned = large.cropped(0, 0, 1024, height)
        for format in [PixelFormat.RGBA8, PixelFormat.RGB8]
        {
            let source = aligned.convertedSamplesTo(format)
            let gpu    = expect encoder.encodeBc4(source)
            let cpu    = expect CompressedTextureSource.encode(source, .BC4)
            Swag.require(Slice.equals(gpu.data(), cpu.data()))
        }
    }

    // Cross the threshold for parallel BC5 packing and reuse both slots.
    // The short final band has partial blocks on both axes.
    let wide = lineBlocksImage(2563, 2049)
    for format in [PixelFormat.RGBA8, PixelFormat.RGB8]
    {
        var source = wide.convertedSamplesTo(format)
        for width in [2563, 2560]
        {
            if source.width != width
            {
                source.crop(0, 0, width, source.height)
            }

            let gpu = expect encoder.encodeBc5(source)
            let cpu = expect CompressedTextureSource.encode(source, .BC5)
            Swag.require(Slice.equals(gpu.data(), cpu.data()))
        }
    }

    // Four equal BC5 bands leave no gap between the second readback
    // and the fourth upload. Check the boundary with both slots in use.
    let square = wide.cropped(0, 0, 2048, 2048)
    let blocks = expect encoder.encodeBc5(square)
    let reference = expect CompressedTextureSource.encode(square, .BC5)
    Swag.require(Slice.equals(blocks.data(), reference.data()))

    requireChannelBlocks(ref encoder, noisyBlocksImage())
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanChannels(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanChannels(false)
}
