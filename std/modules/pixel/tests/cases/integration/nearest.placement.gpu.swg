#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 17, 9)
        for size in NearestTestExtents
        {
            let reference = input.resized(size[0], size[1], .Nearest)
            let result = expect input.resized(size[0], size[1], .Nearest, .Gpu, device)
            Swag.require(result.placement == .Gpu)
            assertRearrangedImage(ref result.image, ref reference)
        }
    }

    let input = rearrangeInput(.RGBA8, 65537, 1)
    let reference = input.resized(65539, 1, .Nearest)
    var image = input
    let actual = expect image.resize(65539, 1, .Nearest, .Gpu, device)
    Swag.require(actual == .Gpu)
    assertRearrangedImage(ref image, ref reference)

    var target = reference
    let storage = target.pixels.storage()
    let into = expect input.resizedInto(ref target, 65539, 1, .Nearest, .Gpu, device)
    Swag.require(into == .Gpu and target.pixels.storage() == storage)
    assertRearrangedImage(ref target, ref reference)
    Swag.require(device.stats().validationMessages == 0)
}
