const W = 1024
const H = 1024

var g_Order:  [512] u8
var g_Height: [W * H] f32
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func fade(t: f32)->f32 => t * t * t * (t * (t * 6 - 15) + 10)

func mix(a, b, t: f32)->f32 => a + t * (b - a)

func slope(hash: u8, x, y: f32)->f32
{
    let h = hash & 7
    let u = h < 4 ? x : y
    let v = h < 4 ? y : x
    return ((h & 1) != 0 ? -u : u) + ((h & 2) != 0 ? -2 * v : 2 * v)
}

func noise(x, y: f32)->f32
{
    let fx = Swag.floor(x)
    let fy = Swag.floor(y)
    let cx = cast(s32, fx) & 255
    let cy = cast(s32, fy) & 255
    let dx = x - fx
    let dy = y - fy
    let u  = fade(dx)
    let v  = fade(dy)
    let a  = cast(s32, g_Order[cx]) + cy
    let b  = cast(s32, g_Order[cx + 1]) + cy
    return mix(mix(slope(g_Order[a], dx, dy), slope(g_Order[b], dx - 1, dy), u), mix(slope(g_Order[a + 1], dx, dy - 1), slope(g_Order[b + 1], dx - 1, dy - 1), u), v)
}

#main
{
    for i in 256
    {
        g_Order[i] = cast(u8, i)
    }

    var last = 255_u32
    while last > 0
    {
        let k = next() % (last + 1)
        let t = g_Order[last]
        g_Order[last] = g_Order[k]
        g_Order[k]    = t
        last          -= 1
    }

    for i in 256
    {
        g_Order[i + 256] = g_Order[i]
    }

    for y in H
    {
        for x in W
        {
            var sum   = 0.0_f32
            var size  = 1.0_f32
            var scale = 0.0078125_f32
            for _ in 6
            {
                sum   += noise(cast(f32, cast(s32, x) - 300) * scale + 0.37, cast(f32, cast(s32, y) - 500) * scale + 0.71) * size
                size  *= 0.5
                scale *= 2
            }

            g_Height[y * W + x] = sum
        }
    }

    var total = 0.0_f64
    var high  = 0_s64
    for i in W * H
    {
        total += g_Height[i] * g_Height[i]
        if g_Height[i] > 0
        {
            high += 1
        }
    }

    Swag.print(cast(s64, total / 1000), " ", high / 1000, "\n")
}
