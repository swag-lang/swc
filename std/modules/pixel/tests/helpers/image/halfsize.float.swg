#global internal

using Core

func floatingHalfTestImage(format: PixelFormat, width, height: s32, alpha = AlphaMode.Premultiplied)->Image
{
    var image = Image.create(width, height, format, alphaMode: format.hasAlpha() ? alpha : .Straight)
    image.setColorEncoding(.Linear)
    image.metadata.add({tag: "float half", signature: 37})
    let target = image.pixels.toSlice()
    let bytes = format.bitDepth() / 8
    var pattern = 0x13BC97E1_u32
    for sample in image.byteCount / bytes
    {
        pattern = (pattern * #wrap 1664525) + #wrap 1013904223
        let coverage = alpha == .Straight and format.hasAlpha() and sample % 4 == 3
        if bytes == 2
        {
            // Vary the sign, exponent and mantissa while keeping every input finite.
            let bits = coverage ? (pattern >> 16) % 0x3C01 : pattern & 0xFBFF
            Slice.storeAt(target, sample * bytes, cast(u16, bits))
        }
        else
        {
            let bits = coverage ? pattern % 0x3F800001 : pattern & 0xFE7FFFFF
            Slice.storeAt(target, sample * bytes, bits)
        }
    }
    return image
}

func assertFloatHalf(reference, actual: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.alphaMode == reference.alphaMode)
    Swag.require(actual.colorEncoding == reference.colorEncoding and actual.isValid())
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}

func verifyFloatHalfDevice(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in [PixelFormat.RGBF16, .RGBAF16, .RGBF32, .RGBAF32]
    {
        for mode in [AlphaMode.Straight, .Premultiplied]
        {
            if mode == .Premultiplied and not format.hasAlpha()
            {
                continue
            }
            for size in [[2, 2], [3, 5], [2, 37], [31, 2], [19, 11], [129, 25], [387, 25]]
            {
                var input = floatingHalfTestImage(format, size[0], size[1], mode)
                let reference = input.halved()
                if let adapter = hardware
                {
                    let copied = try input.halved(.Gpu, adapter)
                    Swag.require(copied.placement == .Gpu and copied.image.metadata[0].signature == 37)
                    assertFloatHalf(ref reference, ref copied.image)
                    let placement = try input.halve(.Gpu, adapter)
                    Swag.require(placement == .Gpu and input.metadata[0].signature == 37)
                    assertFloatHalf(ref reference, ref input)
                }
                else
                {
                    let result = try input.halveOnDevice(device)
                    assertFloatHalf(ref reference, ref result)
                }
            }
        }
    }

    var half = Image.create(2, 2, .RGBAF16, alphaMode: .Premultiplied)
    let halfValues: [16] u16 = [0x3C00, 0x3C01, 1, 0x8000, 0x3C00, 0x3C01, 1, 0x8000,
                               0x3C01, 0x3C02, 0, 0x8000, 0x3C01, 0x3C02, 0, 0x8000]
    Slice.copy(half.pixels.toSlice(), Slice.asBytes(halfValues))
    let small = try half.halveOnDevice(device)
    let halfReference = half.halved()
    assertFloatHalf(ref halfReference, ref small)
    let halfExpected: [4] u16 = [0x3C00, 0x3C02, 0, 0x8000]
    Swag.require(Slice.equals(small.pixels.toSlice(), Slice.asBytes(halfExpected)))

    var floating = Image.create(2, 2, .RGBAF32, alphaMode: .Premultiplied)
    let floatValues: [16] u32 = [0x4B800000, 1, 0x80000000, 0x7E7FFFFF, 0x3F800000, 1, 0x80000000, 0x7E7FFFFF,
                                0xCB800000, 1, 0x80000000, 0x7E7FFFFF, 0x3F800000, 1, 0x80000000, 0x7E7FFFFF]
    Slice.copy(floating.pixels.toSlice(), Slice.asBytes(floatValues))
    let full = try floating.halveOnDevice(device)
    let fullReference = floating.halved()
    assertFloatHalf(ref fullReference, ref full)
    let floatExpected: [4] u32 = [0x3E800000, 1, 0x80000000, 0x7E7FFFFF]
    Swag.require(Slice.equals(full.pixels.toSlice(), Slice.asBytes(floatExpected)))

    var transparent = Image.create(2, 2, .RGBAF32, alphaMode: .Straight)
    let hiddenColor: [16] u32 = [0x3F800001, 0x80000000, 0xBF800000, 0x80000000, 0x80000001, 1, 0xBF800000, 0x80000000,
                                0x3F800000, 0, 0xBF000000, 0x80000000, 0x3F800000, 0, 0x80000000, 0x80000000]
    Slice.copy(transparent.pixels.toSlice(), Slice.asBytes(hiddenColor))
    let black = try transparent.halveOnDevice(device)
    let blackReference = transparent.halved()
    assertFloatHalf(ref blackReference, ref black)
    let blackExpected: [4] u32 = [0, 0, 0, 0x80000000]
    Swag.require(Slice.equals(black.pixels.toSlice(), Slice.asBytes(blackExpected)))

    for pixel in 3_u64
    {
        Slice.storeAt(transparent.pixels.toSlice(), 16 * pixel + 12, 1_u32)
    }
    let tiny = try transparent.halveOnDevice(device)
    let tinyReference = transparent.halved()
    assertFloatHalf(ref tinyReference, ref tiny)
    Swag.require(Slice.loadAt!{u32}(tiny.pixels.toSlice(), 12) == 1)

    let subnormalColor: [4] u32 = [1, 0x80000002, 0x00800000, 0x3F400000]
    for pixel in 4_u64
    {
        Slice.copy(transparent.pixels.toSlice()[16 * pixel to][until 16], Slice.asBytes(subnormalColor))
    }
    let subnormal = try transparent.halveOnDevice(device)
    let subnormalReference = transparent.halved()
    assertFloatHalf(ref subnormalReference, ref subnormal)
    let subnormalExpected: [4] u32 = [1, 0x80000003, 0x00800000, 0x3F400000]
    Swag.require(Slice.equals(subnormal.pixels.toSlice(), Slice.asBytes(subnormalExpected)))
}

func verifyFloatHalfDomain(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    var input = floatingHalfTestImage(.RGBF32, 3, 3)
    let pixels = input.pixels.toSlice()
    // The last stored column and row are dropped. Values there never enter the kernel.
    Slice.storeAt(pixels, 24, 0x7FC00001_u32)
    Slice.storeAt(pixels, 72, 0xFF800000_u32)
    let cropped = try input.halveOnDevice(device)
    let native = input.halved()
    assertFloatHalf(ref native, ref cropped)

    var half = floatingHalfTestImage(.RGBF16, 5, 5)
    for bits in [0x7C00_u16, 0xFE00]
    {
        Slice.storeAt(half.pixels.toSlice(), 4, bits)
        requireError(try half.halveOnDevice(device), ImageProcessingError)
    }

    var straight = floatingHalfTestImage(.RGBAF32, 5, 5, .Straight)
    for bits in [0x3F800001_u32, 0x80000001]
    {
        Slice.storeAt(straight.pixels.toSlice(), 12, bits)
        requireError(try straight.halveOnDevice(device), ImageProcessingError)
    }

    for bits in [0x7F800000_u32, 0xFFC00001, 0x7E800000, 0xFE800000]
    {
        Slice.storeAt(pixels, 44, bits)
        requireError(try input.halveOnDevice(device), ImageProcessingError)
        if let adapter = hardware
        {
            var mutable = input
            requireError(try mutable.halve(.Gpu, adapter), ImageProcessingError)
            Swag.require(mutable.width == input.width and mutable.height == input.height and
                         mutable.metadata[0].signature == 37 and mutable.colorEncoding == input.colorEncoding)
            Swag.require(Slice.equals(mutable.pixels.toSlice(), input.pixels.toSlice()))
        }
    }
}
