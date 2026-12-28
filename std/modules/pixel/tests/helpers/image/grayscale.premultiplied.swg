using Core

const PremultipliedGrayscaleFormats = [PixelFormat.RGBA8, .BGRA8, .RGBA16, .GrayAlpha8, .GrayAlpha16]

internal func premultipliedGrayscaleInput(format: PixelFormat, width, height: s32)->Image
{
    if format.bitDepth() == 16
    {
        return packedAlpha16Input(format, width, height)
    }

    var image = Image.create(width, height, format, alphaMode: .Premultiplied)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "premultiplied grayscale", signature: 23})
    let data = image.pixels.toSlice()
    let size = cast(u64, image.bytesPerPixel)
    for i in image.byteCount / size
    {
        let pair = (i * 40503 + 1367) & 65535
        let sample = pair & 255
        let alpha = pair >> 8
        let at = i * size
        data[at] = cast(u8, sample)
        if not format.isGrayscale()
        {
            data[at + 1] = cast(u8, (sample * 23 + alpha * 31 + 3) & 255)
            data[at + 2] = cast(u8, (sample * 157 + alpha * 7 + 11) & 255)
        }
        data[at + size - 1] = cast(u8, alpha)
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
    let size = cast(u64, input.bytesPerPixel)
    let alphaBytes = cast(u64, input.pixelFormat.bitDepth() / 8)
    if not Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice())
    {
        for expected, at in native.pixels.toSlice() where expected != actual.pixels[at]
        {
            let start = at / size * size
            let alphaAt = start + size - alphaBytes
            let alpha = alphaBytes == 1 ? cast(u32, input.pixels[alphaAt]) :
                        cast(u32, Slice.loadAt!{u16}(input.pixels.toSlice(), alphaAt))
            Swag.require(false, Format.toString("% blend %, pixel %, alpha %, byte %: CPU %, GPU %",
                                                input.pixelFormat, factor, start / size, alpha, at, expected, actual.pixels[at]).toString())
        }
    }

    assertExpandedStorage(ref actual, ref native)
    Swag.require(actual.pixels.buffer == storage)
    Swag.require(actual.metadata.count == input.metadata.count)
    if input.metadata.count
    {
        Swag.require(actual.metadata[0].tag == input.metadata[0].tag and
                     actual.metadata[0].signature == input.metadata[0].signature)
        Swag.require(Slice.equals(actual.metadata[0].value.toSlice(), input.metadata[0].value.toSlice()))
    }
    for i in actual.byteCount / size
    {
        let start = i * size + size - alphaBytes
        Swag.require(Slice.equals(actual.pixels.toSlice()[start to][until alphaBytes],
                                  input.pixels.toSlice()[start to][until alphaBytes]))
    }
}

internal func verifyPremultipliedGrayscale(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in PremultipliedGrayscaleFormats
    {
        let input = premultipliedGrayscaleInput(format, 17, 9)
        if not supportsGrayscaleFloat32(device)
        {
            var actual = input
            let storage = actual.pixels.storage()
            requireError(try runPremultipliedGrayscale(ref actual, 0.37, device, hardware), ImageProcessingError)
            assertExpandedStorage(ref actual, ref input)
            try runPremultipliedGrayscale(ref actual, 0, device, hardware)
            assertExpandedStorage(ref actual, ref input)
            Swag.require(actual.pixels.storage() == storage)
            continue
        }

        for factor in [-0.5_f32, 0, 0.00001, 0.37, 0.49999997, 0.5, 0.50000006, 0.99999994, 1, 1.5]
        {
            try verifyPremultipliedGrayscaleImage(ref input, factor, device, hardware)
        }

        let wide = format.bitDepth() == 16
        // Byte formats cover every pair. The wide sweep covers every alpha, every stored
        // color code in each lane and a Cartesian set of edge code pairs.
        let extent = wide ? 257 : 256
        let sweep = premultipliedGrayscaleInput(format, extent, extent)
        try verifyPremultipliedGrayscaleImage(ref sweep, 0.5, device, hardware)
        try verifyPremultipliedGrayscaleImage(ref sweep, 1, device, hardware)

        var straight: Image
        if wide
        {
            straight = packedAlpha16Input(format, 17, 9, .Straight)
        }
        else if format.isGrayscale()
        {
            straight = Image.create(input.width, input.height, format, input.pixels.toSlice())
        }
        else
        {
            straight = histogramTieInput(format)
        }

        let associated = straight.convertedAlphaTo(.Premultiplied)
        try verifyPremultipliedGrayscaleImage(ref associated, 0.37, device, hardware)
        if format == .RGBA16
        {
            let stored: [8] u16 = [65535, 0, 0, 1, 65535, 65535, 65535, 1]
            var bright = Image.create(2, 1, format, Slice.asBytes(stored), .Premultiplied)
            var native = bright
            native.grayscale(1)
            try runPremultipliedGrayscale(ref bright, 1, device, hardware)
            // The unclamped logical red contributes through luminance before the final clamp.
            let expected: [8] u16 = [13933, 13933, 13933, 1, 65535, 65535, 65535, 1]
            Swag.require(Slice.equals(native.pixels.toSlice(), Slice.asBytes(expected)))
            Swag.require(Slice.equals(bright.pixels.toSlice(), Slice.asBytes(expected)))
        }
        else if not format.isGrayscale()
        {
            let ties = Image.create(straight.width, straight.height, format, straight.pixels.toSlice(), .Premultiplied)
            try verifyPremultipliedGrayscaleImage(ref ties, 1, device, hardware)
        }

        let hiddenBytes = [255_u8, 39, 197, 0, 37, 8, 0, 0]
        var hidden = Image.create(1, 1, format, hiddenBytes[until input.bytesPerPixel], .Premultiplied)
        let alphaBytes = format.bitDepth() / 8
        Slice.fill(hidden.pixels.toSlice()[hidden.byteCount - alphaBytes to], 0_u8)
        let original = hidden
        try runPremultipliedGrayscale(ref hidden, 0, device, hardware)
        assertExpandedStorage(ref hidden, ref original)
        try runPremultipliedGrayscale(ref hidden, 0.37, device, hardware)
        for sample in hidden.pixels.toSlice()
        {
            Swag.require(sample == 0)
        }
    }
}

func premultipliedGrayscaleStorageLimit(format: PixelFormat)->u64
    => format.bitDepth() == 16 ? 256_u64 * 1024 : 2048_u64

internal func verifyPremultipliedGrayscaleStorageLimit(format: PixelFormat, device: Gpu.IDevice,
                                                       hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    // At the selected limit the format's normalization table fits and the image resource fails.
    let extent = format.bitDepth() == 16 ? 257 : 37
    let source = premultipliedGrayscaleInput(format, extent, extent)
    var image = source
    let storage = image.pixels.buffer
    requireError(try runPremultipliedGrayscale(ref image, 0.37, device, hardware), Errors.BadParameterError)
    assertExpandedStorage(ref image, ref source)
    Swag.require(image.pixels.buffer == storage)
}
