using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 17, 9)
        for rect in CropTestRegions
        {
            let map = expect input.cropPixelMap(rect.x, rect.y, rect.width, rect.height)
            var image = expect input.rearrangedGpu(map, device)
            image.metadata = input.metadata
            let reference = input.cropped(rect.x, rect.y, rect.width, rect.height)
            assertRearrangedImage(ref image, ref reference)
        }
    }

    // The destination is wider than one row of the compute word grid.
    let large = rearrangeInput(.RGBA8, 4111, 3)
    let map = expect large.cropPixelMap(3, 1, 4102, 1)
    var image = expect large.rearrangedGpu(map, device)
    image.metadata = large.metadata
    let reference = large.cropped(3, 1, 4102, 1)
    assertRearrangedImage(ref image, ref reference)
}

#test
{
    let input = rearrangeInput(.RGB8, 17, 9)
    let rectangle = Math.Rectangle{2, -3, 11, 5}
    let reference = input.cropped(rectangle)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let output = expect input.cropped(rectangle, placement)
        Swag.require(output.placement == .Cpu)
        assertRearrangedImage(ref output.image, ref reference)

        var image = input
        let actual = expect image.crop(rectangle, placement)
        Swag.require(actual == .Cpu)
        assertRearrangedImage(ref image, ref reference)
    }

    var image = input
    var failure: Swag.Error
    discard catch image.crop(0, 0, 0, 2, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    assertRearrangedImage(ref image, ref input)
}
