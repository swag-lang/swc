using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        for size in [[1, 1], [1, 9], [17, 1], [7, 9], [17, 19]]
        {
            let input = rearrangeInput(format, size[0], size[1])
            Swag.require(Exif.orientationOf(input.metadata.toSlice()) == 6)
            for orientation in 10_u32
            {
                var image = input
                let reference = input.oriented(orientation)
                expect image.orientGpu(orientation, device)
                assertRearrangedImage(ref image, ref reference)
            }
        }
    }
}

#test
{
    let input = rearrangeInput(.RGB8, 17, 9)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        var image = input
        let actual = expect image.orient(6, placement)
        Swag.require(actual == .Cpu)
        let reference = input.oriented(6)
        assertRearrangedImage(ref image, ref reference)
    }
}

#test
{
    let input = rearrangeInput(.BGRA8, 17, 9)
    let flipped = input.flipped()
    let mirrored = input.mirrored()
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let copy = expect input.flipped(placement)
        Swag.require(copy.placement == .Cpu)
        assertRearrangedImage(ref copy.image, ref flipped)
        var image = input
        Swag.require((expect image.flip(placement)) == .Cpu)
        assertRearrangedImage(ref image, ref flipped)
        image = input
        Swag.require((expect image.mirror(placement)) == .Cpu)
        assertRearrangedImage(ref image, ref mirrored)
        let mirror = expect input.mirrored(placement)
        Swag.require(mirror.placement == .Cpu)
        assertRearrangedImage(ref mirror.image, ref mirrored)
        for angle in [Image.Rotation.Clockwise90, .HalfTurn, .Clockwise270]
        {
            let reference = input.rotated(angle)
            let turned = expect input.rotated(angle, placement)
            Swag.require(turned.placement == .Cpu)
            assertRearrangedImage(ref turned.image, ref reference)
            image = input
            Swag.require((expect image.rotate(angle, placement)) == .Cpu)
            assertRearrangedImage(ref image, ref reference)
        }
        let oriented = expect input.oriented(6, placement)
        let reference = input.oriented(6)
        Swag.require(oriented.placement == .Cpu)
        assertRearrangedImage(ref oriented.image, ref reference)
    }
}

#test
{
    var image: Image
    var error: Swag.Error
    discard catch image.flip(.Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(not image.isValid())
    discard catch image.rotate(.Clockwise90, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(not image.isValid())
}
