using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for dstFormat in [PixelFormat.RGBA8, .BGRA8]
    {
        for srcFormat in [PixelFormat.RGBA8, .BGRA8]
        {
            let base = byteMixTestImage(dstFormat, 17, 9, 0x7AC12D01)
            let overlay = byteMixTestImage(srcFormat, 7, 5, 0x190E47B)
            for position in ByteMixPositions
            {
                for mode in [Image.MixMode.Copy, .SourceOver]
                {
                    let reference = base.mixed(overlay, position.x, position.y, mode)
                    let actual = expect base.mixedByteGpu(ref overlay, position.x, position.y, mode, device)
                    assertByteMixImage(ref actual, ref reference, ref base, ref overlay, position.x, position.y, mode)
                }
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // Every ordered pair of alpha bytes, with distinct source and destination colors.
    var base = byteMixTestImage(.BGRA8, 256, 256, 0x7AC12D01)
    var overlay = byteMixTestImage(.RGBA8, 256, 256, 0x190E47B)
    for i in 65536_u64
    {
        base.pixels[4 * i + 3] = cast(u8, i >> 8)
        overlay.pixels[4 * i + 3] = cast #wrap(u8, i)
    }

    let reference = base.mixed(overlay, 0, 0, .SourceOver)
    let actual = expect base.mixedByteGpu(ref overlay, 0, 0, .SourceOver, device)
    assertByteMixImage(ref actual, ref reference, ref base, ref overlay, 0, 0, .SourceOver)
    Swag.require(Slice.loadAt!{u32}(actual.pixels.toSlice(), 0) == 0)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let base = byteMixTestImage(.RGBA8, 19, 17, 0x7AC12D01)
    let before = base

    for mode in [Image.MixMode.Copy, .SourceOver]
    {
        let reference = base.mixed(base, -2, 1, mode)
        let actual = expect base.mixedByteGpu(ref base, -2, 1, mode, device)
        assertByteMixImage(ref actual, ref reference, ref before, ref before, -2, 1, mode)
    }
    Swag.require(Slice.equals(base.pixels.toSlice(), before.pixels.toSlice()))
}

#test
{
    let base = byteMixTestImage(.RGBA8, 17, 9, 0x7AC12D01)
    let other = byteMixTestImage(.BGRA8, 7, 5, 0x190E47B)
    let overlay = other.convertedAlphaTo(.Premultiplied)
    var actual = base

    var error: Swag.Error
    discard catch actual.mix(overlay, -2, 1, .SourceOver, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(actual.pixels.toSlice(), base.pixels.toSlice()))
    Swag.require(actual.metadata[0].signature == 0x7AC12D01)

    let reference = base.mixed(overlay, -2, 1, .SourceOver)
    let copied = expect base.mixed(overlay, -2, 1, .SourceOver, .Auto)
    Swag.require(copied.placement == .Cpu and copied.image.metadata[0].signature == 0x7AC12D01)
    Swag.require(Slice.equals(copied.image.pixels.toSlice(), reference.pixels.toSlice()))
    let placement = expect actual.mix(overlay, -2, 1, .SourceOver, .Cpu)
    Swag.require(placement == .Cpu and actual.metadata[0].signature == 0x7AC12D01)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedMixCopy(device)
}
