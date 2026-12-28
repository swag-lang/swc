#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8, .GrayAlpha8]
    {
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let gray = format == .GrayAlpha8
            let size = gray ? 257 : 256
            let channels = cast(u64, format.channels())
            var actual = Image.create(size, size, format, alphaMode: association)
            for i in actual.pixels.count / channels
            {
                let offset = i * channels
                let sample = cast(u8, i % 256)
                actual.pixels[offset] = sample
                if not gray
                {
                    actual.pixels[offset + 1] = 255 - sample
                    actual.pixels[offset + 2] = sample ^ 0xA5
                }
                actual.pixels[offset + channels - 1] = cast #wrap(u8, i / 256)
            }
            let newMode: AlphaMode = association == .Premultiplied ? .Straight : .Premultiplied
            let expected = actual.convertedAlphaTo(newMode)
            let address = actual.pixels.storage()
            expect actual.convertAlphaGpu(newMode, device)
            Swag.require(actual.alphaMode == newMode and actual.pixels.storage() == address)
            Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
            let before = device.stats()
            expect actual.convertAlphaGpu(newMode, device)
            Swag.require(device.stats().submissions == before.submissions)
        }
    }
}

#test
{
    let input = rearrangeInput(.BGRA8, 17, 9)
    let converted = expect input.convertedAlphaTo(.Straight, .Auto)
    let expected = input.convertedAlphaTo(.Straight)
    Swag.require(converted.placement == .Cpu and input.alphaMode == .Premultiplied)
    assertRearrangedImage(ref converted.image, ref expected)

    var unsupported = rearrangeInput(.RGBAF16, 7, 9)
    let before = unsupported
    var failure: Swag.Error
    discard catch unsupported.convertAlphaTo(.Straight, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    assertRearrangedImage(ref unsupported, ref before)
}
