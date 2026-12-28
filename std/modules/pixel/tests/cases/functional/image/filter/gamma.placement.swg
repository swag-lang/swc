using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorTableInput(format)
        for level in GammaTestLevels
        {
            var image = input
            var reference = input
            reference.gamma(level)
            expect image.gammaGpu(level, device)
            Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }
}

#test
{
    let input = colorTableInput(.RGBA8)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        var image = input
        let actual = expect image.gamma(2.2_f32, placement)
        Swag.require(actual == .Cpu)
        var reference = input
        reference.gamma(2.2_f32)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
    }
}
