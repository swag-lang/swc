#global private     //

// A struct of float fields returned or assigned by value is built by narrow stores and copied
// whole. The copy reads its source from the registers that built it, and every field arrives
// intact, whatever the field widths and the destination offset.

struct Vec3
{
    x, y, z: f32
}

struct Vec4
{
    x, y, z, w: f32
}

struct Pair
{
    a, b: f32
}

struct Mixed
{
    a:    f32
    b:    f32
    tail: u32
}

func add(a, b: Vec3)->Vec3
{
    return Vec3{a.x + b.x, a.y + b.y, a.z + b.z}
}

func scale(a: Vec3, s: f32)->Vec3
{
    return Vec3{a.x * s, a.y * s, a.z * s}
}

func add4(a, b: Vec4)->Vec4
{
    return Vec4{a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w}
}

func swap(p: Pair)->Pair
{
    return Pair{p.b, p.a}
}

func pack(a, b: f32, tail: u32)->Mixed
{
    return Mixed{a, b, tail}
}

#test
{
    var items: [4] Vec3
    for i in 4
    {
        items[i] = Vec3{cast(f32, i), cast(f32, i * 2), cast(f32, i * 3)}
    }

    // Each result lands in the slot it replaces, one operand of the next call.
    for _ in 3
    {
        for i in 4
        {
            items[i] = add(items[i], scale(items[i], 2))
        }
    }

    for i in 4
    {
        let k = cast(f32, i)
        Swag.require(items[i].x == k * 27)
        Swag.require(items[i].y == k * 54)
        Swag.require(items[i].z == k * 81)
    }
}

#test
{
    var pairs: [3] Pair
    for i in 3
    {
        pairs[i] = swap(Pair{cast(f32, i), cast(f32, i + 10)})
    }

    for i in 3
    {
        Swag.require(pairs[i].a == cast(f32, i + 10))
        Swag.require(pairs[i].b == cast(f32, i))
    }
}

#test
{
    var rows: [2] Mixed
    for i in 2
    {
        rows[i] = pack(cast(f32, i) + 0.5, cast(f32, i) + 1.5, cast(u32, 7 + i))
    }

    Swag.require(rows[0].a == 0.5 and rows[0].b == 1.5 and rows[0].tail == 7)
    Swag.require(rows[1].a == 1.5 and rows[1].b == 2.5 and rows[1].tail == 8)
}

#test
{
    var cells: [3] Vec4
    for i in 3
    {
        let k = cast(f32, i)
        cells[i] = add4(Vec4{k, k + 1, k + 2, k + 3}, Vec4{1, 2, 3, 4})
    }

    for i in 3
    {
        let k = cast(f32, i)
        Swag.require(cells[i].x == k + 1 and cells[i].y == k + 3 and cells[i].z == k + 5 and cells[i].w == k + 7)
    }
}

func dot(a, b: Vec3)->f32
{
    return a.x * b.x + a.y * b.y + a.z * b.z
}

// The last lane of a three-float struct is stored, copied and read as a scalar through the same
// value, across trips that carry it.
#test
{
    var acc = Vec3{0, 0, 0}
    var sum = 0.0_f32
    var last: Vec3
    for i in 8
    {
        let k = cast(f32, i + 1)
        let c = scale(Vec3{k, k * 2, k * 4}, 0.5)
        acc  = add(acc, c)
        sum  += dot(acc, c)
        last = acc
    }

    Swag.require(acc.x == 18)
    Swag.require(acc.y == 36)
    Swag.require(acc.z == 72)
    Swag.require(last.z == acc.z)
    Swag.require(sum == 3937.5)
}
