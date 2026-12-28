const W = 96
const H = 96

struct Vec
{
    x, y, z: f32
}

struct Knot
{
    at, old: Vec
    weight:  f32
}

struct Link
{
    a, b:   s32
    length: f32
}

var g_Knots: [W * H] Knot
var g_Links: [W * H * 4] Link
var g_Count: u64

func join(a, b: u64, length: f32)
{
    g_Links[g_Count] = Link{cast(s32, a), cast(s32, b), length}
    g_Count += 1
}

#main
{
    for y in H
    {
        for x in W
        {
            let k = ref g_Knots[y * W + x]
            k.at     = Vec{cast(f32, x) * 0.1, 0, cast(f32, y) * 0.1}
            k.old    = k.at
            k.weight = y == 0 and x % 8 == 0 ? 0 : 1
            if x > 0
            {
                join(y * W + x - 1, y * W + x, 0.1)
            }

            if y > 0
            {
                join(y * W - W + x, y * W + x, 0.1)
            }

            if x > 0 and y > 0
            {
                join(y * W - W + x - 1, y * W + x, 0.14142136)
                join(y * W - W + x, y * W + x - 1, 0.14142136)
            }
        }
    }

    for _ in 100
    {
        // Each knot goes on, and falls.
        for i in W * H
        {
            let k = ref g_Knots[i]
            if k.weight == 0
            {
                continue
            }

            let old = k.at
            k.at.x += (k.at.x - k.old.x) * 0.99
            k.at.y += (k.at.y - k.old.y) * 0.99 - 0.002
            k.at.z += (k.at.z - k.old.z) * 0.99
            k.old  = old
        }

        for _ in 8
        {
            for i in g_Count
            {
                let a      = ref g_Knots[g_Links[i].a]
                let b      = ref g_Knots[g_Links[i].b]
                let dx     = b.at.x - a.at.x
                let dy     = b.at.y - a.at.y
                let dz     = b.at.z - a.at.z
                let length = Swag.sqrt(dx * dx + dy * dy + dz * dz)
                let weight = a.weight + b.weight
                if weight == 0 or length == 0
                {
                    continue
                }

                let push = (length - g_Links[i].length) / (length * weight)
                let pa   = push * a.weight
                let pb   = push * b.weight
                a.at.x += dx * pa
                a.at.y += dy * pa
                a.at.z += dz * pa
                b.at.x -= dx * pb
                b.at.y -= dy * pb
                b.at.z -= dz * pb
            }
        }

        // A ball stops the knots.
        for i in W * H
        {
            let p   = ref g_Knots[i].at
            let dx  = p.x - 4.8
            let dy  = p.y + 3
            let dz  = p.z - 4
            let far = dx * dx + dy * dy + dz * dz
            if far < 4 and g_Knots[i].weight > 0
            {
                let scale = 2 / Swag.sqrt(far)
                p.x = 4.8 + dx * scale
                p.y = -3 + dy * scale
                p.z = 4 + dz * scale
            }
        }
    }

    var low = 0_f64
    for i in W * H
    {
        low += cast(f64, g_Knots[i].at.y)
    }

    Swag.print(g_Count, " ", cast(s64, -low / (W * H) * 10 + 0.5), "\n")
}
