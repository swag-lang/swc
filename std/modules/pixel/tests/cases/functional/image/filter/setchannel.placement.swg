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
