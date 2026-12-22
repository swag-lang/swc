#global private

// A record of floats passed by value is copied as one vector and read field by field. The
// fields come out of the vector register, and a field loaded into a general register only to
// reach a float one is loaded there directly.

struct Point3
{
    x, y, z: f64
}

struct Point4
{
    x, y, z, w: f32
}

func add(a, b: Point3)->Point3 => {a.x + b.x, a.y + b.y, a.z + b.z}
func scale(a: Point3, s: f64)->Point3 => {a.x * s, a.y * s, a.z * s}
func dot(a, b: Point3)->f64 => a.x * b.x + a.y * b.y + a.z * b.z

func add(a, b: Point4)->Point4 => {a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w}
func swapped(a: Point4)->Point4 => {a.w, a.z, a.y, a.x}
func dot(a, b: Point4)->f32 => a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w

#[Swag.NoInline]
func accumulate(points: [..] const Point3)->f64
{
    var acc: Point3
    for p in points
    {
        acc = add(scale(acc, 0.5), scale(p, dot(p, p)))
    }

    return acc.x + acc.y * 2 + acc.z * 4
}

#[Swag.NoInline]
func mirror(points: [..] const Point4)->f32
{
    var acc: Point4
    for p in points
    {
        let turned = swapped(p)
        acc        = add(acc, turned)
        acc.x      += dot(p, turned)
    }

    return acc.x + acc.y * 2 + acc.z * 4 + acc.w * 8
}

// The bits of a field are read as an integer beside its float reads.
#[Swag.NoInline]
func signs(points: [..] const Point4, sum: *f32)->u32
{
    var result = 0_u32
    for p in points
    {
        let copy = p
        deref sum += copy.y * copy.w
        result    ^= deref cast(*const u32, ref copy.y)
    }

    return result
}

#test
{
    let threes: [3] Point3 = [{1, 2, 3}, {-1, 0, 2}, {2, 1, 0}]
    Swag.require(accumulate(threes) == 3.5 - 2.5 + 10 + 2 * (7 + 0 + 5) + 4 * (10.5 + 5))
    Swag.require(accumulate(threes[0 until 0]) == 0)

    let fours: [2] Point4 = [{1, 2, 3, 4}, {-5, 6, -7, 8}]
    Swag.require(mirror(fours) == (12 + 20 - 164) + 2 * (3 - 7) + 4 * (2 + 6) + 8 * (1 - 5))

    var sum = 0_f32
    Swag.require(signs(fours, ref sum) == (0x4000_0000 ^ 0x40C0_0000))
    Swag.require(sum == 56)
}
