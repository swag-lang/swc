const N = 16384

var g_A: [N] u8
var g_B: [N] u8
var g_C: [N] u8

#main
{
    for i in N
    {
        g_A[i] = cast(u8, cast(u64, i) * 2654435761 % 251)
        g_B[i] = cast(u8, cast(u64, i) * 40503 % 241)
    }

    var s = 0_u64
    for r in 40000
    {
        let k = cast #wrap(u8, r)
        for i in N
        {
            g_C[i] = (((g_C[i] + #wrap g_A[i]) ^ k) + #wrap g_B[i]) - #wrap 0x21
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
