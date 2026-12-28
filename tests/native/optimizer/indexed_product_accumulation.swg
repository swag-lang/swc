#global private
using Swag

// Pairs of elements pull each other's velocities, `v[j] += d * m[i] * k`, as an
// n-body step does. Every update accumulates a product into an element read and
// written through an index, in both directions and at both widths. The values
// are small integers, so the fused and the separate forms round alike.

#[Swag.NoInline]
func pullPairs(pos, mass: [..] const f64, vel: [..] f64, k: f64)
{
    for i in pos.count
    {
        for var j = i + 1; j < pos.count; j += 1
        {
            let d = pos[i] - pos[j]
            vel[i] -= d * mass[j] * k
            vel[j] += d * mass[i] * k
        }
    }
}

#[Swag.NoInline]
func pullPairs32(pos, mass: [..] const f32, vel: [..] f32, k: f32)
{
    for i in pos.count
    {
        for var j = i + 1; j < pos.count; j += 1
        {
            let d = pos[i] - pos[j]
            vel[i] -= d * mass[j] * k
            vel[j] += k * (mass[i] * d)
        }
    }
}

#test
{
    let pos:  [4] f64 = [1, 4, 2, 7]
    let mass: [4] f64 = [2, 1, 3, 1]
    var vel:  [4] f64
    for _ in 3
    {
        pullPairs(pos, mass, vel, 2)
    }
    Swag.require(vel[0] == 72)
    Swag.require(vel[1] == -54)
    Swag.require(vel[2] == 30)
    Swag.require(vel[3] == -180)

    let pos32:  [4] f32 = [1, 4, 2, 7]
    let mass32: [4] f32 = [2, 1, 3, 1]
    var vel32:  [4] f32
    pullPairs32(pos32, mass32, vel32, 2)
    Swag.require(vel32[0] == 24)
    Swag.require(vel32[1] == -18)
    Swag.require(vel32[2] == 10)
    Swag.require(vel32[3] == -60)
}
