#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var image = Image.create(17, 9, format)
        for i in image.pixels.count
        {
            image.pixels[i] = cast #wrap(u8, 151 * i + 37)
        }

        image.setColorEncoding(.Srgb)
        image.metadata.add({signature: 13_u32})
        var reference = image
        reference.invert()
        let actual = expect image.invert(.Gpu, device)
        Swag.require(actual == .Gpu)
        Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
        Swag.require(image.pixelFormat == format)
        Swag.require(image.colorEncoding == .Srgb)
        Swag.require(image.metadata.count == 1 and image.metadata[0].signature == 13)
    }
    Swag.require(device.stats().validationMessages == 0)
}
