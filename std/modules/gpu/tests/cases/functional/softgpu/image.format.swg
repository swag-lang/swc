#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// Stores one value in a one-texel texture and requires the exact bytes of the format.
private func requireStore(format: Image.Format, value: Math.Vector4, expected: [..] const u8)
{
    var texture = makeTexture2D(format, 1, 1)
    texture.storeFloat(0, 0, 0, 0, 0, 0, value)
    requireBytes(texture.readBytes(0, 0), expected)
}

#test
{
    requireStore(.Rgba8, {0, 1, 0.5, 0.2}, [0, 255, 128, 51])
    requireStore(.Rgba8, {-1, 2, Swag.F32.Max, 1.0 / 255}, [0, 255, 255, 1])
    requireStore(.Rgba8, {Swag.F32.Max - Swag.F32.Max, 0, 0, 0}, [0, 0, 0, 0])

    // Ties go to the even code: 127.5 is 128 and 126.5 is 126.
    requireStore(.Rgba8, {0.5, 126.5 / 255, 128.5 / 255, 0}, [128, 126, 128, 0])
    requireStore(.R8, {1, 1, 1, 1}, [255])
}

#test
{
    // sRGB color encodes to the nearest code of the exact curve, alpha stays linear.
    requireStore(.Rgba8Srgb, {0.5, 0.2, 0.001, 0.5}, [188, 124, 3, 128])
    requireStore(.Rgba8Srgb, {0.0003, 0.00001, 1, 2}, [1, 0, 255, 255])

    var texture = makeTexture2D(.Rgba8Srgb, 1, 1)
    expect texture.upload(0, 0, [0, 1, 128, 255])
    let value = texture.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(bits(value.x) == 0 and bits(value.y) == 0x399F22B4)
    Swag.require(bits(value.z) == 0x3E5D0A89 and bits(value.w) == bits(1))
}

#test
{
    // Every code decodes to a value that encodes back to the same code.
    var texture = makeTexture2D(.Rgba8Srgb, 256, 1)
    for code in 256
    {
        let linear = srgbToLinear(cast(u32, code))
        Swag.require(linearToSrgb(linear) == code)
        texture.storeFloat(cast(s32, code), 0, 0, 0, 0, 0, {linear, linear, linear, 1})
    }

    let bytes = texture.readBytes(0, 0)
    for code in 256
    {
        Swag.require(bytes[code * 4] == code and bytes[code * 4 + 2] == code and bytes[code * 4 + 3] == 255)
    }

    Swag.require(srgbToLinear(255) == 1 and srgbToLinear(0) == 0)
}

#test
{
    requireStore(.Rgba16Float, {1, -2, 0.1, 65504}, [0x00, 0x3C, 0x00, 0xC0, 0x66, 0x2E, 0xFF, 0x7B])
    requireStore(.Rg16Float, {1, -2, 5, 5}, [0x00, 0x3C, 0x00, 0xC0])
    requireStore(.R16Float, {0.5, 5, 5, 5}, [0x00, 0x38])
    requireStore(.Rgba32Float, {1, -2, 0.5, 4}, [0, 0, 0x80, 0x3F, 0, 0, 0, 0xC0, 0, 0, 0, 0x3F, 0, 0, 0x80, 0x40])
    requireStore(.Rg32Float, {1, 2, 9, 9}, [0, 0, 0x80, 0x3F, 0, 0, 0, 0x40])
    requireStore(.R32Float, {-1, 2, 9, 9}, [0, 0, 0x80, 0xBF])
    requireStore(.Depth32Float, {0.25, 2, 9, 9}, [0, 0, 0x80, 0x3E])
}

#test
{
    var texture = makeTexture2D(.Rgba16Float, 1, 1)
    expect texture.upload(0, 0, [0x00, 0x3C, 0x00, 0xC0, 0x66, 0x2E, 0xFF, 0x7B])
    let value = texture.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(value.x == 1 and value.y == -2 and value.z == halfToFloat(0x2E66) and value.w == 65504)

    var depth = makeTexture2D(.Depth32Float, 1, 1)
    depth.storeFloat(0, 0, 0, 0, 0, 0, {0.75, 0, 0, 0})
    let sample = depth.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(sample.x == 0.75 and sample.y == 0 and sample.w == 1)

    var one = makeTexture2D(.R8, 1, 1)
    one.storeFloat(0, 0, 0, 0, 0, 0, {0.5, 0, 0, 0})
    let red = one.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(red.x == 128.0 / 255 and red.y == 0 and red.z == 0 and red.w == 1)
}

#test
{
    var texture = makeTexture2D(.R32Uint, 2, 1)
    texture.storeUint(1, 0, 0, 0, 0, 0, [0xDEADBEEF, 7, 7, 7])
    requireBytes(texture.readBytes(0, 0), [0, 0, 0, 0, 0xEF, 0xBE, 0xAD, 0xDE])
    Swag.require(texture.fetchUint(1, 0, 0, 0, 0, 0) == [0xDEADBEEF, 0, 0, 1])
    Swag.require(texture.fetchFloat(1, 0, 0, 0, 0, 0).x == cast(f32, 0xDEADBEEF_u32))

    var pairs = makeTexture2D(.Rg32Uint, 1, 1)
    pairs.storeUint(0, 0, 0, 0, 0, 0, [1, 0x01020304, 7, 7])
    requireBytes(pairs.readBytes(0, 0), [1, 0, 0, 0, 4, 3, 2, 1])
    Swag.require(pairs.fetchUint(0, 0, 0, 0, 0, 0) == [1, 0x01020304, 0, 1])
    pairs.storeFloat(0, 0, 0, 0, 0, 0, {-5, 3.9, 0, 0})
    Swag.require(pairs.fetchUint(0, 0, 0, 0, 0, 0) == [0, 3, 0, 1])
}

#test
{
    // 1.0 is exponent 15 with no mantissa: 0x3C0 in 11 bits and 0x1E0 in 10 bits.
    requireStore(.Rg11B10Float, {1, 1, 1, 0}, [0xC0, 0x03, 0x1E, 0x78])
    requireStore(.Rg11B10Float, {0.5, 0, 0, 0}, [0x80, 0x03, 0, 0])

    // Negative, NaN and zero give zero; infinity and overflow saturate to 65024 (0x7BF).
    requireStore(.Rg11B10Float, {-3, Swag.F32.Max - Swag.F32.Max, 0, 0}, [0, 0, 0, 0])
    requireStore(.Rg11B10Float, {1e30, Swag.F32.Max, 0, 0}, [0xBF, 0xFF, 0x3D, 0])

    // The smallest step is 2^-20; one and a half steps round to two, half a step to zero.
    requireStore(.Rg11B10Float, {1.0 / 1048576, 1.5 / 1048576, 0.5 / 1048576, 0}, [0x01, 0x10, 0, 0])

    var texture = makeTexture2D(.Rg11B10Float, 1, 1)
    expect texture.upload(0, 0, [0xC0, 0x03, 0x1E, 0x78])
    let value = texture.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(value.x == 1 and value.y == 1 and value.z == 1 and value.w == 1)
    expect texture.upload(0, 0, [0x01, 0x10, 0x00, 0x00])
    let tiny = texture.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(tiny.x == 1.0 / 1048576 and tiny.y == 2.0 / 1048576 and tiny.z == 0)
}

#test
{
    // Channel widths are 10, 10, 10 and 2 bits, the first channel in the lowest bits.
    requireStore(.Rgb10A2, {1, 0.5, 0, 1}, [0xFF, 0x03 | 0x00, 0x08, 0xC0])
    var texture = makeTexture2D(.Rgb10A2, 1, 1)
    expect texture.upload(0, 0, [0xFF, 0x03, 0x08, 0xC0])
    let value = texture.fetchFloat(0, 0, 0, 0, 0, 0)
    Swag.require(value.x == 1 and value.y == 512.0 / 1023 and value.z == 0 and value.w == 1)
}

// The 8-bit unsigned normalized table holds exactly the quotient `code / 255`.
#test
{
    for code in 256_u32
    {
        Swag.require(cast #bit (u32, unorm8ToFloat(code)) == cast #bit (u32, cast(f32, code) / 255))
    }
}
