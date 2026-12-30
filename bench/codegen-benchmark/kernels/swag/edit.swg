const N = 14000_u32

var g_A:    [N] u8
var g_B:    [N] u8
var g_Row:  [N + 1] u32
var g_Seed: u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

#main
{
    for i in N
    {
        g_A[i] = cast(u8, next() >> 5 & 3)
    }

    var k = 0_u32
    for i in N
    {
        let v = next() >> 5 & 31
        g_B[i] = v < 4 ? cast(u8, v) : g_A[k % N]
        k      += v == 4 ? 2 : v == 5 ? 0 : 1
    }

    for j in N + 1
    {
        g_Row[j] = j
    }

    var sum = 0_u64
    for i in 1 to N
    {
        var corner = g_Row[0]
        g_Row[0] = i
        for j in 1 to N
        {
            let up     = g_Row[j]
            let change = corner + (g_A[i - 1] != g_B[j - 1] ? 1 : 0)
            g_Row[j] = Swag.min(change, Swag.min(up, g_Row[j - 1]) + 1)
            corner   = up
        }

        sum += g_Row[N]
    }

    Swag.print(g_Row[N], " ", sum, "\n")
}
