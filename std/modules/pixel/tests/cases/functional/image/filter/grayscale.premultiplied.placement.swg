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
    for format in [PixelFormat.BGRA8, .RGBA16]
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

    for format in [PixelFormat.GrayAlpha8, .RGBAF16]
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
    let samples: [2] u16 = [17291, 0]
    let source = Image.create(1, 1, .GrayAlpha16, Slice.asBytes(samples), .Premultiplied)
    var native = source
    native.grayscale(0.37)
    Swag.require(Slice.loadAt!{u32}(native.pixels.toSlice(), 0) == 0)
    var rejected = source
    requireError(try rejected.grayscale(0.37, .Gpu), ImageProcessingError)
    assertExpandedStorage(ref rejected, ref source)
}
