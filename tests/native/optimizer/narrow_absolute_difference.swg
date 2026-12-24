#global private

#[Swag.NoInline]
func difference16(values: [*] const u16, index: u64)->u16
{
    let left  = values[index]
    let right = values[index + 1]
    return left < right ? right - left : left - right
}

#[Swag.NoInline]
func difference16Expression(values: [*] const u16, index: u64)->u16 =>
    values[index] < values[index + 1] ? values[index + 1] - values[index] : values[index] - values[index + 1]

#[Swag.NoInline]
func difference8(values: [*] const u8, index: u64)->u8
{
    let left  = values[index]
    let right = values[index + 1]
    return left < right ? right - left : left - right
}

#[Swag.NoInline]
func difference8Expression(values: [*] const u8, index: u64)->u8 =>
    values[index] < values[index + 1] ? values[index + 1] - values[index] : values[index] - values[index + 1]

#test
{
    let values16  = [0_u16, 0, 0, 1, 1, 0, 7, 12, 12, 7, 0, 0xFFFF]
    let results16 = [0_u16, 1, 1, 5, 5, 0xFFFF]
    for result, index in results16
    {
        Swag.require(difference16(ref values16[0], index * 2) == result)
        Swag.require(difference16Expression(ref values16[0], index * 2) == result)
    }

    let values8  = [0_u8, 1, 1, 0, 7, 12, 12, 7, 0, 0xFF]
    let results8 = [1_u8, 1, 5, 5, 0xFF]
    for result, index in results8
    {
        Swag.require(difference8(ref values8[0], index * 2) == result)
        Swag.require(difference8Expression(ref values8[0], index * 2) == result)
    }
}
