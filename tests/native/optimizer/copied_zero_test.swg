#global private

#[Swag.NoInline]
func samePrefix(left, right: [*] u8, count: u64, initial: bool)->bool
{
    var same = initial
    var i    = 0_u64
    while same and i < count
    {
        if left[i] != right[i]
        {
            same = false
        }
        i += 1
    }
    return same
}

#[Swag.NoInline, Swag.Optimize(false)]
func referencePrefix(left, right: [*] u8, count: u64, initial: bool)->bool
{
    var same = initial
    var i    = 0_u64
    while same and i < count
    {
        if left[i] != right[i]
        {
            same = false
        }
        i += 1
    }
    return same
}

#test
{
    for initial in [false, true]
    {
        for count in 0_u64 until 34
        {
            for mismatch in -1 until 33
            {
                var left, right: [33] u8
                for i in 33
                {
                    left[i]  = cast(u8, i + 1)
                    right[i] = left[i]
                }
                if mismatch >= 0
                {
                    right[mismatch] = 0
                }

                let actual   = samePrefix(ref left[0], ref right[0], count, initial)
                let expected = referencePrefix(ref left[0], ref right[0], count, initial)
                Swag.require(actual == expected)
            }
        }
    }
}
