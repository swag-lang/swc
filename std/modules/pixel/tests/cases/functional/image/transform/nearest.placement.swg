using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 17, 9)
        for size in NearestTestExtents
        {
            let map = expect input.nearestPixelMap(size[0], size[1])
            var image = expect input.rearrangedGpu(map, device)
            image.metadata = input.metadata
            let reference = input.resized(size[0], size[1], .Nearest)
            assertRearrangedImage(ref image, ref reference)
        }
    }

    // Only the last coordinates of these thin grids need the wide product path.
    for size in [[65537, 1, 65539, 1], [1, 65537, 1, 65539]]
    {
        let input = rearrangeInput(.RGBA8, size[0], size[1])
        let map = expect input.nearestPixelMap(size[2], size[3])
        var image = expect input.rearrangedGpu(map, device)
        image.metadata = input.metadata
        let reference = input.resized(size[2], size[3], .Nearest)
        assertRearrangedImage(ref image, ref reference)
    }
}

#test
{
    let input = rearrangeInput(.RGB8, 17, 9)
    let reference = input.resized(0, 3, .Nearest)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let result = expect input.resized(0, 3, .Nearest, placement)
        Swag.require(result.placement == .Cpu)
        assertRearrangedImage(ref result.image, ref reference)

        var image = input
        let actual = expect image.resize(0, 3, .Nearest, placement)
        Swag.require(actual == .Cpu)
        assertRearrangedImage(ref image, ref reference)

        var target = Image.create(reference.width, reference.height, reference.pixelFormat)
        let storage = target.pixels.storage()
        let copied = expect input.resizedInto(ref target, 0, 3, .Nearest, placement)
        Swag.require(copied == .Cpu and target.pixels.storage() == storage)
        assertRearrangedImage(ref target, ref reference)
    }
}

#test
{
    let input = rearrangeInput(.RGB8, 17, 9)
    var target = input
    var unsupported: Swag.Error
    discard catch input.resizedInto(ref target, 3, 5, .Area, .Gpu) into unsupported
    Swag.require(unsupported.value() is ImageProcessingError)
    assertRearrangedImage(ref target, ref input)

    var oversized: Swag.Error
    discard catch target.resize(Swag.S32.Max, Swag.S32.Max, .Nearest, .Gpu) into oversized
    Swag.require(oversized.value() is ImageProcessingError)
    assertRearrangedImage(ref target, ref input)
}
