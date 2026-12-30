const W = 1024
const H = 768

struct Point
{
    x, y, z: f32
}

struct Triangle
{
    a, b, c: Point
    color:   u32
}

var g_Depth: [W * H] f32
var g_Color: [W * H] u32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

// In sixteenths, for the edges to be exact.
func number(limit: u32)->f32 => cast(f32, cast(s32, next() % (limit * 16))) * 0.0625

func edge(a, b: Point, x, y: f32)->f32 => (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x)

func draw(t: Triangle)->s64
{
    let a    = t.a
    var b    = t.b
    var c    = t.c
    var area = edge(a, b, c.x, c.y)
    if area == 0
    {
        return 0
    }

    if area < 0
    {
        let s = b
        b    = c
        c    = s
        area = -area
    }

    let x0    = cast(s32, Swag.max(0.0_f32, Swag.min(a.x, Swag.min(b.x, c.x))))
    let x1    = cast(s32, Swag.min(cast(f32, W - 1), Swag.max(a.x, Swag.max(b.x, c.x))))
    let y0    = cast(s32, Swag.max(0.0_f32, Swag.min(a.y, Swag.min(b.y, c.y))))
    let y1    = cast(s32, Swag.min(cast(f32, H - 1), Swag.max(a.y, Swag.max(b.y, c.y))))
    let scale = 1 / area
    var drawn = 0_s64
    for y in y0 until y1 + 1
    {
        for x in x0 until x1 + 1
        {
            let px = cast(f32, x) + 0.5
            let py = cast(f32, y) + 0.5
            let u  = edge(b, c, px, py)
            let v  = edge(c, a, px, py)
            let w  = edge(a, b, px, py)
            if u < 0 or v < 0 or w < 0
            {
                continue
            }

            let z  = (u * a.z + v * b.z + w * c.z) * scale
            let at = cast(s64, y) * W + x
            if z < g_Depth[at]
            {
                g_Depth[at] = z
                g_Color[at] = t.color + cast(u32, cast(s32, u * scale * 63))
                drawn       += 1
            }
        }
    }

    return drawn
}

#main
{
    var drawn = 0_s64
    var sum   = 0_u64
    for _ in 6
    {
        for i in W * H
        {
            g_Depth[i] = 1e9
            g_Color[i] = 0
        }

        for _ in 6000
        {
            let size = 10 + next() % 90
            let x    = number(W)
            let y    = number(H)
            let z    = number(100)
            let bx   = number(size)
            let by   = number(size)
            let bz   = number(10)
            let cx   = number(size)
            let cy   = number(size)
            let cz   = number(10)
            drawn += draw(Triangle{{x, y, z}, {x + bx, y + by, z + bz}, {x - cx, y + cy, z + cz}, next() & 0xC0C0C0})
        }

        for i in W * H
        {
            sum = sum * #wrap 31 + #wrap g_Color[i]
        }
    }

    Swag.print(drawn, " ", sum, "\n")
}
