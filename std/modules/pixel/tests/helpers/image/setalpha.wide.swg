using Core

func packedAlpha16Input(format: PixelFormat, width: s32 = 257, height: s32 = 257, association = AlphaMode.Premultiplied)->Image
{
    var image = Image.create(width, height, format, alphaMode: association)
    image.setColorEncoding(format.isFloat() ? .Linear : .Srgb)
    image.metadata.add({tag: "wide alpha input", value: "kept", signature: 97})
    let data = image.pixels.toSlice()
    let gray = format == .GrayAlpha16
    let size = cast(u64, image.bytesPerPixel)
    const EdgeCodes = [0_u16, 1, 2, 255, 256, 257, 32767, 32768, 65278, 65534, 65535]
    const Edges = EdgeCodes.count * EdgeCodes.count
    for i in image.byteCount / size
    {
        var alpha, first: u16
        if i < Edges
        {
            alpha = EdgeCodes[i / EdgeCodes.count]
            first = EdgeCodes[i % EdgeCodes.count]
        }
        else
        {
            let code = (i - Edges) & 65535
            alpha = cast(u16, code)
            first = cast(u16, (code * 40503 + 1367) & 65535)
        }

        let at = i * size
        Slice.storeAt(data, at, first)
        if not gray
        {
            let code = cast(u32, first)
            Slice.storeAt(data, at + 2, cast #wrap(u16, 3 * code + 193))
            Slice.storeAt(data, at + 4, cast #wrap(u16, 23 * code + 20377))
        }
        Slice.storeAt(data, at + size - 2, alpha)
    }

    return image
}

private func runPremultipliedAlpha16(image: *Image, value: u8, device: Gpu.IDevice,
                                     hardware: maybe *Gpu.VulkanDevice, channel: bool) fail
    where lends image
    where waits
{
    if let adapter = hardware
    {
        if channel
        {
            Swag.require((try image.setChannel(.Alpha, .Color, value, .Gpu, adapter)) == .Gpu)
        }
        else
        {
            Swag.require((try image.setAlpha(value, .Gpu, adapter)) == .Gpu)
        }
    }
    else
    {
        try image.setChannelGpu(.Alpha, .Color, value, device)
    }
}

private func verifyPremultipliedAlpha16Result(input: *const Image, value: u8, device: Gpu.IDevice,
                                               hardware: maybe *Gpu.VulkanDevice, channel: bool) fail
    where waits
{
    var expected = deref input
    expected.setAlpha(value)
    var nativeChannel = deref input
    nativeChannel.setChannel(.Alpha, .Color, value)
    assertRearrangedImage(ref nativeChannel, ref expected)

    var result = deref input
    let storage = result.pixels.storage()
    try runPremultipliedAlpha16(ref result, value, device, hardware, channel)
    let size = cast(u64, result.bytesPerPixel)
    let samples = result.pixels.toSlice()
    let reference = expected.pixels.toSlice()
    let original = input.pixels.toSlice()
    if not Slice.equals(samples, reference)
    {
        for sample, index in samples where sample != reference[index]
        {
            let start = (index / size) * size
            let alpha = Slice.loadAt!{u16}(original, start + size - 2)
            let offset = index & ~1_u64
            Swag.require(false, Format.toString("% value %, pixel %, old alpha %, input %, CPU %, GPU %",
                                                input.pixelFormat, value, start / size, alpha,
                                                Slice.loadAt!{u16}(original, offset), Slice.loadAt!{u16}(reference, offset),
                                                Slice.loadAt!{u16}(samples, offset)).toString())
        }
    }
    assertRearrangedImage(ref result, ref expected)
    Swag.require(result.pixels.storage() == storage)
    for i in result.byteCount / size
    {
        let start = i * size
        let actualAlpha = Slice.loadAt!{u16}(samples, start + size - 2)
        Swag.require(actualAlpha == cast(u16, value) * 257)
        let oldAlpha = Slice.loadAt!{u16}(original, start + size - 2)
        if oldAlpha == 0 or value == 0
        {
            for color in size / 2 - 1
            {
                Swag.require(Slice.loadAt!{u16}(samples, start + color * 2) == 0)
            }
        }
    }
}

func verifyPremultipliedAlpha16(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        let small = packedAlpha16Input(format, 17, 9)
        if not supportsPremultipliedAlpha16Gpu(device)
        {
            var image = small
            let storage = image.pixels.storage()
            for channel in [false, true]
            {
                requireError(try runPremultipliedAlpha16(ref image, 73, device, hardware, channel), ImageProcessingError)
            }
            assertRearrangedImage(ref image, ref small)
            Swag.require(image.pixels.storage() == storage)
            continue
        }

        // Every possible input alpha and every possible code in each stored color.
        // The small image separately crosses the edge codes for alpha and color.
        let sweep = packedAlpha16Input(format)
        for value in [0_u8, 1, 2, 37, 73, 127, 128, 200, 254, 255]
        {
            try verifyPremultipliedAlpha16Result(ref sweep, value, device, hardware, value % 2 == 0)
        }

        for value in 256_u32
        {
            try verifyPremultipliedAlpha16Result(ref small, cast(u8, value), device, hardware, value % 2 != 0)
        }
    }
}

func verifyPremultipliedAlpha16StorageLimit(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        // With a 256 KiB storage limit the table fits and the image output fails.
        let input = packedAlpha16Input(format)
        var image = input
        let storage = image.pixels.storage()
        requireError(try runPremultipliedAlpha16(ref image, 73, device, hardware, false), Errors.BadParameterError)
        assertRearrangedImage(ref image, ref input)
        Swag.require(image.pixels.storage() == storage)
    }
}
