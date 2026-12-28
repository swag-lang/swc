using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for size in [[1, 1], [7, 9], [17, 19], [129, 17]]
        {
            let input = keyOutTestImage(format, size[0], size[1])
            for pair in keyOutTestPairs()
            {
                var native = input
                native.keyOutGround(pair.ground, pair.foreground)
                var actual = input
                expect actual.keyOutByteGpu(pair.ground, pair.foreground, device)
                assertKeyOutImage(ref actual, ref native)
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // Every red/alpha byte pair participates in this single-channel projection.
    let pair = keyOutTestPairs()[4]
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var input = keyOutTestImage(format, 256, 256)
        let red = format == .RGBA8 ? 0_u64 : 2_u64
        for i in 65536_u64
        {
            input.pixels[i * 4 + red] = cast #wrap(u8, i)
            input.pixels[i * 4 + 3]   = cast(u8, i >> 8)
        }

        var native = input
        native.keyOutGround(pair.ground, pair.foreground)
        var actual = input
        expect actual.keyOutByteGpu(pair.ground, pair.foreground, device)
        assertKeyOutImage(ref actual, ref native)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // With squared length 83, the native reciprocal can put a point exactly
    // at the foreground just below opaque. Integer division alone gives 255.
    let pair = keyOutTestPairs()[1]
    var image = keyOutTestImage(.BGRA8, 1, 1)
    image.fill(pair.foreground)
    var native = image
    native.keyOutGround(pair.ground, pair.foreground)
    Swag.require(native.pixels[3] == 254)
    expect image.keyOutByteGpu(pair.ground, pair.foreground, device)
    assertKeyOutImage(ref image, ref native)
}

#test
{
    let pair = keyOutTestPairs()[0]
    let input = keyOutTestImage(.RGBA8, 17, 19)
    var native = input
    native.keyOutGround(pair.ground, pair.foreground)

    var actual = input
    let placement = expect actual.keyOutGround(pair.ground, pair.foreground, .Auto)
    Swag.require(placement == .Cpu)
    assertKeyOutImage(ref actual, ref native)

    var unsupported = input.convertedAlphaTo(.Premultiplied)
    let before = unsupported
    var error: Swag.Error
    discard catch unsupported.keyOutGround(pair.ground, pair.foreground, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertKeyOutImage(ref unsupported, ref before)
}
