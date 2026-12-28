#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanHalf(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for mode in [AlphaMode.Straight, .Premultiplied]
        {
            for size in [[2, 2], [3, 7], [17, 9], [129, 19]]
            {
                let input = byteHalfTestImage(format, mode, size[0], size[1])
                let reference = input.halved()
                if hardware
                {
                    let copied = try input.halved(.Gpu, device)
                    Swag.require(copied.placement == .Gpu and copied.image.metadata[0].signature == 37)
                    assertByteHalfImage(ref copied.image, ref reference, ref input)

                    var inPlace = input
                    let placement = try inPlace.halve(.Gpu, device)
                    Swag.require(placement == .Gpu and inPlace.metadata[0].signature == 37)
                    assertByteHalfImage(ref inPlace, ref reference, ref input)
                }
                else
                {
                    let result = try input.halvedIntegerGpu(device)
                    assertByteHalfImage(ref result, ref reference, ref input)
                }
            }
        }
    }
    try verifyPackedHalf(device, hardware ? device : null)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanHalf(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanHalf(false)
}
