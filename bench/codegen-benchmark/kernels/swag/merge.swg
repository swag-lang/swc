const N = 1000000

struct Item
{
    key:    u32
    value:  u32
    weight: f32
}

var g_Items: [N] Item
var g_Other: [N] Item
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func sort(a, b: [*] Item, n: s64)
{
    if n <= 12
    {
        var i = 1_s64
        while i < n
        {
            let x = a[i]
            var j = i
            while j > 0 and x.key < a[j - 1].key
            {
                a[j] = a[j - 1]
                j    -= 1
            }

            a[j] = x
            i    += 1
        }

        return
    }

    let half = n / 2
    sort(a, b, half)
    sort(a + half, b, n - half)
    if a[half - 1].key <= a[half].key
    {
        return
    }

    for i in half
    {
        b[i] = a[i]
    }

    var i = 0_s64
    var j = half
    var k = 0_s64
    while i < half and j < n
    {
        if a[j].key < b[i].key
        {
            a[k] = a[j]
            j    += 1
        }
        else
        {
            a[k] = b[i]
            i    += 1
        }

        k += 1
    }

    while i < half
    {
        a[k] = b[i]
        k    += 1
        i    += 1
    }
}

#main
{
    var sum = 0_u64
    for _ in 4
    {
        for i in N
        {
            g_Items[i].key    = next() % 100000
            g_Items[i].value  = cast(u32, i)
            g_Items[i].weight = cast(f32, i & 255)
        }

        sort(ref g_Items[0], ref g_Other[0], N)
        for i in N
        {
            sum = sum * #wrap 31 + #wrap cast(u64, g_Items[i].key) * 7 + #wrap g_Items[i].value + #wrap cast(u64, g_Items[i].weight)
        }
    }

    Swag.print(sum, "\n")
}
