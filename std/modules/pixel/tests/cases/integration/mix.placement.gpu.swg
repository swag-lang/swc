#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func verifyVulkanMix(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for dstFormat in [PixelFormat.RGBA8, .BGRA8]
    {
        for srcFormat in [PixelFormat.RGBA8, .BGRA8]
        {
            let base = byteMixTestImage(dstFormat, 17, 9, 0x7AC12D01)
            let overlay = byteMixTestImage(srcFormat, 7, 5, 0x190E47B)
            let before = overlay
            for position in ByteMixPositions
            {
                for mode in [Image.MixMode.Copy, .SourceOver]
                {
                    let reference = base.mixed(overlay, position.x, position.y, mode)
                    if hardware
                    {
                        let copied = try base.mixed(overlay, position.x, position.y, mode, .Gpu, device)
                        Swag.require(copied.placement == .Gpu and copied.image.metadata[0].signature == 0x7AC12D01)
                        assertByteMixImage(ref copied.image, ref reference, ref base, ref overlay, position.x, position.y, mode)

                        var inPlace = base
                        let placement = try inPlace.mix(overlay, position.x, position.y, mode, .Gpu, device)
                        Swag.require(placement == .Gpu and inPlace.metadata[0].signature == 0x7AC12D01)
                        assertByteMixImage(ref inPlace, ref reference, ref base, ref overlay, position.x, position.y, mode)
                    }
                    else
                    {
                        let actual = try base.mixedByteGpu(ref overlay, position.x, position.y, mode, device)
                        assertByteMixImage(ref actual, ref reference, ref base, ref overlay, position.x, position.y, mode)
                    }
                }
            }
            Swag.require(Slice.equals(overlay.pixels.toSlice(), before.pixels.toSlice()))
        }
    }
    try verifyPackedMixCopy(device, hardware ? device : null)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanMix(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanMix(false)
}
