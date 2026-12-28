#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsGrayscaleFloat32(device))
    let start = device.stats()
    expect verifyFloatingGrayscale(device)
    let completed = device.stats()
    Swag.require(completed.dispatches - start.dispatches == 24)

    Gpu.Diagnostics.setStorageBufferLimit(device, 2048)
    expect verifyFloatingGrayscaleStorageLimit(device)
    Swag.require(device.stats().submissions == completed.submissions and device.stats().dispatches == completed.dispatches)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let start = device.stats()
    for format in [PixelFormat.RGBF32, .RGBAF32]
    {
        let input = floatingGrayscaleInput(format, 17, 7)
        var expected = input
        expected.grayscale(0.37)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var actual = input
            let storage = actual.pixels.storage()
            Swag.require((expect actual.grayscale(0.37, placement)) == .Cpu)
            assertRearrangedImage(ref actual, ref expected)
            Swag.require(actual.pixels.storage() == storage)
        }

        for bits in [0x3F800001_u32, 0xBF800001, 0x7F800000, 0xFF800000, 0x7F800001, 0xFFC00042]
        {
            for channel in 3_u64
            {
                var invalid = input
                let offset = invalid.byteCount - invalid.bytesPerPixel + channel * 4
                Slice.storeAt(invalid.pixels.toSlice(), offset, bits)
                let original = invalid
                let storage = invalid.pixels.storage()
                requireError(try invalid.grayscale(0.37, .Gpu), ImageProcessingError)
                requireError(try invalid.grayscaleGpu(device, 1), ImageProcessingError)
                expect invalid.grayscaleGpu(device, 0)
                assertRearrangedImage(ref invalid, ref original)
                Swag.require(invalid.pixels.storage() == storage)
            }
        }
    }

    for format in [PixelFormat.RGBF16, .RGBAF32, .GrayF32]
    {
        var image = rearrangeInput(format, 5, 3)
        let original = image
        requireError(try image.grayscale(0.5, .Gpu), ImageProcessingError)
        assertRearrangedImage(ref image, ref original)
    }
    Swag.require(device.stats().submissions == start.submissions and device.stats().dispatches == start.dispatches)
}
