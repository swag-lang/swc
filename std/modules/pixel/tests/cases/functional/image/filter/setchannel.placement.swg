#global private

using Core

#test
{
    let cpu = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(cpu)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorTableInput(format)
        for channel in [Image.ChannelMode.Red, .Green, .Blue, .Alpha, .RGB, .RGBA]
        {
            for source in #typeof(Image.ChannelValueMode)
            {
                var reference = input
                reference.setChannel(channel, source, 37)
                var actual = input
                expect actual.setChannelGpu(channel, source, 37, cpu)
                Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
            }
        }

        var reference = input
        reference.setAlpha(127)
        var explicit = input
        Swag.require((expect explicit.setAlpha(127, .Auto)) == .Cpu)
        Swag.require(Slice.equals(explicit.pixels.toSlice(), reference.pixels.toSlice()))
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedChannelWrites(device)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyFloatChannelWrites(device)
    expect verifyAssociatedAlphaWrites(device)

    var codes = Image.create(17, 965, .RGBAF16)
    let bytes = codes.pixels.toSlice()
    for i in bytes.count / 2
    {
        Slice.storeAt(bytes, i * 2, cast #wrap(u16, i * 7))
    }
    var expected = codes
    expected.setChannel(.Green, .Color, 73)
    expect codes.setChannelGpu(.Green, .Color, 73, device)
    assertExpandedStorage(ref codes, ref expected)

    let input = floatChannelInput(.RGBAF32)
    var actual = input
    var failure: Swag.Error
    let dispatches = device.stats().dispatches
    discard catch actual.setChannelGpu(.RGB, .MeanRGB, 0, device) into failure
    Swag.require(failure.value() is ImageProcessingError and device.stats().dispatches == dispatches)
    assertExpandedStorage(ref actual, ref input)
}
