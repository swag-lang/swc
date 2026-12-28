#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let target = Color.fromArgb(7_u8, 12_u8, 178_u8, 229_u8)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorTableInput(format)
        for blend in [0_f32, 0.001, 0.35, 0.5, 0.999, 1]
        {
            var actual = input
            var reference = input
            reference.fade(target, blend)
            expect actual.fadeGpu(target, blend, device)
            Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
            for i in actual.pixels.count / 4
            {
                let offset = i * 4
                let blueFirst = format == .BGRA8
                let channels = blueFirst ? [target.b, target.g, target.r] : [target.r, target.g, target.b]
                for channel in 3
                {
                    let source = cast(f32, input.pixels[offset + channel])
                    let expected = cast(u8, Math.lerp(source, cast(f32, channels[channel]), blend))
                    Swag.require(actual.pixels[offset + channel] == expected)
                }
                Swag.require(actual.pixels[offset + 3] == input.pixels[offset + 3])
            }
        }
    }
}

#test
{
    let target = Color.fromArgb(7_u8, 12_u8, 178_u8, 229_u8)
    let input = Image.create(2, 1, .RGBA8, [15_u8, 61, 49, 95, 10, 0, 74, 144], alphaMode: .Premultiplied)
    var unsupported = Image.create(2, 1, .RGBA16, alphaMode: .Premultiplied)
    unsupported.fill(target)
    let unsupportedBefore = unsupported
    var failure: Swag.Error
    discard catch unsupported.fade(target, 0.5, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    assertExpandedStorage(ref unsupported, ref unsupportedBefore)

    var image = input
    Swag.require((expect image.fade(target, 0.5, .Auto)) == .Cpu)
    var reference = input
    reference.fade(target, 0.5)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))

    image = colorTableInput(.RGBA8)
    let before = image
    discard catch image.fade(target, 2, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    Swag.require(Slice.equals(image.pixels.toSlice(), before.pixels.toSlice()))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedFade(device)
}
