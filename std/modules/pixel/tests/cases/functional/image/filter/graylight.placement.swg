#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorTableInput(format)
        for level in [-1.4_f32, -0.5, -0.004, 0, 0.004, 0.5, 1.4]
        {
            var actual = input
            var reference = input
            reference.lightness(level)
            expect actual.lightnessGpu(level, device)
            Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
        }

        var actual = input
        var reference = input
        reference.grayscale()
        for pixel in input.pixels.count / 4
        {
            let at = pixel * 4
            let red = cast(u32, input.pixels[at + (format == .RGBA8 ? 0_u64 : 2_u64)])
            let green = cast(u32, input.pixels[at + 1])
            let blue  = cast(u32, input.pixels[at + (format == .RGBA8 ? 2_u64 : 0_u64)])
            let gray  = cast(u8, (54 * red + 183 * green + 19 * blue) >> 8)
            Swag.require(reference.pixels[at] == gray and reference.pixels[at + 1] == gray and reference.pixels[at + 2] == gray)
            Swag.require(reference.pixels[at + 3] == input.pixels[at + 3])
        }

        expect actual.grayscaleGpu(device)
        for sample, index in actual.pixels.toSlice()
        {
            if sample != reference.pixels[index]
            {
                let message = Format.toString("% at byte %, input %, CPU %, device %", format, index, input.pixels[index], reference.pixels[index], sample)
                Swag.require(false, message.toString())
            }
        }

        for blend in [0_f32, 0.002, 0.37, 0.5, 0.998]
        {
            actual = input
            reference = input
            reference.grayscale(blend)
            expect actual.grayscaleGpu(device, blend)
            Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }
}

#test
{
    let input = Image.create(2, 1, .RGB8, [15_u8, 201, 49, 255, 0, 144])
    var unsupported = Image.create(2, 1, .GrayAlphaF16, alphaMode: .Premultiplied)
    Slice.fill(unsupported.pixels.toSlice(), 51_u8)
    let original = unsupported
    requireError(try unsupported.grayscale(0.5, .Gpu), ImageProcessingError)
    Swag.require(Slice.equals(unsupported.pixels.toSlice(), original.pixels.toSlice()))

    var image = input
    Swag.require((expect image.grayscale(0.5, .Auto)) == .Cpu)
    var reference = input
    reference.grayscale(0.5)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedGrayscaleGpu(device)
}
