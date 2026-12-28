const N = 1024

var g_Now:    [N] [N] f32
var g_Before: [N] [N] f32
var g_After:  [N] [N] f32

#main
{
    g_Now[N / 2][N / 2] = 1000
    g_Now[N / 3][N / 4] = 500
    g_Before = g_Now
    for _ in 300
    {
        for y in 1 until N - 1
        {
            for x in 1 until N - 1
            {
                let sum = g_Now[y - 1][x] + g_Now[y + 1][x] + g_Now[y][x - 1] + g_Now[y][x + 1] - 4 * g_Now[y][x]
                g_After[y][x] = (2 * g_Now[y][x] - g_Before[y][x] + 0.25 * sum) * 0.999
            }
        }

        g_Before = g_Now
        g_Now    = g_After
    }

    var total: f64
    for y in N
    {
        for x in N
        {
            total += g_Now[y][x] * g_Now[y][x]
        }
    }

    Swag.print(cast(s64, total * 100), "\n")
}
