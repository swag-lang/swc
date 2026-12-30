const N   = 900
const Far = 1000000

var g_Dist: [N] [N] s32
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
            g_Dist[i][j] = i == j ? 0 : next() % 16 == 0 ? cast(s32, 1 + next() % 1000) : Far
        }
    }

    for k in N
    {
        for i in N
        {
            let d = g_Dist[i][k]
            if d == Far
            {
                continue
            }

            for j in N
            {
                if d + g_Dist[k][j] < g_Dist[i][j]
                {
                    g_Dist[i][j] = d + g_Dist[k][j]
                }
            }
        }
    }

    var sum:  s64
    var most: s32
    for i in N
    {
        for j in N
        {
            sum += g_Dist[i][j]
            if g_Dist[i][j] > most
            {
                most = g_Dist[i][j]
            }
        }
    }

    Swag.print(sum, " ", most, "\n")
}
