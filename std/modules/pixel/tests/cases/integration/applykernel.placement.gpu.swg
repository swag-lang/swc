#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanConvolution(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8, .RGB8, .BGR8]
    {
        let input = byteKernelTestImage(format, 17, 9)
        var source = input
        for kernel in ByteKernelTestKernels
        {
            let reference = source.withKernelApplied(kernel)
            if hardware
            {
                let copied = try source.withKernelApplied(kernel, .Gpu, device)
                Swag.require(copied.placement == .Gpu and copied.image.metadata[0].signature == 7)
                assertByteKernelParity(ref copied.image, ref reference, ref input, kernel)

                var inPlace = input
                let placement = try inPlace.applyKernel(kernel, .Gpu, device)
                Swag.require(placement == .Gpu and inPlace.metadata[0].signature == 7)
                assertByteKernelParity(ref inPlace, ref reference, ref input, kernel)
            }
            else
            {
                let result = try source.withPackedKernelAppliedGpu(kernel, device)
                assertByteKernelParity(ref result, ref reference, ref input, kernel)
            }
            Swag.require(Slice.equals(source.pixels.toSlice(), input.pixels.toSlice()))
        }
    }

    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanConvolution(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanConvolution(false)
}
