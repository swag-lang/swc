#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsGrayKernel(device))
    expect verifyGrayKernels(device)
}

#test
{
    for format in [PixelFormat.Gray8, .Gray16, .GrayAlpha8, .GrayAlpha16]
    {
        var source = grayKernelTestImage(format, 7, 9)
        let expected = source.withKernelApplied(.GaussianBlur3x3Light)
        let result = expect source.withKernelApplied(.GaussianBlur3x3Light, .Auto)
        Swag.require(result.placement == .Cpu)
        assertExpandedStorage(ref result.image, ref expected)
        Swag.require((expect source.applyKernel(.GaussianBlur3x3Light, .Cpu)) == .Cpu)
        assertExpandedStorage(ref source, ref expected)
    }

    var associated = grayKernelTestImage(.GrayAlpha16, 5, 3).convertedAlphaTo(.Premultiplied)
    let before = associated
    requireError(try associated.applyKernel(.BoxBlur3x3, .Gpu), ImageProcessingError)
    assertExpandedStorage(ref associated, ref before)

    var floating = Image.create(3, 7, .GrayF32)
    Slice.fill(floating.pixels.toSlice(), 0_u8)
    let floatingBefore = floating
    requireError(try floating.applyKernel(.Laplacian8, .Gpu), ImageProcessingError)
    assertExpandedStorage(ref floating, ref floatingBefore)
}
