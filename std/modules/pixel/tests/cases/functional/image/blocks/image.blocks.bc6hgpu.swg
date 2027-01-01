#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    for signed in [false, true]
    {
        var image = Image.create(7, 5, .RGBAF16)
        for y in 5_u64
        {
            for x in 7_u64
            {
                let offset = y * cast(u64, image.rowStride) + x * 8
                let red = signed and y < 2 ? -2.0_f32 : 4.0_f32
                Slice.storeAt(image.pixels.toSlice(), offset, Image.floatToHalf(red))
                Slice.storeAt(image.pixels.toSlice(), offset + 2, Image.floatToHalf(1.0_f32))
                Slice.storeAt(image.pixels.toSlice(), offset + 4, Image.floatToHalf(0.5_f32))
                Slice.storeAt(image.pixels.toSlice(), offset + 6, Image.floatToHalf(1.0_f32))
            }
        }
        let blocks = expect encoder.encodeBc6h(image, signed)
        Swag.require(blocks.format == (signed ? CompressedTextureFormat.BC6HSigned : .BC6HUnsigned))
        Swag.require(blocks.data().count == 64)
        let decoded = expect blocks.decode()
        for y in 5_u64
        {
            for x in 7_u64
            {
                let offset = y * cast(u64, decoded.rowStride) + x * 6
                let red = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset))
                let expected = signed and y < 2 ? -2.0_f32 : 4.0_f32
                let green = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + 2))
                let blue = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + 4))
                Swag.require(Swag.abs(red - expected) < 0.3_f32)
                Swag.require(Swag.abs(green - 1.0_f32) < 0.05_f32)
                Swag.require(Swag.abs(blue - 0.5_f32) < 0.05_f32)
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    var image = Image.create(4, 4, .RGBAF16)
    for i in 16_u64
    {
        Slice.storeAt(image.pixels.toSlice(), i * 8, 0xC000_u16)
        Slice.storeAt(image.pixels.toSlice(), i * 8 + 2, 0x7E00_u16)
        Slice.storeAt(image.pixels.toSlice(), i * 8 + 4, 0x7C00_u16)
    }
    let unsigned = expect (expect encoder.encodeBc6h(image)).decode()
    let signed = expect (expect encoder.encodeBc6h(image, true)).decode()
    let unsignedBytes = unsigned.pixels.toSlice()
    let signedBytes = signed.pixels.toSlice()
    for i in 16_u64
    {
        Swag.require(Slice.loadAt!{u16}(unsignedBytes, i * 6) == 0)
        Swag.require(Slice.loadAt!{u16}(unsignedBytes, i * 6 + 2) == 0)
        Swag.require(Slice.loadAt!{u16}(unsignedBytes, i * 6 + 4) == 0x7BFF)
        let red = Image.halfToFloat(Slice.loadAt!{u16}(signedBytes, i * 6))
        Swag.require(Swag.abs(red + 2.0_f32) < 0.1_f32)
        Swag.require(Slice.loadAt!{u16}(signedBytes, i * 6 + 2) == 0)
        Swag.require(Slice.loadAt!{u16}(signedBytes, i * 6 + 4) == 0x7BFF)
    }
}

// The processor writes the blocks of the shader, whatever the samples, infinities and NaNs included.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    var image = Image.create(23, 13, .RGBAF16)
    var state = 0x1234_5678_u32
    let bytes = image.pixels.toSlice()
    for i in bytes.count / 2
    {
        state = cast(u32, (cast(u64, state) * 1664525 + 1013904223) & 0xFFFF_FFFF)
        Slice.storeAt(bytes, i * 2, cast(u16, state >> 16))
    }

    for signed in [false, true]
    {
        let format = signed ? CompressedTextureFormat.BC6HSigned : .BC6HUnsigned
        let shader = expect encoder.encodeBc6h(image, signed)
        let processor = expect CompressedTextureSource.encode(image, format)
        Swag.require(processor.format == format)
        Swag.require(processor.data().count == shader.data().count)
        for value, i in processor.data()
        {
            Swag.require(value == shader.data()[i])
        }
    }
}
