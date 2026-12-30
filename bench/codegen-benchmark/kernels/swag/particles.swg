const N = 1000

struct V
{
    x, y, z: f32
}

var g_Pos: [N] V
var g_Vel: [N] V

func add(a, b: V)->V
{
    return V{a.x + b.x, a.y + b.y, a.z + b.z}
}

func mul(a: V, s: f32)->V
{
    return V{a.x * s, a.y * s, a.z * s}
}

#main
{
    for i in N
    {
        g_Pos[i] = V{cast(f32, i % 10), cast(f32, i % 7), cast(f32, i % 3)}
    }

    for _ in 20000
    {
        for i in N
        {
            let acc = mul(g_Pos[i], -0.01)
            g_Vel[i] = add(g_Vel[i], mul(acc, 0.01))
            g_Pos[i] = add(g_Pos[i], mul(g_Vel[i], 0.01))
        }
    }

    var t = 0.0_f64
    for i in N
    {
        t += cast(f64, g_Pos[i].x + g_Pos[i].y + g_Pos[i].z)
    }

    Swag.print(cast(s64, Swag.round(10.0 * t)), "\n")
}
