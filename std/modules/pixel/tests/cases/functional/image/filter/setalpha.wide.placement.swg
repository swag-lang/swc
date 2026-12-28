#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsPremultipliedAlpha16Gpu(device))
    expect verifyPremultipliedAlpha16(device)

    let before = device.stats()
    Gpu.Diagnostics.setStorageBufferLimit(device, 256 * 1024)
    expect verifyPremultipliedAlpha16StorageLimit(device)
    Swag.require(device.stats().submissions == before.submissions and device.stats().dispatches == before.dispatches)
}

#test
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        let input = premultipliedAlpha16Input(format, 17, 7)
        for value in [0_u8, 73, 255]
        {
            var expected = input
            expected.setAlpha(value)
            for placement in [Swag.ComputePlacement.Cpu, .Auto]
            {
                var image = input
                let storage = image.pixels.storage()
                Swag.require((expect image.setAlpha(value, placement)) == .Cpu)
                assertRearrangedImage(ref image, ref expected)
                Swag.require(image.pixels.storage() == storage)

                image = input
                let channelStorage = image.pixels.storage()
                Swag.require((expect image.setChannel(.Alpha, .Color, value, placement)) == .Cpu)
                assertRearrangedImage(ref image, ref expected)
                Swag.require(image.pixels.storage() == channelStorage)
            }
        }

        var rejected = input
        let storage = rejected.pixels.storage()
        requireError(try rejected.setChannel(.Alpha, .Alpha, 73, .Gpu), ImageProcessingError)
        requireError(try rejected.setChannel(.RGBA, .Color, 73, .Gpu), ImageProcessingError)
        assertRearrangedImage(ref rejected, ref input)
        Swag.require(rejected.pixels.storage() == storage)
    }

    let input = premultipliedAlpha16Input(.RGBAF16, 7, 3)
    var rejected = input
    requireError(try rejected.setAlpha(73, .Gpu), ImageProcessingError)
    assertRearrangedImage(ref rejected, ref input)
}

#test
{
    for format in [PixelFormat.GrayAlpha16, .RGBA16]
    {
        let gray = format == .GrayAlpha16
        let words = [65535_u16, 1, 65535, 1]
        let bytes = Slice.asBytes(words[until (gray ? 2 : 4)])
        var image = Image.create(1, 1, format, bytes, .Premultiplied)
        image.setAlpha(1)
        let stored = image.pixels.toSlice()
        Swag.require(Slice.loadAt!{u16}(stored, 0) == 65535)
        Swag.require(Slice.loadAt!{u16}(stored, image.byteCount - 2) == 257)
        image.setAlpha(0)
        for value in image.pixels.toSlice()
        {
            Swag.require(value == 0)
        }
    }
}
