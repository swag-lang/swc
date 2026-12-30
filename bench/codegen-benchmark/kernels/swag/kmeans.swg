const N = 200000
const D = 8
const K = 16

var g_Points:  [N] [D] f64
var g_Centers: [K] [D] f64
var g_Sums:    [K] [D] f64
var g_Counts:  [K] s64
var g_Group:   [N] s32
var g_Seed:    u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func distance(a, b: [..] const f64)->f64
{
    var s = 0.0_f64
    for i in D
    {
        let d = a[i] - b[i]
        s += d * d
    }

    return s
}

#main
{
    for i in N
    {
        let home = cast(s64, next() % 23)
        for d in D
        {
            g_Points[i][d] = cast(f64, (home * (cast(s64, d) + 3)) % 29) * 8 + cast(f64, next() % 1000) * 0.03125
        }
    }

    for k in K
    {
        for d in D
        {
            g_Centers[k][d] = g_Points[k * 1000][d]
        }
    }

    var moved  = 0_s64
    var rounds = 0_s32
    var total  = 0.0_f64
    while rounds < 30
    {
        for k in K
        {
            g_Counts[k] = 0
            for d in D
            {
                g_Sums[k][d] = 0
            }
        }

        var changes = 0_s64
        total = 0
        for i in N
        {
            var best  = 0_s32
            var least = distance(g_Points[i], g_Centers[0])
            for k in 1_s32 until K
            {
                let s = distance(g_Points[i], g_Centers[k])
                if s < least
                {
                    least = s
                    best  = k
                }
            }

            if g_Group[i] != best
            {
                g_Group[i] = best
                changes    += 1
            }

            g_Counts[best] += 1
            total += least
            for d in D
            {
                g_Sums[best][d] += g_Points[i][d]
            }
        }

        for k in K where g_Counts[k] != 0
        {
            for d in D
            {
                g_Centers[k][d] = g_Sums[k][d] / cast(f64, g_Counts[k])
            }
        }

        moved += changes
        if changes == 0
        {
            break
        }

        rounds += 1
    }

    var sum = 0_u64
    for i in N
    {
        sum = sum * #wrap 31 + #wrap cast(u64, g_Group[i])
    }

    Swag.print(rounds, " ", moved, " ", cast(s64, total / 1000), " ", sum, "\n")
}
