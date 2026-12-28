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
    var image = Image.describe(17, 9, .RGBA8)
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

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in InvertIntegerFormats
    {
        for size in [[1, 1], [7, 9], [17, 9]]
        {
            for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
            {
                var image = packedInvertTestImage(format, mode, size[0], size[1])
                var reference = image
                reference.invert()
                expect image.invertGpu(device)
                Swag.require(image.pixelFormat == format and image.alphaMode == mode)
                Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // Every grayscale 16-bit code and every 8-bit premultiplied color/alpha pair.
    var gray = Image.create(256, 256, .Gray16)
    for i in 65536_u64
    {
        Slice.storeAt(gray.pixels.toSlice(), i * 2, cast(u16, i))
    }
    var grayReference = gray
    grayReference.invert()
    expect gray.invertGpu(device)
    Swag.require(Slice.equals(gray.pixels.toSlice(), grayReference.pixels.toSlice()))

    for format in [PixelFormat.GrayAlpha8, .RGBA8, .BGRA8]
    {
        var image = Image.create(256, 256, format, alphaMode: .Premultiplied)
        let size = cast(u64, image.bytesPerPixel)
        for i in 65536_u64
        {
            let at = i * size
            let sample = cast #wrap(u8, i)
            let alpha  = cast(u8, i >> 8)
            for channel in size - 1
            {
                image.pixels[at + channel] = sample
            }
            image.pixels[at + size - 1] = alpha
        }
        var reference = image
        reference.invert()
        expect image.invertGpu(device)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        var image = packedInvertTestImage(format, .Premultiplied, 257, 21)
        var reference = image
        reference.invert()
        expect image.invertGpu(device)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
    }
}
