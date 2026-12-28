#global private

// A float branch that rewrites what its block just stored keeps the branch when
// its condition does not change in the loop (each path stores once), and becomes
// a select when it depends on the data. Both must leave the exact bits the
// unoptimized code leaves, on either outcome, with signed zeros and NaNs. No
// product feeds a sum, so no contraction separates the two builds.

struct Particle
{
    x, y, vx, vy: f32
}

#[Swag.Optimize(true), Swag.NoInline]
func bounce(ps: [..] Particle)
{
    for i in ps.count
    {
        let p = ref ps[i]
        p.vy -= 0.01
        p.y  += p.vy
        if p.y < 0
        {
            p.y  = -p.y
            p.vy = -p.vy * 0.5
        }
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func bounceRef(ps: [..] Particle)
{
    for i in ps.count
    {
        let p = ref ps[i]
        p.vy -= 0.01
        p.y  += p.vy
        if p.y < 0
        {
            p.y  = -p.y
            p.vy = -p.vy * 0.5
        }
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func flip(ps: [..] Particle, k: f32)
{
    for i in ps.count
    {
        let p = ref ps[i]
        p.x += p.vx
        p.y += p.vy
        if k < 0
        {
            p.y = -p.y
            p.x = p.x * 0.5
        }
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func flipRef(ps: [..] Particle, k: f32)
{
    for i in ps.count
    {
        let p = ref ps[i]
        p.x += p.vx
        p.y += p.vy
        if k < 0
        {
            p.y = -p.y
            p.x = p.x * 0.5
        }
    }
}

func bits(x: f32)->u32 => cast #bit (u32, x)

func sameBits(a, b: [..] Particle)->bool
{
    for i in a.count
    {
        if bits(a[i].x) != bits(b[i].x) or
           bits(a[i].y) != bits(b[i].y) or
           bits(a[i].vx) != bits(b[i].vx) or
           bits(a[i].vy) != bits(b[i].vy)
        {
            return false
        }
    }

    return true
}

#[Swag.Safety(.All, false)]
#test
{
    let nan     = cast #bit (f32, 0x7FC00000_u32)
    let negZero = cast #bit (f32, 0x80000000_u32)
    let inf     = cast #bit (f32, 0x7F800000_u32)
    let values: [10] f32 = [0.0, negZero, 1.0, -1.0, 0.25, -0.005, nan, inf, -inf, 1000.0]

    var ps:       [100] Particle
    var expected: [100] Particle
    for i in 100
    {
        let p = Particle{values[i % 10], values[(i / 10) % 10], values[(i * 3) % 10], values[(i * 7) % 10]}
        ps[i]       = p
        expected[i] = p
    }

    for _ in 20
    {
        bounce(ps)
        bounceRef(expected)
        Swag.require(sameBits(ps, expected))
    }

    for k in values
    {
        for _ in 3
        {
            flip(ps, k)
            flipRef(expected, k)
            Swag.require(sameBits(ps, expected))
        }
    }
}
