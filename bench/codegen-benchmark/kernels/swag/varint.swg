const N = 2000000

var g_Values: [N] u64
var g_Packed: [N * 10] u8
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func put(at, value: u64)->u64
{
    var end = at
    var x   = value
    while x >= 128
    {
        g_Packed[end] = cast #wrap(u8, x | 128)
        end += 1
        x   >>= 7
    }

    g_Packed[end] = cast(u8, x)
    return end + 1
}

func get(at: *u64)->u64
{
    var from  = deref at
    var value = 0_u64
    var shift = 0_u32
    while g_Packed[from] & 128
    {
        value |= cast(u64, g_Packed[from] & 127) << shift
        from  += 1
        shift += 7
    }

    value    |= cast(u64, g_Packed[from]) << shift
    deref at = from + 1
    return value
}

#main
{
    for i in N
    {
        let high = cast(u64, next()) << 24
        let x    = high | next()
        g_Values[i] = x >> (next() % 48)
    }

    var sum  = 0_u64
    var size = 0_u64
    for round in 10
    {
        // A difference with the value before, whose sign goes in its lowest bit.
        var end  = 0_u64
        var last = 0_s64
        for value in g_Values
        {
            let d = cast(s64, value) - last
            last = cast(s64, value)
            end  = put(end, (cast #bit(u64, d) << 1) ^ cast #bit(u64, d >> 63))
        }

        size += end
        last = 0
        var at = 0_u64
        while at < end
        {
            let x = get(ref at)
            last += cast #bit(s64, (x >> 1) ^ (0 - #wrap (x & 1)))
            sum  = sum * #wrap 31 + #wrap cast #bit(u64, last)
        }

        g_Values[round * 1000] ^= 0xFFFF
    }

    Swag.print(size, " ", sum, "\n")
}
