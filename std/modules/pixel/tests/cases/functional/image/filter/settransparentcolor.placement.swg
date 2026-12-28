using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let replacement = Color.fromArgb(19, 231, 7, 149)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for mode in [AlphaMode.Straight, .Premultiplied]
        {
            for size in [[1, 1], [1, 4], [7, 9], [17, 19]]
            {
                let input = transparentColorTestImage(format, mode, size[0], size[1])
                var reference = input
                reference.setTransparentColor(replacement)

                var actual = input
                let address = actual.pixels.storage()
                expect actual.setTransparentColorGpu(replacement, device)
                Swag.require(actual.alphaMode == .Straight and actual.pixels.storage() == address)
                assertRearrangedImage(ref actual, ref reference)
                for pixel in actual.byteCount / 4
                {
                    Swag.require(actual.pixels[pixel * 4 + 3] == input.pixels[pixel * 4 + 3])
                }
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let replacement = Color.fromArgb(17, 11, 37, 199)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var input = transparentColorTestImage(format, .Premultiplied, 256, 256)
        for i in 65536_u64
        {
            let at = 4 * i
            let sample = cast #wrap(u8, i)
            input.pixels[at]     = sample
            input.pixels[at + 1] = 255 - sample
            input.pixels[at + 2] = sample ^ 0xA5
            input.pixels[at + 3] = cast(u8, i >> 8)
        }

        var expected = input
        expected.setTransparentColor(replacement)
        var actual = input
        expect actual.setTransparentColorGpu(replacement, device)
        Swag.require(actual.alphaMode == .Straight)
        assertRearrangedImage(ref actual, ref expected)
    }
}

#test
{
    let replacement = Color.fromArgb(19, 231, 7, 149)
    let input = transparentColorTestImage(.BGRA8, .Premultiplied, 17, 19)
    var reference = input
    reference.setTransparentColor(replacement)

    var actual = input
    let placement = expect actual.setTransparentColor(replacement, .Auto)
    Swag.require(placement == .Cpu and actual.alphaMode == .Straight)
    assertRearrangedImage(ref actual, ref reference)

    var unsupported = rearrangeInput(.RGBA16, 7, 9)
    let before = unsupported
    var error: Swag.Error
    discard catch unsupported.setTransparentColor(replacement, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref unsupported, ref before)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedTransparentColor(device)
}
