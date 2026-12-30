#global private

#[Swag.Optimize(true), Swag.NoInline]
func reversePrefix(items: [*] u64, last: s64)
{
    var left  = 0_s64
    var right = last
    while left < right
    {
        let first = items[left]
        items[left]  = items[right]
        items[right] = first
        left         += 1
        right        -= 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func reverseFromFirst(items: [*] u64)
{
    var left  = 0_s64
    var right = cast(s64, items[0])
    while left < right
    {
        let first = items[left]
        items[left]  = items[right]
        items[right] = first
        left         += 1
        right        -= 1
    }
}

#test
{
    for length in 0_u64 to 48
    {
        var items: [64] u64
        for i in items.count
        {
            items[i] = i * 5 + 17
        }
        reversePrefix(cast([*] u64, ref items), cast(s64, length) - 1)
        for i in cast(u32, items.count)
        {
            let source = i < length ? length - 1 - i : i
            Swag.require(items[i] == source * 5 + 17)
        }
    }

    for length in 1_u64 to 48
    {
        var items: [64] u64
        for i in items.count
        {
            items[i] = i * 5 + 17
        }
        items[0] = length - 1
        reverseFromFirst(cast([*] u64, ref items))
        for i in cast(u32, items.count)
        {
            let source   = i < length ? length - 1 - i : i
            let expected = source == 0 ? length - 1 : source * 5 + 17
            Swag.require(items[i] == expected)
        }
    }
}
