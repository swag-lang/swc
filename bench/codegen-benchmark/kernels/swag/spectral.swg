const N = 3000

var g_U: [N] f64
var g_V: [N] f64
var g_T: [N] f64

func evalA(i, j: s64)->f64
{
    return 1.0 / cast(f64, (((i + j) * (i + j + 1)) >> 1) + i + 1)
}

func mulAv(x: [..] const f64, y: [..] f64)
{
    for i in N
    {
        var s = 0.0_f64
        for j in N
        {
            s += evalA(cast(s64, i), cast(s64, j)) * x[j]
        }

        y[i] = s
    }
}

func mulAtv(x: [..] const f64, y: [..] f64)
{
    for i in N
    {
        var s = 0.0_f64
        for j in N
        {
            s += evalA(cast(s64, j), cast(s64, i)) * x[j]
        }

        y[i] = s
    }
}

#main
{
    for i in N
    {
        g_U[i] = 1.0
    }

    for _ in 10
    {
        mulAv(g_U, g_T)
        mulAtv(g_T, g_V)
        mulAv(g_V, g_T)
        mulAtv(g_T, g_U)
    }

    var vbv = 0.0_f64
    var vv  = 0.0_f64
    for i in N
    {
        vbv += g_U[i] * g_V[i]
        vv  += g_V[i] * g_V[i]
    }

    Swag.print(Swag.sqrt(vbv / vv), "\n")
}
