#global private

#[Swag.NoInline]
func negative(a: s64)->u64 => a < 0 ? 1 : 0
#[Swag.NoInline]
func negative32(a: s32)->u32 => a < 0 ? 1 : 0
#[Swag.NoInline]
func negativeWide(a: s32)->u64 => a < 0 ? 1 : 0
#[Swag.NoInline]
func negativeNarrow(a: s64)->u32 => a < 0 ? 1 : 0
#[Swag.NoInline]
func nonnegative(a: s64)->u64 => a >= 0 ? 1 : 0
#[Swag.NoInline]
func preserve(a: s64)->u64
{
    let low: u64 = a < 0 ? 1 : 0
    return cast #bit (u64, a) ^ low
}
#[Swag.NoInline]
func indexedNegative(values: [*] const s64, index: u64)->u64 => values[index] < 0 ? 1 : 0
#[Swag.NoInline]
func indexedNegative32(values: [*] const s32, index: u64)->u32 => values[index] < 0 ? 1 : 0

#test
{
    let values = [-9223372036854775808_s64, -2147483648, -1, 0, 1, 2147483647, 9223372036854775807]
    for a in values
    {
        let expected = cast #bit (u64, a) >> 63
        Swag.require(negative(a) == expected)
        Swag.require(negativeNarrow(a) == expected)
        Swag.require(nonnegative(a) == (expected ^ 1))
        Swag.require(preserve(a) == (cast #bit (u64, a) ^ expected))
    }
    let narrow = [-2147483648_s32, -1, 0, 1, 2147483647]
    for a in narrow
    {
        let expected = cast #bit (u32, a) >> 31
        Swag.require(negative32(a) == expected)
        Swag.require(negativeWide(a) == expected)
    }
    for a, index in values
    {
        Swag.require(indexedNegative(ref values[0], index) == (cast #bit (u64, a) >> 63))
    }
    for a, index in narrow
    {
        Swag.require(indexedNegative32(ref narrow[0], index) == (cast #bit (u32, a) >> 31))
    }
}
