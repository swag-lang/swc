#global private

// A plain function cast to a closure is reached through an adapter that drops the capture and
// forwards the remaining arguments. With every argument in registers the adapter jumps to the
// function; arguments on the stack, a hidden result and float lanes must reach it unchanged.

struct Wide
{
    a, b, c, d: u64
}

func pairSum(a, b: s32)->s32 => a * 10 + b
func sixInts(a, b, c, d, e, f: s64)->s64 => ((((a * 10 + b) * 10 + c) * 10 + d) * 10 + e) * 10 + f
func mixedLanes(a: s32, x: f64, b: s32, y: f32)->f64 => cast(f64, a) * x + cast(f64, b) * cast(f64, y)
func makeWide(seed: u64)->Wide => {seed, seed + 1, seed * 2, seed * 3}
func wideSum(w: Wide, k: u64)->u64 => w.a + w.b * 10 + w.c * 100 + w.d * 1000 + k

#[Swag.NoInline]
func callPair(cb: func||(s32, s32)->s32, a, b: s32)->s32 => cb(a, b)
#[Swag.NoInline]
func callSix(cb: func||(s64, s64, s64, s64, s64, s64)->s64)->s64 => cb(1, 2, 3, 4, 5, 6)
#[Swag.NoInline]
func callMixed(cb: func||(s32, f64, s32, f32)->f64)->f64 => cb(3, 1.5, 4, 0.25)
#[Swag.NoInline]
func callMake(cb: func||(u64)->Wide, seed: u64)->Wide => cb(seed)
#[Swag.NoInline]
func callWide(cb: func||(Wide, u64)->u64, w: Wide)->u64 => cb(w, 7)

#test
{
    Swag.require(callPair(ref pairSum, 4, 2) == 42)
    Swag.require(callPair(ref pairSum, -1, 9) == -1)
    Swag.require(callSix(ref sixInts) == 123456)
    Swag.require(callMixed(ref mixedLanes) == 5.5)

    let w = callMake(ref makeWide, 5)
    Swag.require(w.a == 5 and w.b == 6 and w.c == 10 and w.d == 15)
    Swag.require(callWide(ref wideSum, w) == 5 + 60 + 1000 + 15000 + 7)
}
