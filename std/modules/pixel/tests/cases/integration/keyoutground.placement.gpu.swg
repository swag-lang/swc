#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanGroundKey(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for pair in keyOutTestPairs()
        {
            var input = keyOutTestImage(format, 17, 19)
            var endpoint = Image.create(1, 1, format)
            endpoint.fill(pair.foreground)
            Slice.copy(input.pixels.toSlice()[until 4], endpoint.pixels.toSlice())
            var native = input
            native.keyOutGround(pair.ground, pair.foreground)
            var actual = input
            if hardware
            {
                let placement = try actual.keyOutGround(pair.ground, pair.foreground, .Gpu, device)
                Swag.require(placement == .Gpu)
            }
            else
            {
                try actual.keyOutByteGpu(pair.ground, pair.foreground, device)
            }
            assertKeyOutImage(ref actual, ref native)
        }
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanGroundKey(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanGroundKey(false)
}
