#global private

// A two-float struct built in a frame slot and passed by value is read back as one 64-bit
// value and split into its lanes again. Each lane reads the register its field was stored
// from instead. A field written again after the struct was built keeps the stored value.
// A float compared with itself tests the parity flag alone, alone or in an `or`.

struct FloatPair
{
    x, y: f32
}

#[Swag.Inline]
func pairSub(a, b: FloatPair)->FloatPair => FloatPair{a.x - b.x, a.y - b.y}

#[Swag.Inline]
func pairDot(a, b: FloatPair)->f32 => a.x * b.x + a.y * b.y

#[Swag.Inline]
func isNotANumber(x: f32) => x != x

#[Swag.NoInline]
func projected(point, start, end: FloatPair)->f32
{
    let direction = pairSub(end, start)
    let fromStart = pairSub(point, start)
    return pairDot(direction, fromStart) / pairDot(direction, direction)
}

#[Swag.NoInline]
func rewrittenLane(a, b: FloatPair, y: f32)->f32
{
    var sum = pairSub(a, b)
    sum.y = y
    return pairDot(sum, sum)
}

#[Swag.NoInline]
func eitherIsNaN(a, b: f32)->s32
{
    if isNotANumber(a) or isNotANumber(b)
    {
        return 1
    }

    return 0
}

#[Swag.NoInline]
func countNaN(a, b: f32)->u32
{
    return cast(u32, isNotANumber(a)) + cast(u32, isNotANumber(b))
}

#test
{
    Swag.require(projected(FloatPair{2, 1}, FloatPair{0, 0}, FloatPair{4, 0}) == 0.5)
    Swag.require(projected(FloatPair{1, 3}, FloatPair{1, 1}, FloatPair{1, 5}) == 0.5)
    Swag.require(projected(FloatPair{-3, 0}, FloatPair{1, 0}, FloatPair{3, 0}) == -2.0)

    Swag.require(rewrittenLane(FloatPair{5, 7}, FloatPair{2, 1}, 4) == 25.0)
    Swag.require(rewrittenLane(FloatPair{5, 7}, FloatPair{5, 7}, 0) == 0.0)

    let nan = Swag.F32.NaN
    let inf = Swag.F32.Inf
    Swag.require(eitherIsNaN(1, 2) == 0)
    Swag.require(eitherIsNaN(nan, 2) == 1)
    Swag.require(eitherIsNaN(1, nan) == 1)
    Swag.require(eitherIsNaN(inf, -inf) == 0)
    Swag.require(countNaN(nan, nan) == 2)
    Swag.require(countNaN(nan, 0) == 1)
    Swag.require(countNaN(inf, 0) == 0)
}
