const N = 16384

var g_Re0: [N] f32
var g_Im0: [N] f32
var g_Re:  [N] f32
var g_Im:  [N] f32

#main
{
    for i in N
    {
        g_Re0[i] = cast(f32, i % 4)
        g_Im0[i] = cast(f32, (i + 1) % 3)
    }

    var s = 0.0_f64
    for _ in 3000
    {
        for i in N
        {
            g_Re[i] += g_Re0[i]
            g_Im[i] += g_Im0[i]
        }

        for _ in 8
        {
            for i in N
            {
                let a = g_Re[i]
                let b = g_Im[i]
                g_Re[i] = a * 0.5 - b * 0.25
                g_Im[i] = a * 0.25 + b * 0.5
            }
        }

        s += cast(f64, g_Re[7]) + cast(f64, g_Im[N - 1])
    }

    for i in N
    {
        s += cast(f64, g_Re[i]) + cast(f64, g_Im[i])
    }

    Swag.print(s, "\n")
}
