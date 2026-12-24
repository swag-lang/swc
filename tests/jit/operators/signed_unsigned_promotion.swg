#global private

func addMixed8(left: s8, right: u8)->s16     => left + right
func orMixed8(left: s8, right: u8)->s16      => left | right
func isLessMixed8(left: s8, right: u8)->bool => left < right
func scaleU16(value: u16)->u64 => value * 1000_u64

#test
{
    Swag.require(addMixed8(-2_s8, 1_u8) == -1_s16)
    Swag.require(scaleU16(39_052_u16) == 39_052_000_u64)
    Swag.require(orMixed8(-2_s8, 1_u8) == -1_s16)
    Swag.require(isLessMixed8(-2_s8, 1_u8))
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

    let signed32 = -1_s32 + 1_u32
    #assert(#typeof(signed32) == s64)
    Swag.require(signed32 == 0_s64)
    Swag.require(-1_s64 < 4294967295_u32)

    var compound: s8 = -2
    compound += 1_u8
    Swag.require(compound == -1_s8)
}
