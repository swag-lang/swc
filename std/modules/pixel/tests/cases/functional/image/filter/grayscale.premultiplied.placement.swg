#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsGrayscaleFloat32(device))
    expect verifyPremultipliedGrayscale(device)
    Gpu.Diagnostics.setStorageBufferLimit(device, 2048)
    expect verifyPremultipliedGrayscaleStorageLimit(device)
}

#test
{
    let source = premultipliedGrayscaleInput(.BGRA8, 11, 5)
    var native = source
    native.grayscale(0.37)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        var actual = source
        Swag.require((expect actual.grayscale(0.37, placement)) == .Cpu)
        assertExpandedStorage(ref actual, ref native)
    }

    for format in [PixelFormat.GrayAlpha8, .RGBA16]
    {
        var unsupported = Image.create(5, 3, format, alphaMode: .Premultiplied)
        Slice.fill(unsupported.pixels.toSlice(), 117_u8)
        let original = unsupported
        requireError(try unsupported.grayscale(0.37, .Gpu), ImageProcessingError)
        assertExpandedStorage(ref unsupported, ref original)
    }
}
