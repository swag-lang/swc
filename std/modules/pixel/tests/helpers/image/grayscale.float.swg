using Core

func floatingGrayscaleInput(format: PixelFormat, width: s32 = 73, height: s32 = 71)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Linear)
    image.metadata.add({tag: "floating grayscale", value: "kept", signature: 97})
    const Colors = [0_u32, 0x80000000, 1, 0x80000001, 0x007FFFFF, 0x807FFFFF, 0x00800000, 0x80800000,
                    0x33800000, 0xB3800000, 0x3E800000, 0xBE800000, 0x3F7FFFFF, 0xBF7FFFFF, 0x3F800000, 0xBF800000]
    const Alphas = [0_u32, 0x80000000, 1, 0x80000001, 0x3F800000, 0xC0000000, 0x7F800000, 0xFF800000,
                    0x7F800001, 0xFF800001, 0x7FC00042, 0xFFC0BEEF]
    const Combinations = Colors.count * Colors.count * Colors.count
    let bytes = image.pixels.toSlice()
    let size  = cast(u64, image.bytesPerPixel)
    for pixel in image.byteCount / size
    {
        let start = pixel * size
        var bucket = pixel
        for channel in 3_u64
        {
            var code: u32
            if pixel < Combinations
            {
                code = Colors[bucket % Colors.count]
                bucket /= Colors.count
            }
            else
            {
                let mixed = cast #wrap(u32, pixel * 2654435761 + channel * 2246822519)
                code = (mixed & 0x80000000_u32) | ((mixed & 0x7FFFFFFF_u32) % 0x3F800001_u32)
            }
            Slice.storeAt(bytes, start + channel * 4, code)
        }

        if format.hasAlpha()
        {
            Slice.storeAt(bytes, start + 12, Alphas[pixel % Alphas.count])
        }
    }

    return image
}

private func runFloatingGrayscale(image: *Image, factor: f32, device: Gpu.IDevice,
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

private func verifyFloatingGrayscaleResult(input: *const Image, factor: f32, device: Gpu.IDevice,
                                           hardware: maybe *Gpu.VulkanDevice) fail
    where waits
{
    var expected = deref input
    expected.grayscale(factor)
    var actual = deref input
    let storage = actual.pixels.storage()
    try runFloatingGrayscale(ref actual, factor, device, hardware)
    let size = cast(u64, input.bytesPerPixel)
    let source = input.pixels.toSlice()
    let samples = actual.pixels.toSlice()
    let reference = expected.pixels.toSlice()
    if not Slice.equals(samples, reference)
    {
        for sample, index in samples where sample != reference[index]
        {
            let at = (index / size) * size
            let channel = index & ~3_u64
            Swag.require(false, Format.toString("% factor %, pixel %, RGB codes (%, %, %), lane %, CPU %, GPU %",
                                                input.pixelFormat, factor, at / size,
                                                Slice.loadAt!{u32}(source, at), Slice.loadAt!{u32}(source, at + 4),
                                                Slice.loadAt!{u32}(source, at + 8), (index % size) / 4,
                                                Slice.loadAt!{u32}(reference, channel),
                                                Slice.loadAt!{u32}(samples, channel)).toString())
        }
    }

    assertRearrangedImage(ref actual, ref expected)
    Swag.require(actual.pixels.storage() == storage)
    Swag.require(actual.metadata[0].tag == input.metadata[0].tag and actual.metadata[0].signature == input.metadata[0].signature)
    if input.pixelFormat.hasAlpha()
    {
        for i in actual.byteCount / size
        {
            let offset = i * size + 12
            Swag.require(Slice.loadAt!{u32}(samples, offset) == Slice.loadAt!{u32}(source, offset))
        }
    }
}

func verifyFloatingGrayscale(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGBF32, .RGBAF32]
    {
        let narrow = floatingGrayscaleInput(format, 1, 17)
        if not supportsGrayscaleFloat32(device)
        {
            let original = narrow
            var image = original
            let storage = image.pixels.storage()
            requireError(try runFloatingGrayscale(ref image, 0.37, device, hardware), ImageProcessingError)
            assertRearrangedImage(ref image, ref original)
            Swag.require(image.pixels.storage() == storage)
            try verifyFloatingGrayscaleResult(ref original, 0, device, hardware)
            continue
        }

        let input = floatingGrayscaleInput(format)
        for factor in [-0.5_f32, cast #bit(f32, 0x80000000_u32), 0.0, cast #bit(f32, 1_u32),
                       cast #bit(f32, 0x007FFFFF_u32), 0.00001, 0.37, 0.49999997, 0.5, 0.50000006,
                       0.99999994, 1.0, 1.5]
        {
            try verifyFloatingGrayscaleResult(ref input, factor, device, hardware)
        }

        try verifyFloatingGrayscaleResult(ref narrow, 0.37, device, hardware)
        try verifyFloatingGrayscaleResult(ref narrow, 1, device, hardware)
    }
}

func verifyFloatingGrayscaleStorageLimit(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGBF32, .RGBAF32]
    {
        let original = floatingGrayscaleInput(format, 19, 17)
        var image = original
        let storage = image.pixels.storage()
        requireError(try runFloatingGrayscale(ref image, 0.37, device, hardware), Errors.BadParameterError)
        assertRearrangedImage(ref image, ref original)
        Swag.require(image.pixels.storage() == storage)
    }
}
