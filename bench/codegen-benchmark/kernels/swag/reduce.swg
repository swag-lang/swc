const N = 16384

var g_A: [N] s32
var g_B: [N] u32

#main
{
    for i in N
    {
        g_A[i] = cast(s32, cast(u32, cast(u64, i) * 2654435761 % 1000003)) - 500000
        g_B[i] = cast(u32, cast(u64, i) * 40503 % 65521)
    }

    var s = 0_u64
    for r in 20000
    {
        var sum = 0_u32
        var lo  = g_A[0]
        var hi  = g_A[0]
        var top = 0_u32
        let k   = cast #bit(s32, cast #wrap(u32, s) & 0xFFFF)
        let ku  = cast #wrap(u32, s >> 16) & 0xFFFF
        for i in N
        {
            let v = g_A[i] ^ k
            sum += #wrap cast #bit(u32, v)
            if v < lo
            {
                lo = v
            }

            if v > hi
            {
                hi = v
            }

            let u = g_B[i] ^ ku
            if u > top
            {
                top = u
            }
        }

        s += cast(u64, sum) + cast(u64, cast #bit(u32, lo)) + cast(u64, cast #bit(u32, hi)) + cast(u64, top)
        g_A[r & 63] = cast(s32, r)
    }

    Swag.print(s, "\n")
}
