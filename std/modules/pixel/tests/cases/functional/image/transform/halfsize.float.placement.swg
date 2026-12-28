using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsHalfFloatDevice(device))
    expect verifyFloatHalfDevice(device)
    expect verifyFloatHalfDomain(device)
}

#test
{
    let input = floatingHalfTestImage(.RGBAF32, 7, 5)
    let native = input.halved()
    let automatic = expect input.halved(.Auto)
    Swag.require(automatic.placement == .Cpu and automatic.image.metadata[0].signature == 37)
    assertFloatHalf(ref native, ref automatic.image)
    var mutable = input
    let placement = expect mutable.halve(.Cpu)
    Swag.require(placement == .Cpu and mutable.metadata[0].signature == 37)
    assertFloatHalf(ref native, ref mutable)

    var gray = floatingHalfTestImage(.GrayAlphaF16, 5, 3, .Straight)
    let grayNative = gray.halved()
    Swag.require((expect gray.halve(.Auto)) == .Cpu)
    Swag.require(Slice.equals(grayNative.pixels.toSlice(), gray.pixels.toSlice()))

    let tooThin = Image.create(1, 3, .GrayF32)
    requireError(try tooThin.halved(.Gpu), ImageProcessingError)
}
