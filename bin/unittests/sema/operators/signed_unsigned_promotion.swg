#global private

#assert(#typeof(0_s8 + 0_u8) == s16)
#assert(#typeof(0_s8 + 0_u16) == s32)
#assert(#typeof(0_s8 + 0_u32) == s64)
#assert(#typeof(0_s16 + 0_u8) == s16)
#assert(#typeof(0_s16 + 0_u16) == s32)
#assert(#typeof(0_s16 + 0_u32) == s64)
#assert(#typeof(0_s32 + 0_u8) == s32)
#assert(#typeof(0_s32 + 0_u16) == s32)
#assert(#typeof(0_s32 + 0_u32) == s64)
#assert(#typeof(0_s64 + 0_u8) == s64)
#assert(#typeof(0_s64 + 0_u16) == s64)
#assert(#typeof(0_s64 + 0_u32) == s64)

#assert(#typeof(0xF0) == #typeof(240))
#assert(#typeof(0b11110000) == #typeof(240))
#assert(#typeof(0x80000000) == #typeof(2147483648))
#assert(#typeof(0b10000000000000000000000000000000) == #typeof(2147483648))
#assert(#typeof(0x7FFFFFFF) == s32)
#assert(#typeof(0x80000000) == s64)
#assert(#typeof(0x7FFFFFFFFFFFFFFF) == s64)
#assert(#typeof(0x8000000000000000) == #typeof(9223372036854775808))
#assert(#typeof(0x8000000000000000) == u64)
#assert(#typeof(0xFFFFFFFFFFFFFFFF) == #typeof(18446744073709551615))
#assert(#typeof(0xFFFFFFFFFFFFFFFF) == u64)
#assert(#typeof(0b1111111111111111111111111111111111111111111111111111111111111111) == #typeof(18446744073709551615))
#assert(#typeof(0b1111111111111111111111111111111111111111111111111111111111111111) == u64)
#assert(#typeof(0xF0_u8) == u8)
#assert(#typeof(0xF0_u16) == u16)
#assert(#typeof(0x7F_s8) == s8)
#assert(#typeof(1 + 0_s32) == s32)
#assert(#typeof(0_s32 + 1) == s32)
#assert(#typeof(1_u16 * 1000_u64) == u64)

const HexMask     = 0xF0
const DecMask     = 240
const BinMask     = 0b11110000
const HeaderBytes = 14_u64
#assert(#typeof(HexMask) == #typeof(DecMask))
#assert(#typeof(HexMask) == #typeof(BinMask))

#test
{
    var payloadBytes = 0xFFFFFFFF_u32
    let totalBytes   = HeaderBytes + payloadBytes
    #assert(#typeof(totalBytes) == u64)
    Swag.require(totalBytes == 0x1_0000_000D_u64)
}

#test
{
    Swag.require((-2_s8 + 1_u8) == -1_s16)
    Swag.require((1_u8 + -2_s8) == -1_s16)
    Swag.require((-20_s8 + 3_u8) == -17_s16)
    Swag.require((-20_s8 - 3_u8) == -23_s16)
    Swag.require((-20_s8 * 3_u8) == -60_s16)
    Swag.require((-20_s8 / 3_u8) == -6_s16)
    Swag.require((-20_s8 % 3_u8) == -2_s16)
    Swag.require((-20_s16 + 3_u16) == -17_s32)
    Swag.require((-20_s32 + 3_u32) == -17_s64)
    Swag.require((-2_s8 & 1_u8) == 0_s16)
    Swag.require((-2_s8 | 1_u8) == -1_s16)
    Swag.require((-2_s8 ^ 1_u8) == -1_s16)
    Swag.require(-2_s8 < 1_u8)
    Swag.require(-2_s8 <= 1_u8)
    Swag.require(1_u8 > -2_s8)
    Swag.require(1_u8 >= -2_s8)
    Swag.require(-1_s8 != 255_u8)

    var contextual: u8 = 0xF0
    Swag.require(contextual == 240_u8)

    let mixedWidth = -1_s32 + 1_u32
    #assert(#typeof(mixedWidth) == s64)
    Swag.require(mixedWidth == 0_s64)
    Swag.require(-1_s64 < 4294967295_u32)

    var compound: s8 = -2
    compound += 1_u8
    #assert(#typeof(compound) == s8)
    Swag.require(compound == -1_s8)
}
