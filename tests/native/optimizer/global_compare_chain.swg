#global private

var First:  s32
var Second: s32

#[Swag.NoInline]
func anySet()->bool => First != 0 or Second != 0

#[Swag.NoInline]
func anyPositive()->bool => First > 0 or Second > 0

#[Swag.NoInline]
func noneSet()->bool => First == 0 and Second == 0

#[Swag.NoInline]
func countSet()->u32
{
    if First != 0 or Second != 0
    {
        return 1
    }

    return 0
}

// Each test of a chain reads its own global, even when both compare with the same constant.
#test
{
    for values in [[0, 0], [1, 0], [0, 1], [1, 1]]
    {
        First  = values[0]
        Second = values[1]
        let expected = values[0] + values[1] != 0
        Swag.require(anySet() == expected)
        Swag.require(anyPositive() == expected)
        Swag.require(noneSet() == not expected)
        Swag.require(countSet() == (expected ? 1 : 0))
    }
}
