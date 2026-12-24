#global private

#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func addOne(values: [*] const u64, index: u64)->u64 => values[index] + 1

#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func subtractOne(values: [*] const u64, index: u64)->u64 => values[index] - 1

#[Swag.NoInline, Swag.Safety(.Overflow, false)]
func isolateLowestZero(values: [*] const u64, index: u64)->u64
{
    let value = values[index]
    return ~value & (value + 1)
}

#test
{
    let values = [0_u64, 1, 2, 0x7FFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF]
    for value, index in values
    {
        Swag.require(addOne(ref values[0], index) == value + #wrap 1)
        Swag.require(subtractOne(ref values[0], index) == value - #wrap 1)
        Swag.require(isolateLowestZero(ref values[0], index) == (~value & (value + #wrap 1)))
    }
}
