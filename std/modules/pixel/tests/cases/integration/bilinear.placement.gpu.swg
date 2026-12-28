#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    if not supportsBilinearFloat(device)
    {
        let input = weightedResizeInput(.RGBA8)
        var rejected: Swag.Error
        discard catch input.resized(19, 11, .Bilinear, .Gpu, device) into rejected
        Swag.require(rejected.value() is ImageProcessingError)
        Console.println("Weighted resize device lacks strict float32 controls. Rejection verified.")
        return
    }

    for format in [PixelFormat.RGBA8, .RGBAF32]
    {
        let input = weightedResizeInput(format)
        for size in NearestTestExtents
        {
            let expected = input.resized(size[0], size[1], .Bilinear)
            let result = expect input.resized(size[0], size[1], .Bilinear, .Gpu, device)
            Swag.require(result.placement == .Gpu)
            assertWeightedResize(ref result.image, ref expected)
        }

        let expected = input.resized(23, 12, .Bilinear)
        var target = expected
        let storage = target.pixels.storage()
        let actual = expect input.resizedInto(ref target, 23, 12, .Bilinear, .Gpu, device)
        Swag.require(actual == .Gpu and target.pixels.storage() == storage)
        assertWeightedResize(ref target, ref expected)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
