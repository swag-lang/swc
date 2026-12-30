const N = 1000_s64

var g_M:    [N] [N] f64
var g_B:    [N] f64
var g_X:    [N] f64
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
        for j in N
        {
            g_M[i][j] = cast(f64, next()) / 16777216.0 - 0.5
            g_B[i]    += g_M[i][j]
        }
    }

    var h = 0_u64
    for k in N
    {
        var p = k
        for i in k + 1 until N where Swag.abs(g_M[i][k]) > Swag.abs(g_M[p][k])
        {
            p = i
        }

        h = h * #wrap 31 + #wrap cast(u64, p)
        if p != k
        {
            for j in k until N
            {
                let t = g_M[k][j]
                g_M[k][j] = g_M[p][j]
                g_M[p][j] = t
            }

            let t = g_B[k]
            g_B[k] = g_B[p]
            g_B[p] = t
        }

        for i in k + 1 until N
        {
            let f = g_M[i][k] / g_M[k][k]
            for j in k until N
            {
                g_M[i][j] -= f * g_M[k][j]
            }

            g_B[i] -= f * g_B[k]
        }
    }

    var i = N
    while i > 0
    {
        i -= 1
        var s = g_B[i]
        for j in i + 1 until N
        {
            s -= g_M[i][j] * g_X[j]
        }

        g_X[i] = s / g_M[i][i]
    }

    var right = 0_s64
    for k in N
    {
        right += Swag.abs(g_X[k] - 1) < 1e-6 ? 1 : 0
    }

    Swag.print(h, " ", right, "\n")
}
