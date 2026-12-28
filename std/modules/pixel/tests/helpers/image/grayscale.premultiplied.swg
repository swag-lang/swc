using Core

internal func premultipliedGrayscaleInput(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: .Premultiplied)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "premultiplied grayscale", signature: 23})
    let data = image.pixels.toSlice()
    for i in image.byteCount / 4
    {
        let pair = (i * 40503 + 1367) & 65535
        let sample = pair & 255
        let alpha = pair >> 8
        data[i * 4]     = cast(u8, sample)
        data[i * 4 + 1] = cast(u8, (sample * 23 + alpha * 31 + 3) & 255)
        data[i * 4 + 2] = cast(u8, (sample * 157 + alpha * 7 + 11) & 255)
        data[i * 4 + 3] = cast(u8, alpha)
    }

    return image
}

private func runPremultipliedGrayscale(image: *Image, factor: f32, device: Gpu.IDevice,
                                      hardware: maybe *Gpu.VulkanDevice) fail
    where lends image
    where waits
{
    if let adapter = hardware
    {
        Swag.require((try image.grayscale(factor, .Gpu, adapter)) == .Gpu)
    }
    else
    {
        try image.grayscaleGpu(device, factor)
    }
}

private func verifyPremultipliedGrayscaleImage(input: *const Image, factor: f32, device: Gpu.IDevice,
                                              hardware: maybe *Gpu.VulkanDevice) fail
    where waits
{
    var native = deref input
    var actual = deref input
    let storage = actual.pixels.buffer
    native.grayscale(factor)
    try runPremultipliedGrayscale(ref actual, factor, device, hardware)
    if not Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice())
    {
        for expected, at in native.pixels.toSlice() where expected != actual.pixels[at]
        {
            let atPixel = at & ~3_u64
            let sample = Slice.loadAt!{u32}(input.pixels.toSlice(), atPixel)
            Swag.require(false, Format.toString("% blend %, input word %, byte %: CPU %, GPU %",
                                                input.pixelFormat, factor, sample, at, expected, actual.pixels[at]).toString())
        }
    }

    assertExpandedStorage(ref actual, ref native)
    Swag.require(actual.pixels.buffer == storage)
    for i in actual.byteCount / 4
    {
        Swag.require(actual.pixels[4 * i + 3] == input.pixels[4 * i + 3])
    }
}

internal func verifyPremultipliedGrayscale(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = premultipliedGrayscaleInput(format, 17, 7)
        if not supportsGrayscaleFloat32(device)
        {
            var actual = input
            requireError(try runPremultipliedGrayscale(ref actual, 0.37, device, hardware), ImageProcessingError)
            assertExpandedStorage(ref actual, ref input)
            try runPremultipliedGrayscale(ref actual, 0, device, hardware)
            assertExpandedStorage(ref actual, ref input)
            continue
        }

        for factor in [-0.5_f32, 0, 0.00001, 0.37, 0.49999997, 0.5, 0.50000006, 0.99999994, 1, 1.5]
        {
            try verifyPremultipliedGrayscaleImage(ref input, factor, device, hardware)
        }

        // Every stored code at every alpha in each channel. These samples
        // include arbitrary stored colors above alpha.
        let sweep = premultipliedGrayscaleInput(format, 256, 256)
        try verifyPremultipliedGrayscaleImage(ref sweep, 0.5, device, hardware)
        try verifyPremultipliedGrayscaleImage(ref sweep, 1, device, hardware)

        // Also sample legitimately associated colors and luminance half ties.
        let straight = histogramTieInput(format)
        let associated = straight.convertedAlphaTo(.Premultiplied)
        try verifyPremultipliedGrayscaleImage(ref associated, 0.37, device, hardware)
        let ties = Image.create(straight.width, straight.height, format, straight.pixels.toSlice(), .Premultiplied)
        try verifyPremultipliedGrayscaleImage(ref ties, 1, device, hardware)

        var hidden = Image.create(1, 1, format, [255_u8, 39, 197, 0], .Premultiplied)
        let original = hidden
        try runPremultipliedGrayscale(ref hidden, 0, device, hardware)
        assertExpandedStorage(ref hidden, ref original)
        try runPremultipliedGrayscale(ref hidden, 0.37, device, hardware)
        Swag.require(Slice.loadAt!{u32}(hidden.pixels.toSlice(), 0) == 0)
    }
}

internal func verifyPremultipliedGrayscaleStorageLimit(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        // With a 2 KiB limit the normalization table fits, and the image resource fails.
        let source = premultipliedGrayscaleInput(format, 37, 19)
        var image = source
        let storage = image.pixels.buffer
        requireError(try runPremultipliedGrayscale(ref image, 0.37, device, hardware), Errors.BadParameterError)
        assertExpandedStorage(ref image, ref source)
        Swag.require(image.pixels.buffer == storage)
    }
}
