#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanInspection(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let modes = [ImageRendition.Composite, .Opaque, .Red, .Green, .Blue, .Alpha, .Luminance]
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = colorTableInput(format)
        for mode in modes
        {
            let settings = ImageInspection{rendition: mode, markClipping: mode != .Luminance, thresholds: {0.25, 0.75}}
            let native = source.inspected(settings)
            if hardware
            {
                let result = try source.inspected(settings, .Gpu, device)
                Swag.require(result.placement == .Gpu and Slice.equals(result.image.pixels.toSlice(), native.pixels.toSlice()))
            }
            else
            {
                let actual = try source.inspectedGpu(settings, device)
                Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
            }
        }
    }
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = associatedInspectionFixture(format, false)
        for rendition in FloatInspectionRenditions
        {
            let settings = ImageInspection{rendition: rendition, markClipping: true, thresholds: {0.25, 0.75}}
            let native = source.inspected(settings)
            let actual = try source.inspectedGpu(settings, device)
            Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
        }
    }

    for format in FloatInspectionFormats
    {
        let source = floatInspectionFixture(format, .Linear)
        for rendition in FloatInspectionRenditions
        {
            let settings = ImageInspection{rendition: rendition, markClipping: true, thresholds: {0.25, 0.75}}
            let native = source.inspected(settings)
            let actual = try source.inspectedGpu(settings, device)
            Swag.require(actual.colorEncoding == .Srgb)
            Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
        }
    }
    try verifyPackedIntegerInspection(device, hardware ? device : null)
    try verifyFloatGrayLuminance(device, hardware ? device : null)
    try verifyFloatColorLuminance(device, hardware ? device : null)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanInspection(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanInspection(false)
}
