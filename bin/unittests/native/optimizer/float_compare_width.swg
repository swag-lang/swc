#global private

// Two f32 values compare as f32. Every relational operator, the three-way
// compare, selects and branches on NaNs, signed zeros, infinities, subnormals
// and the extremes must answer as the same comparison done on the values
// widened to f64. An integer compared with an f32 still meets it at f64,
// where every 32-bit integer converts exactly.

#[Swag.Optimize(true), Swag.NoInline]
func less(a, b: f32)->bool => a < b
#[Swag.Optimize(true), Swag.NoInline]
func lessEqual(a, b: f32)->bool => a <= b
#[Swag.Optimize(true), Swag.NoInline]
func greater(a, b: f32)->bool => a > b
#[Swag.Optimize(true), Swag.NoInline]
func greaterEqual(a, b: f32)->bool => a >= b
#[Swag.Optimize(true), Swag.NoInline]
func equal(a, b: f32)->bool => a == b
#[Swag.Optimize(true), Swag.NoInline]
func notEqual(a, b: f32)->bool => a != b
#[Swag.Optimize(true), Swag.NoInline]
func order(a, b: f32)->s32 => a <=> b
#[Swag.Optimize(true), Swag.NoInline]
func maxOf(a, b: f32)->f32 => a > b ? a : b
#[Swag.Optimize(true), Swag.NoInline]
func clampOf(x, lo, hi: f32)->f32 => x < lo ? lo : (x > hi ? hi : x)
#[Swag.Optimize(true), Swag.NoInline]
func countBelow(p: [*] const f32, n: u64, limit: f32)->u32
{
    var count = 0_u32
    for i in n
    {
        if p[i] < limit
        {
            count += 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func unsignedGreater(u: u32, f: f32)->bool => u > f
#[Swag.Optimize(true), Swag.NoInline]
func signedGreater(i: s32, f: f32)->bool => i > f
#[Swag.Optimize(true), Swag.NoInline]
func signedEqual(i: s32, f: f32)->bool => i == f

#[Swag.Optimize(false), Swag.NoInline]
func wideLess(a, b: f32)->bool => cast(f64, a) < cast(f64, b)
#[Swag.Optimize(false), Swag.NoInline]
func wideLessEqual(a, b: f32)->bool => cast(f64, a) <= cast(f64, b)
#[Swag.Optimize(false), Swag.NoInline]
func wideEqual(a, b: f32)->bool => cast(f64, a) == cast(f64, b)
#[Swag.Optimize(false), Swag.NoInline]
func wideOrder(a, b: f32)->s32 => cast(f64, a) <=> cast(f64, b)

#[Swag.Safety(.All, false)]
#test
{
    let nan     = cast #bit (f32, 0x7FC00000_u32)
    let negZero = cast #bit (f32, 0x80000000_u32)
    let inf     = cast #bit (f32, 0x7F800000_u32)
    let tiny    = cast #bit (f32, 0x00000001_u32)
    let largest = cast #bit (f32, 0x7F7FFFFF_u32)
    let values: [12] f32 = [0.0, negZero, 1.0, -1.0, 0.5, nan, inf, -inf, tiny, -tiny, largest, -largest]

    for a in values
    {
        for b in values
        {
            Swag.require(less(a, b) == wideLess(a, b))
            Swag.require(lessEqual(a, b) == wideLessEqual(a, b))
            Swag.require(greater(a, b) == wideLess(b, a))
            Swag.require(greaterEqual(a, b) == wideLessEqual(b, a))
            Swag.require(equal(a, b) == wideEqual(a, b))
            Swag.require(notEqual(a, b) == not wideEqual(a, b))
            Swag.require(order(a, b) == wideOrder(a, b))

            let bigger = maxOf(a, b)
            Swag.require(cast #bit (u32, bigger) == cast #bit (u32, (wideLess(b, a) ? a : b)))
            let clamped = clampOf(a, -1.0, 1.0)
            Swag.require(cast #bit (u32, clamped) == cast #bit (u32, (wideLess(a, -1.0) ? -1.0_f32 : (wideLess(1.0, a) ? 1.0_f32 : a))))
        }
    }

    Swag.require(countBelow(ref values[0], 12, 0.5) == 7)

    Swag.require(unsignedGreater(3_000_000_000, 1.0))
    Swag.require(not unsignedGreater(1, 3_000_000_000.0))
    Swag.require(signedGreater(16_777_217, 16_777_216.0))
    Swag.require(not signedEqual(16_777_217, 16_777_216.0))
    Swag.require(signedGreater(-1, -2.0))
}
