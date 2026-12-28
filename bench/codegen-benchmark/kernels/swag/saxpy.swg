const N = 1000000

var g_X: [N] f32
var g_Y: [N] f32

#main
{
    for i in N
    {
        g_X[i] = cast(f32, i % 4)
    }

    for _ in 2000
    {
        for i in N
        {
            g_Y[i] = g_Y[i] + 0.5 * g_X[i]
        }
    }

    var s = 0.0_f64
    for i in N
    {
        s += cast(f64, g_Y[i])
    }

    Swag.print(s, "\n")
}
