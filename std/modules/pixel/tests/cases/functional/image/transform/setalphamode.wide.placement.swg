#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsPremultipliedAlpha16Gpu(device))
    let start = device.stats()
    expect verifyPackedAlpha16Identity(device)
    Swag.require(device.stats().submissions == start.submissions and device.stats().dispatches == start.dispatches)
    expect verifyPackedAlpha16Conversion(device)
    let converted = device.stats()
    Swag.require(converted.dispatches - start.dispatches == 8)

    Gpu.Diagnostics.setStorageBufferLimit(device, 256 * 1024)
    expect verifyPackedAlpha16ConversionStorageLimit(device)
    Swag.require(device.stats().submissions == converted.submissions and device.stats().dispatches == converted.dispatches)
}

#test
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        for association in [AlphaMode.Straight, .Premultiplied]
        {
            let old = association == .Straight ? AlphaMode.Premultiplied : .Straight
            let original = packedAlpha16Input(format, 17, 9, old)
            let expected = original.convertedAlphaTo(association)
            for placement in [Swag.ComputePlacement.Cpu, .Auto]
            {
                let result = expect original.convertedAlphaTo(association, placement)
                Swag.require(result.placement == .Cpu and original.alphaMode == old)
                assertRearrangedImage(ref result.image, ref expected)
                var image = original
                let storage = image.pixels.storage()
                Swag.require((expect image.convertAlphaTo(association, placement)) == .Cpu)
                assertRearrangedImage(ref image, ref expected)
                Swag.require(image.pixels.storage() == storage)
            }
        }

        var invalid = Image.describe(5, 3, format)
        requireError(try invalid.convertAlphaTo(.Premultiplied, .Gpu), ImageProcessingError)
        Swag.require(invalid.alphaMode == .Straight and invalid.pixels.count == 0)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        let gray = format == .GrayAlpha16
        let words = [65535_u16, 1, 65535, 1]
        let bytes = Slice.asBytes(words[until (gray ? 2 : 4)])
        var image = Image.create(1, 1, format, bytes, .Premultiplied)
        expect image.convertAlphaGpu(.Straight, device)
        let stored = image.pixels.toSlice()
        Swag.require(Slice.loadAt!{u16}(stored, 0) == 65535)
        Swag.require(Slice.loadAt!{u16}(stored, image.byteCount - 2) == 1)
        expect image.convertAlphaGpu(.Premultiplied, device)
        Swag.require(Slice.loadAt!{u16}(image.pixels.toSlice(), 0) == 1)
        Swag.require(Slice.loadAt!{u16}(image.pixels.toSlice(), image.byteCount - 2) == 1)
    }
}
