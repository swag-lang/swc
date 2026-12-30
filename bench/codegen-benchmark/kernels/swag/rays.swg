const Width  = 800
const Height = 600
const Balls  = 12

struct V
{
    x, y, z: f64
}

struct Ball
{
    center: V
    radius: f64
    color:  V
    shine:  f64
}

struct Hit
{
    index: s32
    t:     f64
}

var g_Balls: [Balls] Ball

func add(a, b: V)->V        => V{a.x + b.x, a.y + b.y, a.z + b.z}
func sub(a, b: V)->V        => V{a.x - b.x, a.y - b.y, a.z - b.z}
func scale(a: V, s: f64)->V => V{a.x * s, a.y * s, a.z * s}
func dot(a, b: V)->f64      => a.x * b.x + a.y * b.y + a.z * b.z
func unit(a: V)->V          => scale(a, 1.0 / Swag.sqrt(dot(a, a)))

func trace(from, along: V)->Hit
{
    var hit = Hit{-1, 1e30}
    for i in Balls
    {
        let ball = ref g_Balls[i]
        let away = sub(ball.center, from)
        let b    = dot(away, along)
        let d    = b * b - dot(away, away) + ball.radius * ball.radius
        if d < 0
        {
            continue
        }

        let root = Swag.sqrt(d)
        var t    = b - root
        if t < 1e-4
        {
            t = b + root
        }

        if t >= 1e-4 and t < hit.t
        {
            hit.index = i
            hit.t     = t
        }
    }

    return hit
}

func shade(from, along: V, depth: s32)->V
{
    let hit = trace(from, along)
    if hit.index < 0
    {
        let k = 0.5 * (along.y + 1.0)
        return V{1.0 - 0.5 * k, 1.0 - 0.3 * k, 1.0}
    }

    let ball   = ref g_Balls[hit.index]
    let light  = unit(V{1.0, 2.0, -1.5})
    let place  = add(from, scale(along, hit.t))
    let normal = scale(sub(place, ball.center), 1.0 / ball.radius)
    var lit    = dot(normal, light)
    if lit < 0 or trace(place, light).index >= 0
    {
        lit = 0
    }

    var color = scale(ball.color, 0.1 + 0.9 * lit)
    if depth < 5 and ball.shine > 0
    {
        let away = sub(along, scale(normal, 2.0 * dot(along, normal)))
        color = add(scale(color, 1.0 - ball.shine), scale(shade(place, unit(away), depth + 1), ball.shine))
    }

    return color
}

func level(c: f64)->s64 => c >= 1.0 ? 255 : cast(s64, c * 255.0)

#main
{
    for i in Balls - 1
    {
        g_Balls[i] = Ball{
            center: V{cast(f64, i % 4) * 1.5 - 2.2, cast(f64, i / 4) * 1.2 - 0.6, 4.0 + cast(f64, i % 3) * 1.1},
            radius: 0.6,
            color: V{0.3 + 0.2 * cast(f64, i % 4), 0.9 - 0.2 * cast(f64, i % 3), 0.4 + 0.1 * cast(f64, i % 5)},
            shine: 0.15 * cast(f64, i % 5)}
    }

    g_Balls[Balls - 1] = Ball{V{0, -1001.2, 4}, 1000, V{0.7, 0.7, 0.6}, 0.2}

    var sum = 0_s64
    for y in Height
    {
        for x in Width
        {
            for s in 4
            {
                let px = (cast(f64, x) + cast(f64, s & 1) * 0.5 - Width / 2) / Height
                let py = (cast(f64, Height / 2 - y) - cast(f64, s >> 1) * 0.5) / Height
                let c  = shade(V{0, 0.3, -2}, unit(V{px, py, 1.0}), 0)
                sum += level(c.x) + level(c.y) + level(c.z)
            }
        }
    }

    Swag.print(cast(s64, Swag.round(10000.0 * cast(f64, sum) / (Width * Height * 12))), "\n")
}
