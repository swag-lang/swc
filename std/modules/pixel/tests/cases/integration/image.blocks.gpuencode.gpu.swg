#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

// The shader computes with integers only, so a Vulkan device gives the blocks of the software one.
func verifyVulkanBlocks(hardware: bool) fail
{
    let software = try Gpu.CpuDevice.open({})
    defer Gpu.CpuDevice.close(software)
    var reference: GpuTextureEncoder
    try reference.open(software)
    defer reference.close()

    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var encoder: GpuTextureEncoder
    try encoder.open(device)
    defer encoder.close()

    // Reuse both buffers, then change only one byte count at a time.
    for size in [[4, 4], [2, 8], [8, 2], [5, 3], [1, 1], [9, 7], [37, 30], [256, 130]]
    {
        let image    = lineBlocksImage(size[0], size[1])
        let blocks   = try encoder.encodeBc7(image)
        let expected = try reference.encodeBc7(image)
        requireLineBlocks(ref image, ref blocks)
        Swag.require(Slice.equals(blocks.data(), expected.data()))
    }

    let noisy    = noisyBlocksImage()
    let actual   = try encoder.encodeBc7(noisy)
    let expected = try reference.encodeBc7(noisy)
    Swag.require(Slice.equals(actual.data(), expected.data()))

    let noisyAlpha         = noisyAlphaEdgesImage()
    let actualNoisyAlpha   = try encoder.encodeBc7(noisyAlpha)
    let expectedNoisyAlpha = try reference.encodeBc7(noisyAlpha)
    Swag.require(Slice.equals(actualNoisyAlpha.data(), expectedNoisyAlpha.data()))

    let crossed       = crossedBlocksImage()
    let actualAlpha   = try encoder.encodeBc7(crossed)
    let expectedAlpha = try reference.encodeBc7(crossed)
    Swag.require(Slice.equals(actualAlpha.data(), expectedAlpha.data()))

    for alpha in [false, true]
    {
        let image = partitionBlocksImage(alpha)
        let gpu   = try encoder.encodeBc7(image)
        let cpu   = try reference.encodeBc7(image)
        Swag.require(Slice.equals(gpu.data(), cpu.data()))

        let synthetic = syntheticBlocksImage(alpha)
        let gpuSynthetic = try encoder.encodeBc7(synthetic)
        let cpuSynthetic = try reference.encodeBc7(synthetic)
        Swag.require(Slice.equals(gpuSynthetic.data(), cpuSynthetic.data()))
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanBlocks(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanBlocks(false)
}
