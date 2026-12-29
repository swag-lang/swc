#global #[Swag.StrictSafety]
using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8, .RGB8, .BGR8]
    {
        for size in [[1, 1], [1, 9], [9, 1], [2, 3], [7, 9], [19, 17]]
        {
            let input = byteKernelTestImage(format, size[0], size[1])
            var source = input
            for kernel in ByteKernelTestKernels
            {
                let reference = source.withKernelApplied(kernel)
                let actual = expect source.withPackedKernelAppliedGpu(kernel, device)
                assertByteKernelParity(ref actual, ref reference, ref input, kernel)
                Swag.require(Slice.equals(source.pixels.toSlice(), input.pixels.toSlice()))
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    var hidden = byteKernelTestImage(.RGBA8, 17, 9)
    for i in hidden.byteCount / 4
    {
        hidden.pixels[4 * i + 3] = 0
    }

    for kernel in ByteKernelTestKernels where kernelFiltersAlpha(cast([..] const s32, kernel))
    {
        let actual = expect hidden.withPackedKernelAppliedGpu(kernel, device)
        Swag.require(Slice.equals(actual.pixels.toSlice(), hidden.pixels.toSlice()))
    }

    // Only two covered samples reach the center. Their colors average to one half
    // and the originally transparent center keeps zero alpha.
    var tie = Image.create(3, 3, .BGRA8)
    Slice.fill(tie.pixels.toSlice(), 0_u8)
    Slice.storeAt(tie.pixels.toSlice(), 0, 0xFF000000_u32)
    Slice.storeAt(tie.pixels.toSlice(), 8, 0xFF010101_u32)
    let actual = expect tie.withPackedKernelAppliedGpu(.BoxBlur3x3, device)
    let reference = tie.withKernelApplied(.BoxBlur3x3)
    assertByteKernelParity(ref actual, ref reference, ref tie, .BoxBlur3x3)
    Swag.require(Slice.loadAt!{u32}(actual.pixels.toSlice(), 16) == 0x00010101)
}

#test
{
    let input = byteKernelTestImage(.RGBA8, 17, 9)
    var source = input
    for kernel in ByteKernelTestKernels
    {
        let reference = source.withKernelApplied(kernel)
        let copied = expect source.withKernelApplied(kernel, .Auto)
        Swag.require(copied.placement == .Cpu and copied.image.metadata[0].signature == 7)
        Swag.require(Slice.equals(copied.image.pixels.toSlice(), reference.pixels.toSlice()))
        Swag.require(Slice.equals(source.pixels.toSlice(), input.pixels.toSlice()))

        var image = input
        let actual = expect image.applyKernel(kernel, .Cpu)
        Swag.require(actual == .Cpu and image.metadata[0].signature == 7)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
    }

    var unsupported = input.convertedAlphaTo(.Premultiplied)
    let before = unsupported
    var error: Swag.Error
    discard catch unsupported.applyKernel(.BoxBlur3x3, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(unsupported.pixels.toSlice(), before.pixels.toSlice()))
    Swag.require(unsupported.metadata[0].signature == 7)
}
