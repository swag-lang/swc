#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedAdjustments(device)
}

#test
{
    var image = Image.create(13, 7, .GrayAlpha16, alphaMode: .Premultiplied)
    var fill = Color.fromRgb(9, 51, 105)
    fill.a = 121
    image.fill(fill)
    var cpu = image
    cpu.gamma(2.2)
    var automatic = image
    Swag.require(expect automatic.gamma(2.2, .Auto) == .Cpu)
    Swag.require(Slice.equals(automatic.pixels.toSlice(), cpu.pixels.toSlice()))

    let before = image
    var error: Swag.Error
    discard catch image.gamma(2.2, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(image.pixels.toSlice(), before.pixels.toSlice()))
}
