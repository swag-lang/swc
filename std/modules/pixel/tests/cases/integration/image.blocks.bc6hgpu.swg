#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let software = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(software)
    let hardware = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(hardware)
    var reference, encoder: GpuTextureEncoder
    expect reference.open(software)
    defer reference.close()
    expect encoder.open(hardware)
    defer encoder.close()

    for size in [[1, 1], [4, 4], [7, 5], [37, 30]]
    {
        var image = Image.create(size[0], size[1], .RGBAF16)
        for y in cast(u64, size[1])
        {
            for x in cast(u64, size[0])
            {
                let offset = y * cast(u64, image.rowStride) + x * 8
                Slice.storeAt(image.pixels.toSlice(), offset, Image.floatToHalf(cast(f32, x) / 4 - 2))
                Slice.storeAt(image.pixels.toSlice(), offset + 2, Image.floatToHalf(cast(f32, y) / 8))
                Slice.storeAt(image.pixels.toSlice(), offset + 4, Image.floatToHalf(cast(f32, x + y) / 16))
                Slice.storeAt(image.pixels.toSlice(), offset + 6, Image.floatToHalf(1.0_f32))
            }
        }
        for signed in [false, true]
        {
            let expected = expect reference.encodeBc6h(image, signed)
            let actual = expect encoder.encodeBc6h(image, signed)
            Swag.require(Slice.equals(actual.data(), expected.data()))
            let processor = expect CompressedTextureSource.encode(image, actual.format)
            Swag.require(Slice.equals(processor.data(), expected.data()))
        }
    }
    // Cross-check zero, subnormal, extreme, infinity and NaN half-float inputs.
    const Values: [8] u16 = [0, 1, 0x03FF, 0x0400, 0x7BFF, 0xFBFF, 0x7C00, 0x7E00]
    var extreme = Image.create(9, 7, .RGBAF16)
    for i in 9_u64 * 7
    {
        for channel in 3_u64
        {
            let index = (i * 3 + channel * 5) % Values.count
            Slice.storeAt(extreme.pixels.toSlice(), i * 8 + channel * 2, Values[index])
        }
    }

    for signed in [false, true]
    {
        let expected = expect reference.encodeBc6h(extreme, signed)
        let actual   = expect encoder.encodeBc6h(extreme, signed)
        Swag.require(Slice.equals(actual.data(), expected.data()))
    }

    Swag.require(hardware.stats().validationMessages == 0 and hardware.stats().stateMismatches == 0)
}
