using Core

private func runPackedAlpha16Conversion(image: *Image, association: AlphaMode, device: Gpu.IDevice,
                                        hardware: maybe *Gpu.VulkanDevice) fail
    where lends image
    where waits
{
    if let adapter = hardware
    {
        Swag.require((try image.convertAlphaTo(association, .Gpu, adapter)) == .Gpu)
    }
    else
    {
        try image.convertAlphaGpu(association, device)
    }
}

private func verifyPackedAlpha16Result(input: *const Image, association: AlphaMode, device: Gpu.IDevice,
                                       hardware: maybe *Gpu.VulkanDevice) fail
    where waits
{
    let expected = input.convertedAlphaTo(association)

    if let adapter = hardware
    {
        let before = deref input
        let result = try input.convertedAlphaTo(association, .Gpu, adapter)
        Swag.require(result.placement == .Gpu)
        assertRearrangedImage(ref result.image, ref expected)
        assertRearrangedImage(input, ref before)
    }

    var actual = deref input
    let storage = actual.pixels.storage()
    try runPackedAlpha16Conversion(ref actual, association, device, hardware)
    let samples   = actual.pixels.toSlice()
    let reference = expected.pixels.toSlice()
    let size      = cast(u64, input.bytesPerPixel)
    let source    = input.pixels.toSlice()
    if not Slice.equals(samples, reference)
    {
        for sample, index in samples where sample != reference[index]
        {
            let at = (index / size) * size
            let alpha = Slice.loadAt!{u16}(source, at + size - 2)
            let channel = index & ~1_u64
            Swag.require(false, Format.toString("% to %, pixel %, alpha %, source code %, CPU %, GPU %",
                                                input.pixelFormat, association, at / size, alpha,
                                                Slice.loadAt!{u16}(source, channel), Slice.loadAt!{u16}(reference, channel),
                                                Slice.loadAt!{u16}(samples, channel)).toString())
        }
    }

    assertRearrangedImage(ref actual, ref expected)
    Swag.require(actual.pixels.storage() == storage)
    Swag.require(actual.metadata[0].tag == input.metadata[0].tag and actual.metadata[0].signature == input.metadata[0].signature)
    for i in actual.byteCount / size
    {
        let at = i * size
        let alpha = Slice.loadAt!{u16}(source, at + size - 2)
        Swag.require(Slice.loadAt!{u16}(samples, at + size - 2) == alpha)
        if alpha == 0
        {
            for color in size / 2 - 1
            {
                Swag.require(Slice.loadAt!{u16}(samples, at + color * 2) == 0)
            }
        }
    }
}

func verifyPackedAlpha16Identity(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let original = packedAlpha16Input(format, 17, 9, association)
            var image = original
            let storage = image.pixels.storage()
            try runPackedAlpha16Conversion(ref image, association, device, hardware)
            assertRearrangedImage(ref image, ref original)
            Swag.require(image.pixels.storage() == storage)

            if let adapter = hardware
            {
                let copy = try image.convertedAlphaTo(association, .Gpu, adapter)
                Swag.require(copy.placement == .Gpu)
                assertRearrangedImage(ref copy.image, ref original)
            }
        }
    }
}

func verifyPackedAlpha16Conversion(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let old = association == .Straight ? AlphaMode.Premultiplied : .Straight
            if not supportsPremultipliedAlpha16Gpu(device)
            {
                let original = packedAlpha16Input(format, 17, 9, old)
                var image = original
                let storage = image.pixels.storage()
                requireError(try runPackedAlpha16Conversion(ref image, association, device, hardware), ImageProcessingError)
                if let adapter = hardware
                {
                    requireError(try image.convertedAlphaTo(association, .Gpu, adapter), ImageProcessingError)
                }
                assertRearrangedImage(ref image, ref original)
                Swag.require(image.pixels.storage() == storage)
                continue
            }

            // Includes the Cartesian edge matrix, all source alpha codes and each
            // stored color code in every lane, with more than one dispatch row.
            let sweep = packedAlpha16Input(format, association: old)
            try verifyPackedAlpha16Result(ref sweep, association, device, hardware)
            let narrow = packedAlpha16Input(format, 1, 17, old)
            try verifyPackedAlpha16Result(ref narrow, association, device, hardware)
        }
    }
}

func verifyPackedAlpha16ConversionStorageLimit(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let old = association == .Straight ? AlphaMode.Premultiplied : .Straight
            // The normalization table fits in 256 KiB and the image resource exceeds it.
            let original = packedAlpha16Input(format, association: old)
            var image = original
            let storage = image.pixels.storage()
            requireError(try runPackedAlpha16Conversion(ref image, association, device, hardware), Errors.BadParameterError)
            if let adapter = hardware
            {
                requireError(try image.convertedAlphaTo(association, .Gpu, adapter), Errors.BadParameterError)
            }
            assertRearrangedImage(ref image, ref original)
            Swag.require(image.pixels.storage() == storage)
        }
    }
}
