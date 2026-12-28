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
        let input = rearrangeInput(format, 11, 7)
        for size in [[1, 1], [1, 7], [11, 1], [11, 7], [7, 11]]
        {
            let expectedFit = input.fittedInside(size[0], size[1], .Nearest)
            let expectedCover = input.covered(size[0], size[1], .Nearest)
            let fit = expect input.fittedInside(size[0], size[1], .Nearest, .Gpu, device)
            let cover = expect input.covered(size[0], size[1], .Nearest, .Gpu, device)
            Swag.require(fit.placement == .Gpu and cover.placement == .Gpu)
            assertRearrangedImage(ref fit.image, ref expectedFit)
            assertRearrangedImage(ref cover.image, ref expectedCover)
            var image = input
            Swag.require((expect image.fitInside(size[0], size[1], .Nearest, .Gpu, device)) == .Gpu)
            assertRearrangedImage(ref image, ref expectedFit)
            image = input
            Swag.require((expect image.cover(size[0], size[1], .Nearest, .Gpu, device)) == .Gpu)
            assertRearrangedImage(ref image, ref expectedCover)
        }
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let input = weightedResizeInput(.RGBA8)
    if not supportsWeightedResizeFloat(device)
    {
        var error: Swag.Error
        discard catch input.covered(13, 14, .Bicubic, .Gpu, device) into error
        Swag.require(error.value() is ImageProcessingError)
        Console.println("Weighted cover device lacks strict float32 controls. Rejection verified.")
        return
    }
    for size in [[1, 7], [19, 1], [13, 14], [18, 8]]
    {
        for mode in [Image.ResizeMode.Bilinear, .Bicubic, .Gaussian, .Quadratic, .Hermite, .Hamming, .CatmullRom, .Area]
        {
            let reference = input.covered(size[0], size[1], mode)
            let actual = expect input.covered(size[0], size[1], mode, .Gpu, device)
            Swag.require(actual.placement == .Gpu)
            assertWeightedResize(ref actual.image, ref reference)
            var image = input
            Swag.require((expect image.cover(size[0], size[1], mode, .Gpu, device)) == .Gpu)
            assertWeightedResize(ref image, ref reference)
        }
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
