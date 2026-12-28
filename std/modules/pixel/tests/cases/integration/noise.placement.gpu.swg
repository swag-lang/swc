#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanNoise(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let strict = noiseStrictSupport(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = expandTestImage(format, .Straight, 17, 19)
        for kind in SeededNoiseTestKinds
        {
            var settings = Noise.FastNoise{kind: kind, seed: -431, frequency: 0.137}
            var actual = input
            if not strict
            {
                var error: Swag.Error
                if hardware
                {
                    discard catch actual.fillNoise(ref settings, .Gpu, device) into error
                }
                else
                {
                    discard catch actual.fillByteNoiseGpu(settings, device) into error
                }
                Swag.require(error.value() is ImageProcessingError)
                assertRearrangedImage(ref actual, ref input)
            }
            else
            {
                var native = input
                native.fillNoise(ref settings)
                if hardware
                {
                    let placement = try actual.fillNoise(ref settings, .Gpu, device)
                    Swag.require(placement == .Gpu)
                }
                else
                {
                    try actual.fillByteNoiseGpu(settings, device)
                }
                assertByteNoiseParity(ref actual, ref native, ref input)
                let first = actual
                try actual.fillByteNoiseGpu(settings, device)
                assertRearrangedImage(ref actual, ref first)
            }
        }
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanNoise(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanNoise(false)
}
