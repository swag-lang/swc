#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyHdrPackedColor(device)
}

#test
{
    let converter = expect HdrColor.create(.Hlg, expect ColorPrimaries.fromCicp(9))
    let input = hdrPackedFixture(.RGB16)
    var native = input
    converter.convert(ref native)
    var auto = input
    let used = expect converter.convert(ref auto, .Auto)
    Swag.require(used == .Cpu and Slice.equals(auto.pixels.toSlice(), native.pixels.toSlice()))

    var image = input
    var error: Swag.Error
    discard catch converter.convert(ref image, .Gpu) into error
    Swag.require(error.value() is UnsupportedFormatError and image.metadata[0].signature == 93)
    Swag.require(image.pixelFormat == input.pixelFormat and Slice.equals(image.pixels.toSlice(), input.pixels.toSlice()))
}
