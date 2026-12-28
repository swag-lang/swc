using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = colorTableInput(format)
        for level in ContrastTestFactors
        {
            var image = input
            var reference = input
            reference.contrast(level)
            expect image.contrastGpu(level, device)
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
        let actual = expect image.contrast(0.5_f32, placement)
        Swag.require(actual == .Cpu)
        var reference = input
        reference.contrast(0.5_f32)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
    }
}
