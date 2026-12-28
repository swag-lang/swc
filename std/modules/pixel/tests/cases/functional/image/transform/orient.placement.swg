using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in OrientTestFormats
    {
        for size in [[1, 1], [1, 9], [17, 1], [7, 9], [17, 19]]
        {
            let input = orientInput(format, size[0], size[1])
            Swag.require(Exif.orientationOf(input.metadata.toSlice()) == 6)
            for orientation in 10_u32
            {
                var image = input
                let reference = input.oriented(orientation)
                expect image.orientGpu(orientation, device)
                assertOriented(ref image, ref reference)
            }
        }
    }
}

#test
{
    let input = orientInput(.RGB8, 17, 9)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        var image = input
        let actual = expect image.orient(6, placement)
        Swag.require(actual == .Cpu)
        let reference = input.oriented(6)
        assertOriented(ref image, ref reference)
    }
}
