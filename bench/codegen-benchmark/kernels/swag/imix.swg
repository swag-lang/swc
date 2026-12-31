const N = 16384

var g_A: [N] u32
var g_B: [N] u32
var g_C: [N] u32

#main
{
    for i in N
    {
        g_A[i] = cast(u32, cast(u64, i) * 2654435761 % 1000003)
        g_B[i] = cast(u32, cast(u64, i) * 40503 % 65521)
    }

    var s = 0_u64
    for _ in 20000
    {
        for i in N
        {
            let x = g_A[i] + (g_C[i] & 0xFFFFF)
            g_C[i] = ((x * 3 + g_B[i]) ^ (x >> 3)) - g_B[i]
        }

        s      += cast(u64, g_C[7]) + cast(u64, g_C[N - 1])
        g_A[0] = g_C[1]
    }

    for i in N
    {
        s += cast(u64, g_C[i])
    }

    Swag.print(s, "\n")
}
