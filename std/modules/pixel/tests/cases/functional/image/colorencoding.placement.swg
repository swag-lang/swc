#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in HalfEncodingFormats
    {
        for encoding in [ColorEncoding.Linear, .Srgb]
        {
            var reference = halfEncodingInput(format, encoding)
            var actual    = reference
            reference.convertColorEncoding(encoding)
            expect actual.convertColorEncodingGpu(encoding, device)
            assertRearrangedImage(ref actual, ref reference)
        }
    }
}

#test
{
    let input     = halfEncodingInput(.RGBAF16, .Linear, 17)
    var reference = input
    reference.convertColorEncoding(.Linear)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        var actual = input
        Swag.require(expect actual.convertColorEncoding(.Linear, placement) == .Cpu)
        assertRearrangedImage(ref actual, ref reference)
    }

    var label = input
    label.setColorEncoding(.Unspecified)
    Swag.require(expect label.convertColorEncoding(.Srgb, .Gpu) == .Cpu)
    Swag.require(expect label.convertColorEncoding(.Srgb, .Gpu) == .Cpu)
    assertRearrangedImage(ref label, ref input)

    var invalid: Swag.Error
    discard catch label.convertColorEncoding(.Unspecified, .Gpu) into invalid
    Swag.require(invalid.value() is ImageProcessingError)
    assertRearrangedImage(ref label, ref input)

    for format in [PixelFormat.RGBA8, .GrayF32, .RGBF32, .RGBAF16]
    {
        var actual = Image.create(9, 3, format, alphaMode: format == .RGBAF16 ? .Premultiplied : .Straight)
        actual.clear()
        actual.metadata.add({signature: 31_u32})
        let before = actual
        var error: Swag.Error
        discard catch actual.convertColorEncoding(.Linear, .Gpu) into error
        Swag.require(error.value() is UnsupportedFormatError)
        assertRearrangedImage(ref actual, ref before)
    }
}
