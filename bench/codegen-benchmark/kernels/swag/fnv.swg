const N = 200000000

var g_B: [N] u8

#main
{
    var s = 1_u32
    for i in N
    {
        s      = s * #wrap 1664525 + #wrap 1013904223
        g_B[i] = cast(u8, s >> 24)
    }

    var h = 1469598103934665603_u64
    for _ in 3
    {
        for i in N
        {
            h = h ^ cast(u64, g_B[i])
            h = h * #wrap 1099511628211
        }
    }

    Swag.print(h, "\n")
}
