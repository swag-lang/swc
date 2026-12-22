#global private

func second(values: [..] const u8)->u8 => values[1]

#[Swag.NoInline]
func secondOfCall(values: [..] const u8)->u8 => values[1]

func secondWide(values: [..] const s64)->s64 => values[1]

// The clone of an inlined argument converts the literal of each branch to the parameter, as the
// call it replaces does.
#test
{
    var value: u8 = 9
    for pass in 2
    {
        let flag = pass == 0
        Swag.require(second(flag ? [5, 1] : [3, 4]) == (flag ? 1 : 4))
        Swag.require(second(flag ? [5_u8, 1] : [3_u8, 4]) == (flag ? 1 : 4))
        Swag.require(second(flag ? [5, value] : [value, 4]) == (flag ? 9 : 4))
        Swag.require(secondOfCall(flag ? [5_u8, 1] : [3, 4]) == (flag ? 1 : 4))
        Swag.require(secondWide(flag ? [5, 1] : [3, 5000000000]) == (flag ? 1 : 5000000000))
    }
}

// The joined array holds the values of both branches in full.
#test
{
    for pass in 2
    {
        let flag  = pass == 0
        let mixed = flag ? [0_u8, 200] : [40000_u16, 3]
        Swag.require(mixed[0] == (flag ? 0 : 40000) and mixed[1] == (flag ? 200 : 3))

        let wide = flag ? [1, 2] : [5000000000, 4]
        Swag.require(wide[0] == (flag ? 1 : 5000000000) and wide[1] == (flag ? 2 : 4))
    }
}
