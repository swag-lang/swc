#global private

#[Swag.Optimize(true), Swag.NoInline]
func commonPrefix(left, right: [*] const u8, first, last: s64)->s64
{
    var index = first
    while index < last
    {
        if left[index] != right[index]
        {
            break
        }
        index += 1
    }
    return index
}

#[Swag.Optimize(true), Swag.NoInline]
func equalPrefix(left, right: [*] const u8, first, last: u64)->u64
{
    var index = first
    while index < last
    {
        if left[index] == right[index]
        {
            break
        }
        index += 1
    }
    return index
}

#test
{
    var left, right: [64] u8
    for i in left.count
    {
        left[i] = 128
    }

    for length in 0_s64 to 24
    {
        for first in 0_s64 to length + 1
        {
            for match in first to length + 1
            {
                let expected = first > length ? first : (match < length ? match : length)
                for i in right.count
                {
                    right[i] = 128
                }
                if match < length
                {
                    right[match] = 127
                }
                Swag.require(commonPrefix(cast([*] const u8, ref left), cast([*] const u8, ref right), first, length) == expected)

                for i in right.count
                {
                    right[i] = 127
                }
                if match < length
                {
                    right[match] = 128
                }
                Swag.require(equalPrefix(cast([*] const u8, ref left), cast([*] const u8, ref right), cast(u64, first), cast(u64, length)) == cast(u64, expected))
            }
        }
    }
}
