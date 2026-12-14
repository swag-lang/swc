const N = 1024

var g_A: [N * N] f32
var g_B: [N * N] f32
var g_C: [N * N] f32

#main
{
    for i in N * N
    {
        g_A[i] = cast(f32, i % 7) * 0.5
        g_B[i] = cast(f32, i % 5) * 0.25
    }

    for i in N
    {
        for k in N
        {
            let s = g_A[i * N + k]
            for j in N
            {
                g_C[i * N + j] += s * g_B[k * N + j]
            }
        }
    }

    var t = 0.0_f64
    for i in N * N
    {
        t += cast(f64, g_C[i])
    }

    Swag.print(t, "\n")
}
