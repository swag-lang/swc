#[Swag.NoInline]
func countLess(start, stop: u32)->u32
{
    var count: u32
    var at = start
    while at < stop
    {
        let sum = at * 2 + #wrap (at ^ 0xFFFFFF00)
        if sum < at
        {
            count += 1
        }

        at += 1
    }

    return count
}

#[Swag.NoInline]
func isLess(first, second: u64)->bool
{
    let sum = first + #wrap (second << #wrap 3)
    return sum < second
}

// A sum that counts a term several times is less than this term, or not, whatever its carry is.
#test
{
    Swag.require(countLess(0, 1000) == 426)
    Swag.require(not isLess(5, 7))
    Swag.require(not isLess(Swag.U64.Max - 4, 1))
    Swag.require(isLess(Swag.U64.Max - 7, 1))
    Swag.require(isLess(0, 1_u64 << 61))
    Swag.require(not isLess(0, 3))
    Swag.require(isLess(Swag.U64.Max - 44, 6))
    Swag.require(isLess(100, 0x2000_0000_0000_0001))
}
