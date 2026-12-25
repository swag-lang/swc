const N = 1024

var g_A:  [N * N] f32
var g_Bt: [N * N] f32
var g_C:  [N * N] f32

#main
{
    for i in N * N
    {
        g_A[i]  = cast(f32, i % 7) * 0.5
        g_Bt[i] = cast(f32, i % 5) * 0.25
    }

    for i in N
    {
        for j in N
        {
            var s = 0.0_f32
            for k in N
            {
                s += g_A[i * N + k] * g_Bt[j * N + k]
            }

            g_C[i * N + j] = s
        }
    }

    var t = 0.0_f64
    for i in N * N
    {
        t += cast(f64, g_C[i])
    }

    Swag.print(t, "\n")
}
