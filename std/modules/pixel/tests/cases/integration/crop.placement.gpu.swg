#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 17, 9)
        for rect in CropTestRegions
        {
            let reference = input.cropped(rect.x, rect.y, rect.width, rect.height)
            let output = expect input.cropped(rect.x, rect.y, rect.width, rect.height, .Gpu, device)
            Swag.require(output.placement == .Gpu)
            assertRearrangedImage(ref output.image, ref reference)

            var image = input
            let rectangle = Math.Rectangle{cast(f32, rect.x), cast(f32, rect.y), cast(f32, rect.width), cast(f32, rect.height)}
            let actual = expect image.crop(rectangle, .Gpu, device)
            Swag.require(actual == .Gpu)
            assertRearrangedImage(ref image, ref reference)
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
