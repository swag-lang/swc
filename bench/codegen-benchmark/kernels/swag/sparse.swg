const N   = 60000
const Per = 8

var g_Values:  [N * (Per * 2 + 1)] f64
var g_Columns: [N * (Per * 2 + 1)] s32
var g_Starts:  [N + 1] s32
var g_X:       [N] f64
var g_R:       [N] f64
var g_P:       [N] f64
var g_Q:       [N] f64
var g_Seed:    u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func multiply(out: [*] f64, from: [*] const f64)
{
    for i in N
    {
        var sum = 0.0_f64
        var k   = g_Starts[i]
        while k < g_Starts[i + 1]
        {
            sum += g_Values[k] * from[g_Columns[k]]
            k   += 1
        }

        out[i] = sum
    }
}

func dot(a, b: [*] const f64)->f64
{
    var sum = 0.0_f64
    for i in N
    {
        sum += a[i] * b[i]
    }

    return sum
}

#main
{
    // Each place touches the ones at fixed distances on both sides, so the matrix is symmetric.
    var far:   [Per] s64
    var count: s64
    for i in Per
    {
        far[i] = 1 + cast(s64, i) * 37 + cast(s64, next() % 300) * cast(s64, i)
    }

    var i = 0_s64
    while i < N
    {
        g_Starts[i] = cast(s32, count)
        var k = Per - 1
        while k >= 0
        {
            if i >= far[k]
            {
                g_Values[count]  = -1.0 / cast(f64, k + 1)
                g_Columns[count] = cast(s32, i - far[k])
                count += 1
            }

            k -= 1
        }

        g_Values[count]  = 5.6
        g_Columns[count] = cast(s32, i)
        count += 1
        for k in Per
        {
            if i + far[k] < N
            {
                g_Values[count]  = -1.0 / cast(f64, k + 1)
                g_Columns[count] = cast(s32, i + far[k])
                count += 1
            }
        }

        i += 1
    }

    g_Starts[N] = cast(s32, count)
    var total = 0.0_f64
    for _ in 4
    {
        for i in N
        {
            g_X[i] = 0
            g_R[i] = cast(f64, next() % 1000) * 0.001
            g_P[i] = g_R[i]
        }

        var before = dot(ref g_R[0], ref g_R[0])
        for _ in 50
        {
            multiply(ref g_Q[0], ref g_P[0])
            let a = before / dot(ref g_P[0], ref g_Q[0])
            for i in N
            {
                g_X[i] += a * g_P[i]
                g_R[i] -= a * g_Q[i]
            }

            let after = dot(ref g_R[0], ref g_R[0])
            let b     = after / before
            for i in N
            {
                g_P[i] = g_R[i] + b * g_P[i]
            }

            before = after
        }

        total += Swag.sqrt(dot(ref g_X[0], ref g_X[0]))
    }

    Swag.print(count, " ", cast(s64, total * 100 + 0.5), "\n")
}
