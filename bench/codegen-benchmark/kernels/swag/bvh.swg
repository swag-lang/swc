const Balls = 20000
const Rays  = 250000
const Far   = 1e30_f32

struct V
{
    x, y, z: f32
}

struct Ball
{
    center: V
    radius: f32
}

struct Node
{
    low, high: V
    left, first, count: s32
}

var g_Balls: [Balls] Ball
var g_Nodes: [Balls * 2] Node
var g_Made:  s32
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func number(limit: u32)->f32     => cast(f32, cast(s32, next() % (limit * 16))) * 0.0625
func along(v: V, axis: s32)->f32 => axis == 0 ? v.x : axis == 1 ? v.y : v.z

func build(at, first, count: s32)
{
    var low  = V{1e9, 1e9, 1e9}
    var high = V{-1e9, -1e9, -1e9}
    for i in first until first + count
    {
        let b = ref g_Balls[i]
        low.x  = Swag.min(low.x, b.center.x - b.radius)
        high.x = Swag.max(high.x, b.center.x + b.radius)
        low.y  = Swag.min(low.y, b.center.y - b.radius)
        high.y = Swag.max(high.y, b.center.y + b.radius)
        low.z  = Swag.min(low.z, b.center.z - b.radius)
        high.z = Swag.max(high.z, b.center.z + b.radius)
    }

    let node = ref g_Nodes[at]
    deref node = Node{low, high, 0, first, count}
    if count <= 4
    {
        return
    }

    let x      = high.x - low.x
    let y      = high.y - low.y
    let z      = high.z - low.z
    let axis   = x > y ? (x > z ? 0_s32 : 2) : (y > z ? 1 : 2)
    let middle = first + count / 2
    var from   = first
    var last   = first + count - 1
    while from < last
    {
        let pivot = along(g_Balls[(from + last) / 2].center, axis)
        var i     = from
        var k     = last
        while i <= k
        {
            while along(g_Balls[i].center, axis) < pivot
            {
                i += 1
            }

            while along(g_Balls[k].center, axis) > pivot
            {
                k -= 1
            }

            if i <= k
            {
                let t = g_Balls[i]
                g_Balls[i] = g_Balls[k]
                g_Balls[k] = t
                i          += 1
                k          -= 1
            }
        }

        if middle <= k
        {
            last = k
        }
        else if middle >= i
        {
            from = i
        }
        else
        {
            break
        }
    }

    let left = g_Made
    g_Made    += 2
    node.left = left
    build(left, first, middle - first)
    build(left + 1, middle, first + count - middle)
}

func enter(n: *const Node, from, inverse: V, limit: f32)->f32
{
    let x0   = (n.low.x - from.x) * inverse.x
    let x1   = (n.high.x - from.x) * inverse.x
    let y0   = (n.low.y - from.y) * inverse.y
    let y1   = (n.high.y - from.y) * inverse.y
    let z0   = (n.low.z - from.z) * inverse.z
    let z1   = (n.high.z - from.z) * inverse.z
    let near = Swag.max(Swag.max(Swag.min(x0, x1), Swag.min(y0, y1)), Swag.max(Swag.min(z0, z1), 0.0_f32))
    let far  = Swag.min(Swag.min(Swag.max(x0, x1), Swag.max(y0, y1)), Swag.min(Swag.max(z0, z1), limit))
    return near <= far ? near : Far
}

func trace(from, way: V)->f32
{
    let inverse = V{1 / way.x, 1 / way.y, 1 / way.z}
    var stack: [64] s32
    var top     = 0_s32
    var at      = 0_s32
    var found   = Far
    if enter(ref g_Nodes[0], from, inverse, found) == Far
    {
        return found
    }

    for
    {
        let n = ref g_Nodes[at]
        if n.left == 0
        {
            for i in n.first until n.first + n.count
            {
                let s = ref g_Balls[i]
                let d = V{s.center.x - from.x, s.center.y - from.y, s.center.z - from.z}
                let b = d.x * way.x + d.y * way.y + d.z * way.z
                let r = b * b - (d.x * d.x + d.y * d.y + d.z * d.z) + s.radius * s.radius
                if r < 0
                {
                    continue
                }

                let t = b - Swag.sqrt(r)
                if t > 0 and t < found
                {
                    found = t
                }
            }
        }
        else
        {
            var a  = n.left
            var b  = a + 1
            var da = enter(ref g_Nodes[a], from, inverse, found)
            var db = enter(ref g_Nodes[b], from, inverse, found)
            if db < da
            {
                let t = a
                let d = da
                a  = b
                b  = t
                da = db
                db = d
            }

            if da != Far
            {
                if db != Far
                {
                    stack[top] = b
                    top        += 1
                }

                at = a
                continue
            }
        }

        if top == 0
        {
            break
        }

        top -= 1
        at  = stack[top]
    }

    return found
}

#main
{
    for i in Balls
    {
        let x = number(1000)
        let y = number(1000)
        let z = number(1000)
        g_Balls[i] = Ball{V{x, y, z}, number(8) + 1}
    }

    g_Made = 1
    build(0, 0, Balls)
    var hits  = 0_s64
    var total = 0.0_f64
    for _ in Rays
    {
        let x    = number(1000)
        let y    = number(1000)
        let dx   = number(200) - 100
        let dy   = number(200) - 100
        let dz   = 200.0_f32
        let size = 1 / Swag.sqrt(dx * dx + dy * dy + dz * dz)
        let t    = trace(V{x, y, -10}, V{dx * size + 1e-6, dy * size + 1e-6, dz * size})
        if t != Far
        {
            hits  += 1
            total += t
        }
    }

    Swag.print(g_Made, " ", hits / 1000, " ", cast(s64, total / 1000000), "\n")
}
