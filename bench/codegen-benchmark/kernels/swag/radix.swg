const N = 4000000

struct Item
{
    key, value: u32
}

var g_Items:  [N] Item
var g_Spare:  [N] Item
var g_Counts: [4] [256] u32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func sort(items, spare: [..] Item)
{
    var from = items
    var into = spare
    Swag.memset(cast(*u8, ref g_Counts), 0, #sizeof(#typeof(g_Counts)))
    for ref it in from
    {
        for p in 4_u32
        {
            g_Counts[p][(it.key >> (p * 8)) & 255] += 1
        }
    }

    for p in 4_u32
    {
        var sum: u32
        for d in 256
        {
            let count = g_Counts[p][d]
            g_Counts[p][d] = sum
            sum += count
        }

        for ref it in from
        {
            let d = (it.key >> (p * 8)) & 255
            into[g_Counts[p][d]] = it
            g_Counts[p][d]       += 1
        }

        let old = from
        from = into
        into = old
    }
}

#main
{
    var sum: u64
    for _ in 5
    {
        for ref it, i in g_Items
        {
            let high = next()
            it.key   = (high << 12) ^ next()
            it.value = cast(u32, i)
        }

        sort(g_Items, g_Spare)
        for ref it in g_Items
        {
            sum = sum * #wrap 31 + #wrap (it.key ^ it.value)
        }
    }

    Swag.print(sum, "\n")
}
