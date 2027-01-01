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
                let red    = signed and y < 2 ? -2.0_f32 : 4.0_f32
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
                let offset   = y * cast(u64, decoded.rowStride) + x * 6
                let red      = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset))
                let expected = signed and y < 2 ? -2.0_f32 : 4.0_f32
                let green    = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + 2))
                let blue     = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + 4))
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

    let unsigned      = expect (expect encoder.encodeBc6h(image)).decode()
    let signed        = expect (expect encoder.encodeBc6h(image, true)).decode()
    let unsignedBytes = unsigned.pixels.toSlice()
    let signedBytes   = signed.pixels.toSlice()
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

// A changing HDR image exercises indices, both signs and incomplete block rows.
#test
{
    const Width  = 9
    const Height = 7
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    var image = Image.create(Width, Height, .RGBAF32)
    for y in Height
    {
        for x in Width
        {
            let offset    = cast(u64, (y * Width + x) * 16)
            let magnitude = 1.0_f32 + cast(f32, x % 4) / 16 + cast(f32, y) / 32
            let red       = x < 4 ? -magnitude : magnitude
            let green     = red * 2
            let blue      = red * 4
            Slice.storeAt(image.pixels.toSlice(), offset, red)
            Slice.storeAt(image.pixels.toSlice(), offset + 4, green)
            Slice.storeAt(image.pixels.toSlice(), offset + 8, blue)
            Slice.storeAt(image.pixels.toSlice(), offset + 12, 1.0_f32)
        }
    }

    for signed in [false, true]
    {
        let blocks  = expect encoder.encodeBc6h(image, signed)
        let decoded = expect blocks.decode()
        for y in Height
        {
            for x in Width
            {
                let offset      = cast(u64, (y * Width + x) * 6)
                let actualRed   = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset))
                let actualGreen = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + 2))
                let actualBlue  = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + 4))
                let magnitude   = 1.0_f32 + cast(f32, x % 4) / 16 + cast(f32, y) / 32
                let red         = x < 4 ? -magnitude : magnitude
                let expected    = signed ? red : Swag.max(red, 0)
                Swag.require(Swag.abs(actualRed - expected) < 0.1_f32)
                Swag.require(Swag.abs(actualGreen - expected * 2) < 0.2_f32)
                Swag.require(Swag.abs(actualBlue - expected * 4) < 0.4_f32)
            }
        }
    }
}

// The encoder reports invalid state and keeps BC6H results stable when BC7 reuses its buffers.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    var image = Image.create(5, 3, .RGBA8)
    for i in image.pixels.count
    {
        image.pixels[i] = cast(u8, (i * 13) % 256)
    }

    var closedError, emptyError: Swag.Error
    catch
    {
        discard try encoder.encodeBc6h(image)
    } into closedError
    Swag.require(closedError.value() is ImageProcessingError)
    expect encoder.open(device)
    catch
    {
        discard try encoder.encodeBc6h(Image{})
    } into emptyError
    Swag.require(emptyError.value() is Errors.InvalidFormatError)

    let first = expect encoder.encodeBc6h(image)
    discard expect encoder.encodeBc7(image)
    let reused = expect encoder.encodeBc6h(image)
    Swag.require(Slice.equals(first.data(), reused.data()))
    encoder.close()
    expect encoder.open(device)
    defer encoder.close()
    let reopened = expect encoder.encodeBc6h(image)
    Swag.require(Slice.equals(first.data(), reopened.data()))
}

// Different channel ranges must not let a near-zero red channel dominate an HDR gradient.
#test
{
    const Width  = 9
    const Height = 7
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    var image = Image.create(Width, Height, .RGBAF32)
    for y in Height
    {
        for x in Width
        {
            let offset = cast(u64, (y * Width + x) * 16)
            Slice.storeAt(image.pixels.toSlice(), offset, cast(f32, x) / 4 + cast(f32, y) / 8 - 1)
            Slice.storeAt(image.pixels.toSlice(), offset + 4, cast(f32, x) / 8 + cast(f32, y) / 16 + 0.5)
            Slice.storeAt(image.pixels.toSlice(), offset + 8, cast(f32, x) / 2 + cast(f32, y) / 4 + 1)
            Slice.storeAt(image.pixels.toSlice(), offset + 12, 1.0_f32)
        }
    }

    for signed in [false, true]
    {
        let blocks  = expect encoder.encodeBc6h(image, signed)
        let decoded = expect blocks.decode()
        var error   = 0.0_f64
        for i in cast(u64, Width * Height)
        {
            for channel in 3_u64
            {
                var expected = Slice.loadAt!{f32}(image.pixels.toSlice(), i * 16 + channel * 4)
                if not signed
                {
                    expected = Swag.max(expected, 0)
                }

                let actual = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), i * 6 + channel * 2))
                let delta  = cast(f64, actual) - cast(f64, expected)
                error += delta * delta
            }
        }

        if not signed
        {
            let blue = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), 5 * 6 + 4))
            Swag.require(Swag.abs(blue - 3.5_f32) < 0.15_f32)
        }

        // The same gradient produced squared errors of 15.21 unsigned and 20.71 signed
        // when the selector compared half-float encodings instead of scaled linear light.
        Swag.require(error < (signed ? 8.0_f64 : 5.0_f64))
    }
}

// Per-channel scaling handles zero, subnormal and extreme finite half-float blocks.
#test
{
    const Values: [6] u16 = [0, 1, 0x03FF, 0x0400, 0x3C00, 0x7BFF]
    const Width  = 24
    const Height = 4
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    for signed in [false, true]
    {
        var image = Image.create(Width, Height, .RGBAF16)
        for y in Height
        {
            for x in Width
            {
                let sign   = signed and x >= 4 ? 0x8000_u16 : 0_u16
                let sample = Values[x / 4] | sign
                let offset = cast(u64, (y * Width + x) * 8)
                for channel in 3_u64
                {
                    Slice.storeAt(image.pixels.toSlice(), offset + channel * 2, sample)
                }
            }
        }

        let blocks  = expect encoder.encodeBc6h(image, signed)
        let decoded = expect blocks.decode()
        for y in Height
        {
            for x in Width
            {
                let sign     = signed and x >= 4 ? 0x8000_u16 : 0_u16
                let expected = Image.halfToFloat(Values[x / 4] | sign)
                let offset   = cast(u64, (y * Width + x) * 6)
                for channel in 3_u64
                {
                    let actual    = Image.halfToFloat(Slice.loadAt!{u16}(decoded.pixels.toSlice(), offset + channel * 2))
                    let tolerance = Swag.max(Swag.abs(expected) * 0.05_f32, 0.000004_f32)
                    Swag.require(Swag.abs(actual - expected) <= tolerance)
                }
            }
        }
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
