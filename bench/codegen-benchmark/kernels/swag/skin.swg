const N     = 40000
const Bones = 64

struct Matrix
{
    m: [3][4] f32
}

struct Vec
{
    x, y, z: f32
}

struct Vertex
{
    at, normal: Vec
    weights:    [4] f32
    bones:      [4] u8
}

var g_Vertices: [N] Vertex
var g_Bones:    [Bones] Matrix
var g_Places:   [N] Vec
var g_Normals:  [N] Vec
var g_Seed:     u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func unit()->f32 => cast(f32, next() & 0xFFFF) / 65536

#main
{
    for i in N
    {
        let v = ref g_Vertices[i]
        v.at.x     = unit() * 2 - 1
        v.at.y     = unit() * 2 - 1
        v.at.z     = unit() * 2 - 1
        v.normal.x = unit()
        v.normal.y = unit()
        v.normal.z = 1
        var rest = 1_f32
        for k in 4
        {
            v.bones[k]   = cast(u8, next() % Bones)
            v.weights[k] = k == 3 ? rest : rest * unit()
            rest         -= v.weights[k]
        }
    }

    var sum = 0_f64
    for frame in 150
    {
        for b in Bones
        {
            let angle = cast(f32, (frame * 7 + b * 13) % 100) * 0.01
            let c     = 1 - angle * angle * 0.5
            let s     = angle - angle * angle * angle / 6
            g_Bones[b].m = [[c, -s, 0, angle], [s, c, 0, angle * 0.5], [0, 0, 1, -angle]]
        }

        // Each vertex follows four bones, more or less.
        for i in N
        {
            let v = ref g_Vertices[i]
            var m: Matrix
            for r in 3
            {
                for c in 4
                {
                    m.m[r][c] = g_Bones[v.bones[0]].m[r][c] * v.weights[0] +
                                g_Bones[v.bones[1]].m[r][c] * v.weights[1] +
                                g_Bones[v.bones[2]].m[r][c] * v.weights[2] +
                                g_Bones[v.bones[3]].m[r][c] * v.weights[3]
                }
            }

            let p = v.at
            let n = v.normal
            g_Places[i].x = m.m[0][0] * p.x + m.m[0][1] * p.y + m.m[0][2] * p.z + m.m[0][3]
            g_Places[i].y = m.m[1][0] * p.x + m.m[1][1] * p.y + m.m[1][2] * p.z + m.m[1][3]
            g_Places[i].z = m.m[2][0] * p.x + m.m[2][1] * p.y + m.m[2][2] * p.z + m.m[2][3]
            let x     = m.m[0][0] * n.x + m.m[0][1] * n.y + m.m[0][2] * n.z
            let y     = m.m[1][0] * n.x + m.m[1][1] * n.y + m.m[1][2] * n.z
            let z     = m.m[2][0] * n.x + m.m[2][1] * n.y + m.m[2][2] * n.z
            let scale = 1 / Swag.sqrt(x * x + y * y + z * z)
            g_Normals[i].x = x * scale
            g_Normals[i].y = y * scale
            g_Normals[i].z = z * scale
        }

        var i = 0_u64
        while i < N
        {
            sum += cast(f64, g_Places[i].x + g_Normals[i].y)
            i   += 100
        }
    }

    Swag.print(cast(s64, sum * 0.1 + 0.5), "\n")
}
