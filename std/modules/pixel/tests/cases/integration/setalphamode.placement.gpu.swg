#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanAlphaConversion(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8, .GrayAlpha8]
    {
        var image = rearrangeInput(format, 17, 9)
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let reference = image.convertedAlphaTo(association)
            if hardware
            {
                let copy = try image.convertedAlphaTo(association, .Gpu, device)
                Swag.require(copy.placement == .Gpu)
                assertRearrangedImage(ref copy.image, ref reference)
                Swag.require((try image.convertAlphaTo(association, .Gpu, device)) == .Gpu)
            }
            else
            {
                try image.convertAlphaGpu(association, device)
            }
            assertRearrangedImage(ref image, ref reference)
        }
    }
    let adapter = hardware ? device : null
    let start = device.stats().pipelineBinds
    try verifyPackedAlpha16Identity(device, adapter)
    Swag.require(device.stats().pipelineBinds == start)
    try verifyPackedAlpha16Conversion(device, adapter)
    if supportsPremultipliedAlpha16Gpu(device)
    {
        let limit = device.features().maxStorageBufferBytes
        Gpu.Diagnostics.setStorageBufferLimit(device, 256 * 1024)
        defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
        let submitted = device.stats().pipelineBinds
        try verifyPackedAlpha16ConversionStorageLimit(device, adapter)
        Swag.require(device.stats().pipelineBinds == submitted)
    }
    else
    {
        Swag.require(device.stats().pipelineBinds == start)
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanAlphaConversion(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanAlphaConversion(false)
}
