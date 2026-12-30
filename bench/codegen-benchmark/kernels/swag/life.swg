const W = 1024
const H = 768

alias Grid = [H + 2] [W + 2] u8

var g_One:  Grid
var g_Two:  Grid
var g_Seed: u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func turn(source: Grid, target: *Grid)
{
    for y in 1 to H
    {
        let a:   [..] const u8 = source[y - 1]
        let b:   [..] const u8 = source[y]
        let c:   [..] const u8 = source[y + 1]
        let out: [..] u8       = (deref target)[y]
        for x in 1 to W
        {
            let n = a[x - 1] + a[x] + a[x + 1] + b[x - 1] + b[x + 1] + c[x - 1] + c[x] + c[x + 1]
            out[x] = n == 3 or n == 2 and b[x] != 0 ? 1 : 0
        }
    }
}

#main
{
    for y in 1 to H
    {
        for x in 1 to W
        {
            g_One[y][x] = cast(u8, next() >> 5 & 1)
        }
    }

    for _ in 100
    {
        turn(g_One, ref g_Two)
        turn(g_Two, ref g_One)
    }

    var count = 0_s64
    var h     = 2166136261_u32
    for y in 1 to H
    {
        for x in 1 to W
        {
            count += g_One[y][x]
            h     = (h ^ g_One[y][x]) * #wrap 16777619
        }
    }

    Swag.print(count, " ", h, "\n")
}
