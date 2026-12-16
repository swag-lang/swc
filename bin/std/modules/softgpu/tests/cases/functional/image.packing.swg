using Swag, Core, SoftGpu.Image

private struct HalfCase
{
    floatBits: u32
    half:      u32
}

// Converts floats to half floats against numpy's float16, bit for bit, ties to even.
#test
{
    const Cases: [65] HalfCase = [
        {0x00000000, 0x0000}, {0x80000000, 0x8000}, {0x3f800000, 0x3c00}, {0xbf800000, 0xbc00},
        {0x477fe000, 0x7bff}, {0x477fef00, 0x7bff}, {0x477ff000, 0x7c00}, {0x33800000, 0x0001},
        {0x33000000, 0x0000}, {0x33000001, 0x0001}, {0x387fc000, 0x03ff}, {0x38800000, 0x0400},
        {0x3dcccccd, 0x2e66}, {0x40490fdb, 0x4248}, {0x501502f9, 0x7c00}, {0x7f800000, 0x7c00},
        {0xff800000, 0xfc00}, {0x3f801000, 0x3c00}, {0x3f803000, 0x3c02}, {0x33c00000, 0x0002},
        {0x34200000, 0x0002}, {0x4700e800, 0x7807}, {0x387fe000, 0x0400}, {0x387fdfff, 0x03ff},
        {0x387fe001, 0x0400}, {0xc7500320, 0xfa80}, {0xc64a057c, 0xf250}, {0x449cd396, 0x64e7},
        {0xb8a47d13, 0x8524}, {0x4680ac88, 0x7405}, {0xc410d30c, 0xe087}, {0xb4bbe54a, 0x8006},
        {0x38abb9a9, 0x055e}, {0xc2209f91, 0xd105}, {0xbc3d33fb, 0xa1ea}, {0xbf46d900, 0xba37},
        {0xc8676186, 0xfc00}, {0x41cfa391, 0x4e7d}, {0x483bad70, 0x7c00}, {0xc51481d3, 0xe8a4},
        {0x3f8eaeee, 0x3c75}, {0x3c04912b, 0x2025}, {0x3dfc31a1, 0x2fe2}, {0xc47565c0, 0xe3ab},
        {0xc0387fb9, 0xc1c4}, {0x37bf998c, 0x017f}, {0x37ff22de, 0x01fe}, {0xb418a0a2, 0x8002},
        {0x41f0e03f, 0x4f87}, {0x422f4cf7, 0x517a}, {0xb24f0b9d, 0x8000}, {0xc093c561, 0xc49e},
        {0xb87b81b3, 0x83ee}, {0xb64140d3, 0x8030}, {0xc55a9d37, 0xead5}, {0x32def259, 0x0000},
        {0xb41f4b48, 0x8002}, {0xc240feae, 0xd208}, {0x45d7cf8b, 0x6ebe}, {0x404c914b, 0x4265},
        {0x33548003, 0x0001}, {0x3f295941, 0x394b}, {0xb530d7b5, 0x800b}, {0xbb3091b1, 0x9985},
        {0xc8323505, 0xfc00}]

    for item in Cases
    {
        let value = cast #bit (f32, item.floatBits)
        Swag.require(floatToHalf(value) == item.half)
    }
}

// Every half float other than a NaN survives a round trip through f32.
#test
{
    for half in 0x10000_u32
    {
        let isNaN = (half & 0x7C00) == 0x7C00 and (half & 0x3FF) != 0
        if isNaN
        {
            Swag.require(Math.isNaN(halfToFloat(half)))
            continue
        }

        Swag.require(floatToHalf(halfToFloat(half)) == half)
    }

    Swag.require(halfToFloat(0x3C00) == 1)
    Swag.require(halfToFloat(0xC000) == -2)
    Swag.require(halfToFloat(0x0001) == cast #bit (f32, 0x33800000))
    Swag.require(halfToFloat(0x7BFF) == 65504)
}

// The half float decoder agrees bit for bit with the definition value = sign * significand * 2^exponent.
#test
{
    for half in 0x10000_u32
    {
        let exponent = (half >> 10) & 0x1F
        let mantissa = half & 0x3FF
        if exponent == 31
        {
            continue
        }

        var magnitude = 0.0_f32
        if exponent == 0
        {
            magnitude = cast(f32, mantissa) * cast #bit (f32, 0x33800000)
        }
        else
        {
            magnitude = cast #bit (f32, ((exponent + 112) << 23) | (mantissa << 13))
        }

        let expected = (half & 0x8000) != 0 ? cast #bit (u32, magnitude) | 0x80000000 : cast #bit (u32, magnitude)
        Swag.require(cast #bit (u32, halfToFloat(half)) == expected)
    }
}

#test
{
    let halves = packHalf2x16({1, -2})
    Swag.require(halves == 0xC0003C00)
    let back = unpackHalf2x16(halves)
    Swag.require(back.x == 1 and back.y == -2)
}

#test
{
    Swag.require(packUnorm4x8({0, 1, 0.5, 2}) == 0xFF80FF00)
    Swag.require(packUnorm4x8({-1, 0.2, Swag.F32.Max, 0.002}) == 0x01FF3300)
    let unpacked = unpackUnorm4x8(0xFF80FF00)
    Swag.require(unpacked.x == 0 and unpacked.y == 1 and unpacked.z == 128.0 / 255 and unpacked.w == 1)

    // 0.5 * 255 = 127.5 is a tie and goes to the even 128.
    Swag.require((packUnorm4x8({0.5, 0, 0, 0}) & 0xFF) == 128)
    Swag.require((packUnorm4x8({1.5 / 255, 0, 0, 0}) & 0xFF) == 2)
}

#test
{
    Swag.require(packSnorm4x8({1, -1, 0, 0.5}) == 0x4000_81_7F)
    Swag.require(packSnorm4x8({-2, 2, 0.003, -0.5}) == 0xC0_00_7F_81)
    let unpacked = unpackSnorm4x8(0x81_80_7F_00)
    Swag.require(unpacked.x == 0 and unpacked.y == 1 and unpacked.z == -1 and unpacked.w == -1)
}

#test
{
    Swag.require(packUnorm2x16({1, 0.5}) == 0x8000FFFF)
    Swag.require(packSnorm2x16({1, -1}) == 0x80017FFF)
    let unorm = unpackUnorm2x16(0x8000FFFF)
    Swag.require(unorm.x == 1 and unorm.y == 32768.0 / 65535)
    let snorm = unpackSnorm2x16(0x80007FFF)
    Swag.require(snorm.x == 1 and snorm.y == -1)
}

#test
{
    Swag.require(floorF(-0.5) == -1 and floorF(2.5) == 2 and floorF(-3) == -3 and floorF(1e20) == 1e20)
    Swag.require(roundEvenS(0.5) == 0 and roundEvenS(1.5) == 2 and roundEvenS(2.5) == 2 and roundEvenS(-0.5) == 0)
    Swag.require(roundEvenS(-1.5) == -2 and roundEvenS(-2.5) == -2 and roundEvenS(2.51) == 3)
}
