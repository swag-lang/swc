using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in InvertFloatFormats
    {
        for size in [[1, 1], [1, 2], [7, 9], [17, 9]]
        {
            for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
            {
                let input = floatingInvertTestImage(format, mode, size[0], size[1])
                var reference = input
                reference.invert()
                var image = input
                expect image.invertGpu(device)
                assertFloatInversionsMatch(ref image, ref reference, ref input)
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // All nonnegative binary16 codes through one plus adjacent premultiplied
    // values, half-scale values and exact cancellation at every alpha.
    const BitCount = 0x3C01_u32
    var straight = Image.create(BitCount, 1, .GrayF16)
    var associated = Image.create(BitCount, 3, .GrayAlphaF16, alphaMode: .Premultiplied)
    for alphaBits in BitCount
    {
        let alpha = cast(u16, alphaBits)
        Slice.storeAt(straight.pixels.toSlice(), alphaBits * 2, alpha)
        let below = alpha == 0 ? 0_u16 : alpha - 1
        let half = floatToHalf(halfToFloat(alpha) * 0.5)
        for value, row in [below, half, alpha]
        {
            let at = (row * BitCount + alphaBits) * 4
            Slice.storeAt(associated.pixels.toSlice(), at, value)
            Slice.storeAt(associated.pixels.toSlice(), at + 2, alpha)
        }
    }

    for input in [straight, associated]
    {
        var reference = deref input
        reference.invert()
        var image = deref input
        expect image.invertGpu(device)
        assertFloatInversionsMatch(ref image, ref reference, input)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for sample in [0xBC00_u16, 0x3C01, 0x7C00, 0x7E00]
    {
        // Put the invalid value in the final, partly populated storage word.
        var image = Image.create(9, 1, .GrayF16)
        Slice.fill(image.pixels.toSlice(), 0_u8)
        Slice.storeAt(image.pixels.toSlice(), 16, sample)
        let input = image
        var error: Swag.Error
        discard catch image.invertGpu(device) into error
        Swag.require(error.value() is ImageProcessingError)
        Swag.require(Slice.equals(image.pixels.toSlice(), input.pixels.toSlice()))
    }

    var image = Image.create(3, 5, .RGBAF32, alphaMode: .Premultiplied)
    Slice.fill(image.pixels.toSlice(), 0_u8)
    Slice.storeAt(image.pixels.toSlice(), 16, 0.5_f32)
    Slice.storeAt(image.pixels.toSlice(), 28, 0.25_f32)
    let input = image
    var error: Swag.Error
    discard catch image.invertGpu(device) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(image.pixels.toSlice(), input.pixels.toSlice()))

    var reference = image
    reference.invert()
    Swag.require(expect image.invert(.Auto) == .Cpu)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
}
