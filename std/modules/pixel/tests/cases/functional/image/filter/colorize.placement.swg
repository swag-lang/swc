using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for size in [[1, 1], [7, 9], [17, 19]]
        {
            let input = colorizeTestImage(format, size[0], size[1])
            for args in ColorizeTestParameters
            {
                var native = input
                native.colorize(args.hue, args.saturation, args.strength)
                assertColorizeOracle(ref native, ref input, args.hue, args.saturation, args.strength)

                var actual = input
                expect actual.colorizeByteGpu(args.hue, args.saturation, args.strength, device)
                Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var input = colorizeTestImage(.BGRA8, 256, 256)
    for i in 65536_u64
    {
        input.pixels[4 * i]     = cast #wrap(u8, i)
        input.pixels[4 * i + 1] = cast(u8, i >> 8)
        input.pixels[4 * i + 2] = cast #wrap(u8, 97 * i + 13)
    }

    var reference = input
    reference.colorize(0.13, 0.8, 0.33333334)
    assertColorizeOracle(ref reference, ref input, 0.13, 0.8, 0.33333334)
    var actual = input
    expect actual.colorizeByteGpu(0.13, 0.8, 0.33333334, device)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    {
        for args in ColorizeTestParameters
        {
            let input = colorizeTestImage(format, 17, 19)
            var actual = input
            let placement = expect actual.colorize(args.hue, args.saturation, .Auto, args.strength)
            Swag.require(placement == .Cpu)
            assertColorizeOracle(ref actual, ref input, args.hue, args.saturation, args.strength)
        }
    }

    var image = colorizeTestImage(.RGBA8, 17, 19)
    let input = image
    let nan = cast #bit(f32, 0x7FC00001_u32)
    var error: Swag.Error
    discard catch image.colorize(0.4, 0.3, .Gpu, strength: nan) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(image.pixels.toSlice(), input.pixels.toSlice()))

    var other = colorizeTestImage(.RGB8, 17, 19)
    let before = other
    error = {}
    discard catch other.colorize(0.4, 0.3, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(other.pixels.toSlice(), before.pixels.toSlice()))
}
