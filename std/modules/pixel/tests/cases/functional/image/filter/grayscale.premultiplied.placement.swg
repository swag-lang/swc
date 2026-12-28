#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsGrayscaleFloat32(device))
    expect verifyPremultipliedGrayscale(device)
    let before = device.stats()
    for format in PremultipliedGrayscaleFormats
    {
        Gpu.Diagnostics.setStorageBufferLimit(device, premultipliedGrayscaleStorageLimit(format))
        expect verifyPremultipliedGrayscaleStorageLimit(format, device)
    }
    Swag.require(device.stats().submissions == before.submissions and device.stats().dispatches == before.dispatches)
}

#test
{
    for format in [PixelFormat.BGRA8, .RGBA16, .GrayAlpha8, .GrayAlpha16]
    {
        let source = premultipliedGrayscaleInput(format, 11, 5)
        var native = source
        native.grayscale(0.37)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var actual = source
            Swag.require((expect actual.grayscale(0.37, placement)) == .Cpu)
            assertExpandedStorage(ref actual, ref native)
        }
    }

    for format in [PixelFormat.GrayAlphaF16, .RGBAF16]
    {
        var unsupported = Image.create(5, 3, format, alphaMode: .Premultiplied)
        Slice.fill(unsupported.pixels.toSlice(), 117_u8)
        let original = unsupported
        requireError(try unsupported.grayscale(0.37, .Gpu), ImageProcessingError)
        assertExpandedStorage(ref unsupported, ref original)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let bytes: [6] u8 = [251, 0, 255, 1, 79, 128]
    let words: [6] u16 = [17291, 0, 65535, 1, 3853, 5000]
    for format in [PixelFormat.GrayAlpha8, .GrayAlpha16]
    {
        let samples = format == .GrayAlpha8 ? Slice.asBytes(bytes) : Slice.asBytes(words)
        let source = Image.create(3, 1, format, samples, .Premultiplied)
        var actual = source
        let storage = actual.pixels.storage()
        let submitted = device.stats().submissions
        expect actual.grayscaleGpu(device, 0)
        assertExpandedStorage(ref actual, ref source)
        Swag.require(actual.pixels.storage() == storage and device.stats().submissions == submitted)

        var native = source
        native.grayscale(0.37)
        expect actual.grayscaleGpu(device, 0.37)
        assertExpandedStorage(ref actual, ref native)
        let first = actual.pixels.toSlice()[until actual.bytesPerPixel]
        for sample in first
        {
            Swag.require(sample == 0)
        }
        Swag.require(actual.pixels.storage() == storage and actual.byteCount == source.byteCount)
    }
}
