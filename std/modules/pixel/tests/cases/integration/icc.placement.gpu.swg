#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer Gpu.VulkanDevice.close(device)
    for format in [PixelFormat.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16]
    {
        for size in [[17_s32, 7], [257, 257]]
        {
            let input = grayIccInput("icc-graylab.tif", size[0], size[1], format)
            var native = input
            expect native.convertIccToSrgb()
            var gpu = input
            Swag.require(expect gpu.convertIccToSrgb(.Gpu, device) == .Gpu)
            assertGrayIccResult(ref gpu, ref native)
        }
    }

    let input = grayIccInput("icc-gray.tif", 11, 7, .GrayAlpha8)
    var native = input
    native.convertToDisplayColors()
    var gpu = input
    Swag.require(expect gpu.convertToDisplayColors(.Gpu, device) == .Gpu)
    assertGrayIccResult(ref gpu, ref native)
    Swag.require(gpu.hasDisplayColors() and device.stats().validationMessages == 0)
}
