#global private
using Swag

// Loops over arrays of three-element groups. When the body computes each element of a group
// on its own, the vectorizing build runs the loop over the flattened array, three registers
// per pass, and keeps the original loop for the groups left over. Results must match the
// scalar semantics for every count, including lengths below one pass and counts that leave
// part of a pass; a body that crosses elements, or two arrays that overlap, must keep its
// scalar meaning.

struct Vec3
{
    x, y, z: f32
}

struct Vec3d
{
    x, y, z: f64
}

#[Swag.Optimize(true), Swag.NoInline]
func addInto(dst, src: [*] Vec3, count: u64)
{
    for i in count
    {
        dst[i].x += src[i].x
        dst[i].y += src[i].y
        dst[i].z += src[i].z
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func addIntoReference(dst, src: [*] Vec3, count: u64)
{
    for i in count
    {
        dst[i].x += src[i].x
        dst[i].y += src[i].y
        dst[i].z += src[i].z
    }
}

// Positions follow velocities, which follow a force: three statements per group element.
#[Swag.Optimize(true), Swag.NoInline]
func step(pos, vel: [*] Vec3, count: u64)
{
    for i in count
    {
        let accel = Vec3{pos[i].x * -0.5, pos[i].y * -0.5, pos[i].z * -0.5}
        vel[i] = Vec3{vel[i].x + accel.x * 0.25, vel[i].y + accel.y * 0.25, vel[i].z + accel.z * 0.25}
        pos[i] = Vec3{pos[i].x + vel[i].x * 0.25, pos[i].y + vel[i].y * 0.25, pos[i].z + vel[i].z * 0.25}
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func stepReference(pos, vel: [*] Vec3, count: u64)
{
    for i in count
    {
        let accel = Vec3{pos[i].x * -0.5, pos[i].y * -0.5, pos[i].z * -0.5}
        vel[i] = Vec3{vel[i].x + accel.x * 0.25, vel[i].y + accel.y * 0.25, vel[i].z + accel.z * 0.25}
        pos[i] = Vec3{pos[i].x + vel[i].x * 0.25, pos[i].y + vel[i].y * 0.25, pos[i].z + vel[i].z * 0.25}
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scaleInto(dst, src: [*] Vec3d, factor: f64, count: u64)
{
    for i in count
    {
        dst[i].x = src[i].x * factor
        dst[i].y = src[i].y * factor
        dst[i].z = src[i].z * factor
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scaleIntoReference(dst, src: [*] Vec3d, factor: f64, count: u64)
{
    for i in count
    {
        dst[i].x = src[i].x * factor
        dst[i].y = src[i].y * factor
        dst[i].z = src[i].z * factor
    }
}

// Each element reads its neighbour in the group: no flattened loop computes this.
#[Swag.Optimize(true), Swag.NoInline]
func rotateGroup(items: [*] Vec3, count: u64)
{
    for i in count
    {
        items[i] = Vec3{items[i].y, items[i].z, items[i].x}
    }
}

// The elements are computed differently, so the copies are not one computation.
#[Swag.Optimize(true), Swag.NoInline]
func scaleUnevenly(items: [*] Vec3, count: u64)
{
    for i in count
    {
        items[i].x = items[i].x * 2.0
        items[i].y = items[i].y * 4.0
        items[i].z = items[i].z + 1.0
    }
}

// Two global arrays of groups, with a count the loop shares between them.
var g_Pos: [100] Vec3
var g_Vel: [100] Vec3

#[Swag.Optimize(true), Swag.NoInline]
func driftGlobals(rounds: u64)
{
    for _ in rounds
    {
        for i in 100
        {
            g_Pos[i].x += g_Vel[i].x
            g_Pos[i].y += g_Vel[i].y
            g_Pos[i].z += g_Vel[i].z
        }
    }
}

func fill(items: [*] Vec3, count: u64, seed: f32)
{
    for i in count
    {
        let base = cast(f32, i % 13) + seed
        items[i] = Vec3{base, base * 0.5 - 2.0, 3.0 - base * 0.25}
    }
}

func fillD(items: [*] Vec3d, count: u64, seed: f64)
{
    for i in count
    {
        let base = cast(f64, i % 13) + seed
        items[i] = Vec3d{base, base * 0.5 - 2.0, 3.0 - base * 0.25}
    }
}

func near(a, b: f32)->bool
{
    let d = a - b
    return d < 0.0001 * (1.0 + (a < 0.0 ? -a : a)) and d > -0.0001 * (1.0 + (a < 0.0 ? -a : a))
}

func nearD(a, b: f64)->bool
{
    let d = a - b
    return d < 1e-9 * (1.0 + (a < 0.0 ? -a : a)) and d > -1e-9 * (1.0 + (a < 0.0 ? -a : a))
}

const Capacity = 160

#test
{
    // Every count from zero to past two passes of eight groups, and a few long ones.
    var counts: [43] u64
    for i in 40
    {
        counts[i] = cast(u64, i)
    }
    counts[40] = 100
    counts[41] = 127
    counts[42] = 160

    for c in counts
    {
        var dst, want: [Capacity] Vec3
        var src:       [Capacity] Vec3
        fill(ref dst[0], Capacity, 1.0)
        fill(ref want[0], Capacity, 1.0)
        fill(ref src[0], Capacity, 7.0)

        addInto(ref dst[0], ref src[0], c)
        addIntoReference(ref want[0], ref src[0], c)
        for i in Capacity
        {
            Swag.require(dst[i].x == want[i].x)
            Swag.require(dst[i].y == want[i].y)
            Swag.require(dst[i].z == want[i].z)
        }
    }
}

#test
{
    for c in [0_u64, 1, 7, 8, 9, 15, 16, 17, 23, 24, 25, 31, 33, 100, 160]
    {
        var pos, vel:       [Capacity] Vec3
        var posRef, velRef: [Capacity] Vec3
        fill(ref pos[0], Capacity, 1.0)
        fill(ref vel[0], Capacity, 5.0)
        fill(ref posRef[0], Capacity, 1.0)
        fill(ref velRef[0], Capacity, 5.0)

        for _ in 5
        {
            step(ref pos[0], ref vel[0], c)
            stepReference(ref posRef[0], ref velRef[0], c)
        }

        for i in Capacity
        {
            Swag.require(near(pos[i].x, posRef[i].x))
            Swag.require(near(pos[i].y, posRef[i].y))
            Swag.require(near(pos[i].z, posRef[i].z))
            Swag.require(near(vel[i].x, velRef[i].x))
            Swag.require(near(vel[i].y, velRef[i].y))
            Swag.require(near(vel[i].z, velRef[i].z))
        }
    }
}

#test
{
    // The wide form: three registers cover four groups.
    for c in [0_u64, 1, 3, 4, 5, 8, 11, 12, 13, 100, 160]
    {
        var dst, want: [Capacity] Vec3d
        var src:       [Capacity] Vec3d
        fillD(ref dst[0], Capacity, 1.0)
        fillD(ref want[0], Capacity, 1.0)
        fillD(ref src[0], Capacity, 3.0)

        scaleInto(ref dst[0], ref src[0], 1.5, c)
        scaleIntoReference(ref want[0], ref src[0], 1.5, c)
        for i in Capacity
        {
            Swag.require(dst[i].x == want[i].x)
            Swag.require(dst[i].y == want[i].y)
            Swag.require(dst[i].z == want[i].z)
        }
    }
}

#test
{
    // Arrays that overlap by part of a group: the writes of one copy are read by another.
    var storage:    [Capacity * 3 + 4] f32
    var storageRef: [Capacity * 3 + 4] f32
    for i in storage.count
    {
        storage[i]    = cast(f32, (i * 7) % 11) - 3.0
        storageRef[i] = storage[i]
    }

    let dst    = cast([*] Vec3, ref storage[0])
    let src    = cast([*] Vec3, ref storage[1])
    let dstRef = cast([*] Vec3, ref storageRef[0])
    let srcRef = cast([*] Vec3, ref storageRef[1])
    addInto(dst, src, 100)
    addIntoReference(dstRef, srcRef, 100)
    for i in storage.count
    {
        Swag.require(storage[i] == storageRef[i])
    }

    // The same array twice: one trip reads what it writes.
    for i in storage.count
    {
        storage[i]    = cast(f32, i % 5)
        storageRef[i] = storage[i]
    }

    addInto(dst, dst, 100)
    addIntoReference(dstRef, dstRef, 100)
    for i in storage.count
    {
        Swag.require(storage[i] == storageRef[i])
    }
}

#test
{
    // Bodies that cross or differ between the elements of a group keep their scalar meaning.
    var items: [Capacity] Vec3
    for i in Capacity
    {
        items[i] = Vec3{cast(f32, i), cast(f32, i + 1), cast(f32, i + 2)}
    }

    for _ in 3
    {
        rotateGroup(ref items[0], Capacity)
    }
    for i in Capacity
    {
        Swag.require(items[i].x == cast(f32, i))
        Swag.require(items[i].y == cast(f32, i + 1))
        Swag.require(items[i].z == cast(f32, i + 2))
    }

    rotateGroup(ref items[0], 100)
    for i in 100
    {
        Swag.require(items[i].x == cast(f32, i + 1))
        Swag.require(items[i].y == cast(f32, i + 2))
        Swag.require(items[i].z == cast(f32, i))
    }

    for i in Capacity
    {
        items[i] = Vec3{cast(f32, i), cast(f32, i), cast(f32, i)}
    }
    scaleUnevenly(ref items[0], Capacity)
    for i in Capacity
    {
        Swag.require(items[i].x == cast(f32, i) * 2.0)
        Swag.require(items[i].y == cast(f32, i) * 4.0)
        Swag.require(items[i].z == cast(f32, i) + 1.0)
    }
}

#test
{
    for i in 100
    {
        g_Pos[i] = Vec3{cast(f32, i), 1.0, -2.0}
        g_Vel[i] = Vec3{0.5, cast(f32, i % 3), 0.25}
    }

    driftGlobals(10)
    for i in 100
    {
        Swag.require(g_Pos[i].x == cast(f32, i) + 5.0)
        Swag.require(g_Pos[i].y == 1.0 + cast(f32, 10 * (i % 3)))
        Swag.require(g_Pos[i].z == -2.0 + 2.5)
    }
}
