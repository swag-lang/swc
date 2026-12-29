#global namespace SoftGpu

using Swag, Core, Gpu.SoftGpu.Image

private struct HalfCase
{
    floatBits: u32
    half:      u32
}

// Converts floats to half floats against numpy's float16, bit for bit, ties to even.
#test
{
    const Cases: [65] HalfCase = [
        {0x00000000, 0x0000}, {0x80000000, 0x8000}, {0x3F800000, 0x3C00}, {0xBF800000, 0xBC00},
        {0x477FE000, 0x7BFF}, {0x477FEF00, 0x7BFF}, {0x477FF000, 0x7C00}, {0x33800000, 0x0001},
        {0x33000000, 0x0000}, {0x33000001, 0x0001}, {0x387FC000, 0x03FF}, {0x38800000, 0x0400},
        {0x3DCCCCCD, 0x2E66}, {0x40490FDB, 0x4248}, {0x501502F9, 0x7C00}, {0x7F800000, 0x7C00},
        {0xFF800000, 0xFC00}, {0x3F801000, 0x3C00}, {0x3F803000, 0x3C02}, {0x33C00000, 0x0002},
        {0x34200000, 0x0002}, {0x4700E800, 0x7807}, {0x387FE000, 0x0400}, {0x387FDFFF, 0x03FF},
        {0x387FE001, 0x0400}, {0xC7500320, 0xFA80}, {0xC64A057C, 0xF250}, {0x449CD396, 0x64E7},
        {0xB8A47D13, 0x8524}, {0x4680AC88, 0x7405}, {0xC410D30C, 0xE087}, {0xB4BBE54A, 0x8006},
        {0x38ABB9A9, 0x055E}, {0xC2209F91, 0xD105}, {0xBC3D33FB, 0xA1EA}, {0xBF46D900, 0xBA37},
        {0xC8676186, 0xFC00}, {0x41CFA391, 0x4E7D}, {0x483BAD70, 0x7C00}, {0xC51481D3, 0xE8A4},
        {0x3F8EAEEE, 0x3C75}, {0x3C04912B, 0x2025}, {0x3DFC31A1, 0x2FE2}, {0xC47565C0, 0xE3AB},
        {0xC0387FB9, 0xC1C4}, {0x37BF998C, 0x017F}, {0x37FF22DE, 0x01FE}, {0xB418A0A2, 0x8002},
        {0x41F0E03F, 0x4F87}, {0x422F4CF7, 0x517A}, {0xB24F0B9D, 0x8000}, {0xC093C561, 0xC49E},
        {0xB87B81B3, 0x83EE}, {0xB64140D3, 0x8030}, {0xC55A9D37, 0xEAD5}, {0x32DEF259, 0x0000},
        {0xB41F4B48, 0x8002}, {0xC240FEAE, 0xD208}, {0x45D7CF8B, 0x6EBE}, {0x404C914B, 0x4265},
        {0x33548003, 0x0001}, {0x3F295941, 0x394B}, {0xB530D7B5, 0x800B}, {0xBB3091B1, 0x9985},
        {0xC8323505, 0xFC00}]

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

// Four half floats read together are those read one by one, whatever the kinds of their neighbours.
#test
{
    const Others: [6] u32 = [0x0000, 0x8000, 0x3C00, 0x0001, 0x7C00, 0xFBFF]
    for half in 0x10000_u32
    {
        let other = Others[half % Others.count]
        let halves: [4] u16 = [cast(u16, half), cast(u16, other), 0x3C00, cast(u16, half)]
        let value = halvesToFloats(Math.readLittleEndian!{u64}(cast([*] const u8, ref halves[0])))
        Swag.require(cast #bit (u32, value.x) == cast #bit (u32, halfToFloat(half)))
        Swag.require(cast #bit (u32, value.y) == cast #bit (u32, halfToFloat(other)))
        Swag.require(value.z == 1)
        Swag.require(cast #bit (u32, value.w) == cast #bit (u32, halfToFloat(half)))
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
