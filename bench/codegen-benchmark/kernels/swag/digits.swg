const N     = 1000000
const Pairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

var g_Values: [N] u64
var g_Text:   [N * 21] u8
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func put(at, value: u64)->u64
{
    var n = 1_u64
    var y = value
    while y >= 10
    {
        y /= 10
        n += 1
    }

    let end = at + n
    var q   = end
    var x   = value
    while x >= 100
    {
        let two = (x % 100) * 2
        x             /= 100
        q             -= 2
        g_Text[q + 1] = Pairs[two + 1]
        g_Text[q]     = Pairs[two]
    }

    if x >= 10
    {
        g_Text[q - 1] = Pairs[x * 2 + 1]
        g_Text[q - 2] = Pairs[x * 2]
    }
    else
    {
        g_Text[q - 1] = cast(u8, '0' + x)
    }

    return end
}

#main
{
    for i in N
    {
        let high   = cast(u64, next()) << 40
        let middle = cast(u64, next()) << 20
        let x      = high | middle | next()
        g_Values[i] = x >> (next() % 64)
    }

    var sum  = 0_u64
    var size = 0_u64
    for round in 6
    {
        var end = 0_u64
        for x in g_Values
        {
            end         = put(end, x)
            g_Text[end] = '\n'
            end         += 1
        }

        size += end
        var p = 0_u64
        while p < end
        {
            var x = 0_u64
            while g_Text[p] >= '0' and g_Text[p] <= '9'
            {
                x = x * 10 + (g_Text[p] - '0')
                p += 1
            }

            sum = sum * #wrap 31 + #wrap x
            p   += 1
        }

        g_Values[round * 1000] ^= 0xFFFF
    }

    Swag.print(size, " ", sum, "\n")
}
