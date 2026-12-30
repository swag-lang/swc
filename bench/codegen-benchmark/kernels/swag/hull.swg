const N      = 200000
const Rounds = 6

struct P
{
    x, y: f64
}

var g_Points: [N] P
var g_Hull:   [N + 1] P
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func coordinate()->f64     => cast(f64, cast(s32, next() % 200001)) - 100000
func before(a, b: P)->bool => a.x < b.x or (a.x == b.x and a.y < b.y)
func turn(o, a, b: P)->f64 => (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)

func sift(first, size: s32)
{
    var from = first
    let held = g_Points[from]
    for
    {
        var kid = from * 2 + 1
        if kid >= size
        {
            break
        }

        if kid + 1 < size and before(g_Points[kid], g_Points[kid + 1])
        {
            kid += 1
        }

        if not before(held, g_Points[kid])
        {
            break
        }

        g_Points[from] = g_Points[kid]
        from = kid
    }

    g_Points[from] = held
}

func sort()
{
    var i = cast(s32, N / 2 - 1)
    while i >= 0
    {
        sift(i, N)
        i -= 1
    }

    i = N - 1
    while i > 0
    {
        let t = g_Points[0]
        g_Points[0] = g_Points[i]
        g_Points[i] = t
        sift(0, i)
        i -= 1
    }
}

#main
{
    var area    = 0.0_f64
    var corners = 0_s64
    for _ in Rounds
    {
        for i in N
        {
            var x, y: f64
            for
            {
                x = coordinate()
                y = coordinate()
                if x * x + y * y <= 1e10
                {
                    break
                }
            }

            g_Points[i] = P{x, y}
        }

        sort()
        var size = 0_s32
        for i in N
        {
            while size >= 2 and turn(g_Hull[size - 2], g_Hull[size - 1], g_Points[i]) <= 0
            {
                size -= 1
            }

            g_Hull[size] = g_Points[i]
            size         += 1
        }

        let low = size + 1
        var i   = cast(s32, N - 2)
        while i >= 0
        {
            while size >= low and turn(g_Hull[size - 2], g_Hull[size - 1], g_Points[i]) <= 0
            {
                size -= 1
            }

            g_Hull[size] = g_Points[i]
            size         += 1
            i            -= 1
        }

        for k in size - 1
        {
            area += g_Hull[k].x * g_Hull[k + 1].y - g_Hull[k + 1].x * g_Hull[k].y
        }

        corners += size - 1
    }

    Swag.print(corners, " ", cast(s64, Swag.floor(area / 2e6 + 0.5)), "\n")
}
