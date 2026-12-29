using Core

internal func grayKernelTestImage(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "gray kernel", value: "kept", signature: 23})
    let bits = format.bitDepth()
    let data = image.pixels.toSlice()
    var seed = 0x7A21D93B_u32
    for pixel in image.byteCount / image.bytesPerPixel
    {
        let start = pixel * image.bytesPerPixel
        let luminance = nextRandom(ref seed)
        let alpha = pixel % 5 == 0 ? 0_u32 : nextRandom(ref seed)
        if bits == 8
        {
            data[start] = cast #wrap(u8, luminance)
            if format.hasAlpha()
            {
                data[start + 1] = cast #wrap(u8, alpha)
            }
        }
        else
        {
            Slice.storeAt(data, start, cast #wrap(u16, luminance))
            if format.hasAlpha()
            {
                Slice.storeAt(data, start + 2, cast #wrap(u16, alpha))
            }
        }
    }

    return image
}

private func assertGrayKernelBytes(expected, actual: *const Image, kernel: Image.Kernel)
{
    let source = expected.pixels.toSlice()
    let result = actual.pixels.toSlice()
    Swag.require(source.count == result.count)
    if not Slice.equals(source, result)
    {
        for sample, at in source where result[at] != sample
        {
            Swag.require(false, Format.toString("% %, % x %, byte %: CPU %, GPU %",
                                                expected.pixelFormat, kernel, expected.width, expected.height,
                                                at, sample, result[at]).toString())
        }
    }
}

private func verifyGrayKernelImage(input: *const Image, kernel: Image.Kernel, device: Gpu.IDevice,
                                   physical: maybe *Gpu.VulkanDevice) fail
    where waits
{
    var source = deref input
    let native = source.withKernelApplied(kernel)
    if let hardware = physical
    {
        let copied = try source.withKernelApplied(kernel, .Gpu, hardware)
        Swag.require(copied.placement == .Gpu)
        assertGrayKernelBytes(ref native, ref copied.image, kernel)
        assertExpandedStorage(ref copied.image, ref native)
        assertExpandedStorage(ref source, input)

        let storage = source.pixels.buffer
        let placed = try source.applyKernel(kernel, .Gpu, hardware)
        Swag.require(placed == .Gpu and source.pixels.buffer == storage)
        assertExpandedStorage(ref source, ref native)
    }
    else
    {
        let result = try source.withPackedKernelAppliedGpu(kernel, device)
        assertGrayKernelBytes(ref native, ref result, kernel)
        Swag.require(result.pixelFormat == input.pixelFormat and result.colorEncoding == input.colorEncoding)
        Swag.require(result.alphaMode == input.alphaMode and result.width == input.width and result.height == input.height)
        assertExpandedStorage(ref source, input)
    }
}

private func verifyGrayKernelCoverage(format: PixelFormat, device: Gpu.IDevice, physical: maybe *Gpu.VulkanDevice) fail
    where waits
{
    var hidden = grayKernelTestImage(format, 7, 5)
    let bytes = hidden.pixels.toSlice()
    let sampleBytes = format.bitDepth() / 8
    for pixel in hidden.byteCount / hidden.bytesPerPixel
    {
        let alpha = pixel * hidden.bytesPerPixel + sampleBytes
        Slice.clear(bytes[alpha until alpha + sampleBytes])
    }

    // With no visible neighbors even the filtered gray of a transparent
    // pixel remains intact.
    let actual = try hidden.withPackedKernelAppliedGpu(.GaussianBlur5x5, device)
    Swag.require(Slice.equals(actual.pixels.toSlice(), hidden.pixels.toSlice()))
    try verifyGrayKernelImage(ref hidden, .GaussianBlur5x5, device, physical)

    var tie = Image.create(3, 3, format)
    Slice.fill(tie.pixels.toSlice(), 0_u8)
    let data = tie.pixels.toSlice()
    let second = 2 * cast(u64, tie.bytesPerPixel)
    // Two faintly covered samples with different gray codes contribute.
    // The center still has its original zero alpha.
    data[sampleBytes] = 1
    data[second] = 1
    data[second + sampleBytes] = 1
    try verifyGrayKernelImage(ref tie, .BoxBlur3x3, device, physical)
}

internal func verifyGrayKernels(device: Gpu.IDevice, physical: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.Gray8, .Gray16, .GrayAlpha8, .GrayAlpha16]
    {
        if not supportsGrayKernel(device)
        {
            var input = grayKernelTestImage(format, 17, 7)
            let before = input
            if let hardware = physical
            {
                requireError(try input.applyKernel(.BoxBlur3x3, .Gpu, hardware), ImageProcessingError)
            }
            else
            {
                requireError(try input.withPackedKernelAppliedGpu(.BoxBlur3x3, device), ImageProcessingError)
            }
            assertExpandedStorage(ref input, ref before)
            continue
        }

        for size in [[1, 1], [1, 9], [9, 1], [2, 3], [7, 9], [19, 17]]
        {
            let input = grayKernelTestImage(format, size[0], size[1])
            for kernel in ByteKernelTestKernels
            {
                try verifyGrayKernelImage(ref input, kernel, device, physical)
            }
        }

        if format.hasAlpha()
        {
            try verifyGrayKernelCoverage(format, device, physical)
        }
    }
}
