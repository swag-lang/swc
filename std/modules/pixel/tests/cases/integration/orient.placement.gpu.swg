#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 7, 9)
        for orientation in 9_u32
        {
            var image = input
            let reference = input.oriented(orientation)
            let actual = expect image.orient(orientation, .Gpu, device)
            Swag.require(actual == .Gpu)
            assertRearrangedImage(ref image, ref reference)
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
