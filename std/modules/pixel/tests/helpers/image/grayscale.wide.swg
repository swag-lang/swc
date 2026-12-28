using Core

internal func wideGrayscaleInput(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "16-bit grayscale", value: "kept", signature: 11})
    let channels = cast(u64, format.channels())
    let pixels = image.pixels.toSlice()
    for i in cast(u64, width) * cast(u64, height)
    {
        let start = i * channels * 2
        let red = cast(u16, (i + 11) & 65535)
        let green = cast(u16, ((i * 317 + (i / 9) * 7231) ^ 0x7FFF) & 65535)
        let blue = cast(u16, ((i * 199 + 65535) ^ (i / 5)) & 65535)
        Slice.storeAt(pixels, start, red)
        Slice.storeAt(pixels, start + 2, green)
        Slice.storeAt(pixels, start + 4, blue)
        if channels == 4
        {
            Slice.storeAt(pixels, start + 6, cast(u16, (i * 62423) & 65535))
        }
    }

    return image
}

private func checkedGrayscaleDeviceRun(image: *Image, amount: f32, device: Gpu.IDevice,
                                       physical: maybe *Gpu.VulkanDevice) fail
    where lends image
    where waits
{
    if let hardware = physical
    {
        Swag.require((try image.grayscale(amount, .Gpu, hardware)) == .Gpu)
    }
    else
    {
        try image.grayscaleGpu(device, amount)
    }
}

internal func verifyGrayscaleIdentity(device: Gpu.IDevice, physical: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16]
    {
        let wide = format.bitDepth() == 16
        let limit = wide ? 65536_u32 : 256_u32
        var image = Image.create(256, cast(s32, limit / 256), format)
        image.metadata.add({tag: "gray samples", signature: 17})
        let input = image.pixels.toSlice()
        for code in limit
        {
            let at = cast(u64, code) * image.bytesPerPixel
            if wide
            {
                Slice.storeAt(input, at, cast(u16, code))
                if format.hasAlpha()
                {
                    Slice.storeAt(input, at + 2, cast(u16, 65535 - code))
                }
            }
            else
            {
                input[at] = cast(u8, code)
                if format.hasAlpha()
                {
                    input[at + 1] = cast(u8, 255 - code)
                }
            }
        }

        let original = image
        for amount in [-0.5_f32, 0, 0.00001, 0.37, 0.5, 0.99999994, 1, 1.5]
        {
            var reference = original
            reference.grayscale(amount)
            assertExpandedStorage(ref reference, ref original)
            try checkedGrayscaleDeviceRun(ref image, amount, device, physical)
            assertExpandedStorage(ref image, ref original)
        }

    }
}

private func verifyWideGrayscale(input: Image, amount: f32, device: Gpu.IDevice,
                                 physical: maybe *Gpu.VulkanDevice) fail
    where waits
{
    var actual = input
    var native = input
    let storage = actual.pixels.buffer
    native.grayscale(amount)
    try checkedGrayscaleDeviceRun(ref actual, amount, device, physical)
    assertExpandedStorage(ref actual, ref native)
    Swag.require(actual.pixels.buffer == storage)
    if input.pixelFormat.hasAlpha()
    {
        for pixel in input.byteCount / 8
        {
            let at = pixel * 8 + 6
            Swag.require(Slice.loadAt!{u16}(actual.pixels.toSlice(), at) == Slice.loadAt!{u16}(input.pixels.toSlice(), at))
        }
    }
}

private func verifyWideGrayscaleTies(format: PixelFormat, device: Gpu.IDevice,
                                     physical: maybe *Gpu.VulkanDevice) fail
    where waits
{
    const Samples: [5, 3] u16 = [[2500, 0, 0], [7500, 0, 0], [0, 13204, 0], [0, 0, 7500], [65535, 65535, 65535]]
    const Expected: [5] u16 = [531, 1595, 9444, 542, 65535]
    var image = wideGrayscaleInput(format, 5, 1)
    let bytes = image.pixels.toSlice()
    for pixel in 5
    {
        let start = pixel * image.bytesPerPixel
        for color in 3
        {
            Slice.storeAt(bytes, start + color * 2, Samples[pixel, color])
        }
    }

    var reference = image
    reference.grayscale()
    for expected, pixel in Expected
    {
        let start = pixel * reference.bytesPerPixel
        for color in 3
        {
            Swag.require(Slice.loadAt!{u16}(reference.pixels.toSlice(), start + color * 2) == expected)
        }
    }
    try verifyWideGrayscale(image, 1, device, physical)
}

internal func verifyWideGrayscaleDevice(device: Gpu.IDevice, physical: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGB16, .RGBA16]
    {
        let odd = wideGrayscaleInput(format, 17, 5)
        if not supportsGrayscaleFloat32(device)
        {
            var image = odd
            requireError(try checkedGrayscaleDeviceRun(ref image, 0.5, device, physical), ImageProcessingError)
            assertExpandedStorage(ref image, ref odd)
            continue
        }

        try verifyWideGrayscaleTies(format, device, physical)
        let singleton = wideGrayscaleInput(format, 1, 1)
        try verifyWideGrayscale(singleton, 0.5, device, physical)
        for amount in [-0.25_f32, 0, 0.00001, 0.37, 0.49999997, 0.5, 0.50000006, 0.99999994, 1, 1.25]
        {
            try verifyWideGrayscale(odd, amount, device, physical)
        }

        // All 65,536 red codes, varied green and blue, and the next dispatch row.
        let sweep = wideGrayscaleInput(format, 257, 256)
        try verifyWideGrayscale(sweep, 0.5, device, physical)
        try verifyWideGrayscale(sweep, 1, device, physical)
    }
}
