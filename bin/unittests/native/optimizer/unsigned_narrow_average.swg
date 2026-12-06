#global private

#[Swag.NoInline]
func floorAverage(values: [*] const u16, index: u64)->u16
{
    let left  = values[index]
    let right = values[index + 1]
    return (left & right) + ((left ^ right) >> 1)
}

#[Swag.NoInline]
func ceilAverage(values: [*] const u16, index: u64)->u16
{
    let left  = values[index]
    let right = values[index + 1]
    return (left | right) - ((left ^ right) >> 1)
}

#[Swag.NoInline]
func floorAverage8(values: [*] const u8, index: u64)->u8
{
    let left  = values[index]
    let right = values[index + 1]
    return (left & right) + ((left ^ right) >> 1)
}

#[Swag.NoInline]
func ceilAverage8(values: [*] const u8, index: u64)->u8
{
    let left  = values[index]
    let right = values[index + 1]
    return (left | right) - ((left ^ right) >> 1)
}

#test
{
    let values = [0_u16, 0, 0, 1, 1, 2, 2, 3, 0, 0xFFFF, 0xFFFE, 0xFFFF]
    let floors = [0_u16, 0, 1, 2, 0x7FFF, 0xFFFE]
    let ceils  = [0_u16, 1, 2, 3, 0x8000, 0xFFFF]
    for floor, index in floors
    {
        Swag.require(floorAverage(ref values[0], index * 2) == floor)
        Swag.require(ceilAverage(ref values[0], index * 2) == ceils[index])
    }

    let values8 = [0_u8, 1, 1, 2, 0, 0xFF, 0xFE, 0xFF]
    let floors8 = [0_u8, 1, 0x7F, 0xFE]
    let ceils8  = [1_u8, 2, 0x80, 0xFF]
    for floor, index in floors8
    {
        Swag.require(floorAverage8(ref values8[0], index * 2) == floor)
        Swag.require(ceilAverage8(ref values8[0], index * 2) == ceils8[index])
    }
}
