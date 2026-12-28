#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

private func verifyVulkanWeightedGray(device: *Gpu.VulkanDevice, physical: bool) fail
    where waits
{
    let source = weightedGrayInput()
    let hardware = physical ? device : null
    if not supportsWeightedResizeFloat(device)
    {
        var image = source
        let storage = image.pixels.storage()
        let submitted = device.stats().pipelineBinds
        if physical
        {
            requireError(try image.resize(19, 11, .Bilinear, .Gpu, device), ImageProcessingError)
            requireError(try image.fitInside(13, 14, .Hamming, .Gpu, device), ImageProcessingError)
            requireError(try image.cover(13, 14, .Area, .Gpu, device), ImageProcessingError)
        }
        else
        {
            requireError(try image.weightedResizeGpu(19, 11, .Bilinear, device), ImageProcessingError)
        }
        assertRearrangedImage(ref image, ref source)
        Swag.require(image.pixels.storage() == storage)
        Swag.require(device.stats().pipelineBinds == submitted)
    }
    else
    {
        try verifyWeightedGrayResize(device, hardware)
        if physical
        {
            for mode in WeightedGrayModes
            {
                let reference = source.fittedInside(13, 14, mode)
                let fit = try source.fittedInside(13, 14, mode, .Gpu, device)
                Swag.require(fit.placement == .Gpu)
                assertRearrangedImage(ref fit.image, ref reference)

                var image = source
                Swag.require((try image.fitInside(13, 14, mode, .Gpu, device)) == .Gpu)
                assertRearrangedImage(ref image, ref reference)

                let covered = source.covered(13, 14, mode)
                image = source
                Swag.require((try image.cover(13, 14, mode, .Gpu, device)) == .Gpu)
                assertRearrangedImage(ref image, ref covered)
            }

            var target = source.resized(19, 11, .Area)
            let storage = target.pixels.storage()
            let reference = target
            target.pixels[0] ^= 0xFF
            Swag.require((try source.resizedInto(ref target, 19, 11, .Area, .Gpu, device)) == .Gpu)
            assertRearrangedImage(ref target, ref reference)
            Swag.require(target.pixels.storage() == storage)
        }

        let limit = device.features().maxStorageBufferBytes
        Gpu.Diagnostics.setStorageBufferLimit(device, 2048)
        defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
        let submitted = device.stats().pipelineBinds
        try verifyWeightedGrayStorageLimit(device, hardware)
        Swag.require(device.stats().pipelineBinds == submitted)
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVulkanWeightedGray(device, false)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyVulkanWeightedGray(device, true)
}
