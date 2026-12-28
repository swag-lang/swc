#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanGradient(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let first = Color.fromArgb(219, 97, 33, 17)
    let last  = Color.fromArgb(7, 23, 123, 241)
    for format in PackedRearrangeTestFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            let input = expandTestImage(format, mode, 17, 19)
            var reference = input
            reference.fillGradient(first, last)
            var actual = input
            if hardware
            {
                let placement = try actual.fillGradient(first, last, .Gpu, device)
                Swag.require(placement == .Gpu)
            }
            else
            {
                try actual.fillGradientRowGpu(first, last, device)
            }
            assertRearrangedImage(ref actual, ref reference)
        }
    }

    let features = device.features()
    let strict = features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let cases: [2] struct { corners: FillGradient4Context, width, height: s32 } =
            [{gradientWideCorners(), 1025, 4}, {gradientContrastCorners(), 17, 19}]
        for test, index in cases
        {
            let input = expandTestImage(format, .Straight, test.width, test.height)
            let corners = ref test.corners
            var reference = input
            fillNativeCornerGradient(ref reference, corners)
            var actual = input
            if not strict and index == 1
            {
                var error: Swag.Error
                if hardware
                {
                    discard catch actual.fillGradient(corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight, .Gpu, device) into error
                }
                else
                {
                    discard catch actual.fillGradientCornersGpu(corners, device) into error
                }
                Swag.require(error.value() is ImageProcessingError)
                assertRearrangedImage(ref actual, ref input)
            }
            else
            {
                if hardware
                {
                    let placement = try actual.fillGradient(corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight, .Gpu, device)
                    Swag.require(placement == .Gpu)
                }
                else
                {
                    try actual.fillGradientCornersGpu(corners, device)
                }
                assertRearrangedImage(ref actual, ref reference)
            }
        }
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanGradient(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanGradient(false)
}
