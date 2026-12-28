using Core, Swag

private func inversionInput(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    for i in image.pixels.count
    {
        image.pixels[i] = cast #wrap(u8, 151 * i + 37)
    }
    return image
}

#test
{
    for format in [PixelFormat.RGBA8, .BGRA8, .RGB8, .Gray8]
    {
        let input = inversionInput(format, 17, 9)
        var reference = input
        reference.invert()
        for placement in [ComputePlacement.Auto, .Cpu]
        {
            var image = input
            let actual = expect image.invert(placement)
            Swag.require(actual == .Cpu)
            Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }
}

#test
{
    var image = inversionInput(.RGB8, 17, 9)
    let before = image
    var error: Swag.Error
    discard catch image.invert(.Gpu) into error
    Swag.require(not error.isEmpty())
    Swag.require(Slice.equals(image.pixels.toSlice(), before.pixels.toSlice()))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for size in [[1, 1], [7, 9], [8, 8], [17, 9]]
        {
            var image = inversionInput(format, size[0], size[1])
            var reference = image
            reference.invert()
            expect image.invertGpu(device)
            Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }
}
