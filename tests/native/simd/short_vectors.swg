#global private

// Vectors of two and three 32-bit lanes: their layout, their operators and their functions, on values
// that only the running program knows.

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32
alias S32x3 = #simd [3] s32
alias U32x2 = #simd [2] u32
alias U32x3 = #simd [3] u32

struct Position
{
    x, y, z: f32
}

struct Sphere
{
    center: F32x3
    radius: f32
}

#[Swag.NoInline]
func opaque(value: f32)->f32 => value

#[Swag.NoInline]
func opaqueInt(value: s32)->s32 => value

func same(v: F32x3, x, y, z: f32)->bool => v[0] == x and v[1] == y and v[2] == z
func same(v: S32x3, x, y, z: s32)->bool => v[0] == x and v[1] == y and v[2] == z
func same(v: U32x3, x, y, z: u32)->bool => v[0] == x and v[1] == y and v[2] == z

#test
{
    #assert(#sizeof(F32x2) == 8 and #alignof(F32x2) == 4)
    #assert(#sizeof(F32x3) == 12 and #alignof(F32x3) == 4)
    #assert(#sizeof(Sphere) == 16 and #offsetof(Sphere.radius) == 12)

    let sphere = Sphere{[1, 2, 3], 4}
    Swag.require(same(sphere.center, 1, 2, 3) and sphere.radius == 4)
    var zero: F32x3
    Swag.require(same(zero, 0, 0, 0))
}

// The operators work by lane, and a number stands for a vector filled with it.
#test
{
    let v: F32x3 = [opaque(1), opaque(2), opaque(4)]
    let w: F32x3 = [opaque(8), opaque(4), opaque(2)]
    Swag.require(same(v + w, 9, 6, 6))
    Swag.require(same(v - w, -7, -2, 2))
    Swag.require(same(v * w, 8, 8, 8))
    Swag.require(same(w / v, 8, 2, 0.5))
    Swag.require(same(v * 2, 2, 4, 8))
    Swag.require(same(2.0 - v, 1, 0, -2))
    Swag.require(same(-v, -1, -2, -4))
    Swag.require(same(+v, 1, 2, 4))

    var sum = v
    sum += w
    sum *= 0.5
    Swag.require(same(sum, 4.5, 3, 3))
}

// Integer lanes wrap, and a shift that is too large leaves only the sign.
#test
{
    let v: S32x3 = [opaqueInt(Swag.S32.Max), opaqueInt(-8), opaqueInt(5)]
    Swag.require(same(v + 1, Swag.S32.Min, -7, 6))
    Swag.require(same(v * 2, -2, -16, 10))
    Swag.require(same(-v, -Swag.S32.Max, 8, -5))
    Swag.require(same(~v, Swag.S32.Min, 7, -6))
    Swag.require(same(v & 7, 7, 0, 5))
    Swag.require(same(v | 1, Swag.S32.Max, -7, 5))
    Swag.require(same(v ^ v, 0, 0, 0))
    Swag.require(same(v / 2, 0x3FFF_FFFF, -4, 2))
    Swag.require(same(v % opaqueInt(3), 1, -2, 2))
    Swag.require(same(v >> 1, 0x3FFF_FFFF, -4, 2))
    Swag.require(same(v >> opaqueInt(40), 0, -1, 0))
    Swag.require(same(v << opaqueInt(1), -2, -16, 10))
    Swag.require(same(v << opaqueInt(32), 0, 0, 0))

    let u = cast #bit(U32x3, v)
    Swag.require(same(u >> 28, 7, 15, 0))
    Swag.require(same(u >> opaqueInt(33), 0, 0, 0))
}

// A comparison gives a mask, for vectors of any size and for a number beside a vector.
#test
{
    let v: F32x3 = [opaque(1), opaque(2), opaque(3)]
    let w: F32x3 = [opaque(3), opaque(2), opaque(1)]
    Swag.require(same(v < w, Swag.U32.Max, 0, 0))
    Swag.require(same(v <= w, Swag.U32.Max, Swag.U32.Max, 0))
    Swag.require(same(v == w, 0, Swag.U32.Max, 0))
    Swag.require(same(v != w, Swag.U32.Max, 0, Swag.U32.Max))
    Swag.require(same(v > 1, 0, Swag.U32.Max, Swag.U32.Max))
    Swag.require(same(2 >= v, Swag.U32.Max, Swag.U32.Max, 0))
    Swag.require(Swag.vecAny(v > w) and not Swag.vecAll(v > w) and Swag.vecAll(v == v))
    Swag.require(Swag.vecMask(v > 1) == 6)
    Swag.require(same(Swag.vecSelect(v < w, v, w), 1, 2, 1))

    let four: F32x4 = [opaque(1), opaque(2), opaque(3), opaque(4)]
    Swag.require(Swag.vecMask(four > 2) == 12)
    Swag.require(Swag.vecMask(2 > four) == 1)
}

// The lanes have names, read in any order.
#test
{
    let v: F32x4 = [opaque(1), opaque(2), opaque(3), opaque(4)]
    Swag.require(v.x == 1 and v.w == 4 and v.r == 1 and v.a == 4)
    Swag.require(same(v.xyz, 1, 2, 3))
    Swag.require(same(v.yzw, 2, 3, 4))
    Swag.require(same(v.zyx, 3, 2, 1))
    Swag.require(same(v.xxx, 1, 1, 1))
    Swag.require(same(v.bgr, 3, 2, 1))
    Swag.require(same(v.wzyx.yxy, 3, 4, 3))
    Swag.require(v.xy.yx.x == 2)

    let small: F32x2 = [v.y, v.x]
    let wide:  F32x4 = small.xyxy
    Swag.require(wide[0] == 2 and wide[1] == 1 and wide[2] == 2 and wide[3] == 1)

    let pair: #simd [4] f64 = [1, 2, 3, 4]
    Swag.require(pair.zw[0] == 3 and pair.wx[1] == 1)
}

// Several lanes can be written at once.
#test
{
    var v: F32x4 = [opaque(1), opaque(2), opaque(3), opaque(4)]
    v.x  = 10
    v.yz = [20, 30]
    Swag.require(same(v.xyz, 10, 20, 30) and v.w == 4)
    v.wx = v.xw
    Swag.require(v.x == 4 and v.w == 10)
    v.zx += 1
    Swag.require(v.x == 5 and v.z == 31 and v.y == 20)
    v.xy = v.yx
    Swag.require(v.x == 20 and v.y == 5)
    v.yz = v.xy
    Swag.require(same(v.xyz, 20, 20, 5))

    var copy = v.zyx
    copy.x = 100
    Swag.require(v.z == 5 and copy.x == 100)
    copy = [7, 8, 9]
    Swag.require(same(v.xyz, 20, 20, 5) and same(copy, 7, 8, 9))

    var sphere: Sphere
    sphere.center.zy = [3, 2]
    Swag.require(same(sphere.center, 0, 2, 3))
    let place = ref sphere.center
    place.x = 1
    Swag.require(same(sphere.center, 1, 2, 3) and place.z == 3)
}

// A literal joins the vectors and the numbers that it is given.
#test
{
    let v:     F32x2 = [opaque(1), opaque(2)]
    let three: F32x3 = [v, 3]
    let four:  F32x4 = [0, three]
    let other: F32x4 = [v, v]
    Swag.require(same(three, 1, 2, 3))
    Swag.require(same(four.yzw, 1, 2, 3) and four.x == 0)
    Swag.require(other[2] == 1 and other[3] == 2)
}

// A cast converts each lane, and gives a struct of the same fields for nothing.
#test
{
    let v: S32x3 = [opaqueInt(1), opaqueInt(-2), opaqueInt(3)]
    Swag.require(same(cast(F32x3, v), 1, -2, 3))
    let f: F32x3 = [opaque(1.75), opaque(-2.5), opaque(3)]
    Swag.require(same(cast(S32x3, f), 1, -2, 3))
    Swag.require(same(cast #wrap(U32x3, v), 1, 0xFFFF_FFFE, 3))

    let position = Position{opaque(1), opaque(2), opaque(3)}
    let vector   = cast(F32x3, position)
    let back     = cast(Position, vector * 2)
    Swag.require(same(vector, 1, 2, 3))
    Swag.require(back.x == 2 and back.y == 4 and back.z == 6)

    let array = cast([3] f32, vector)
    Swag.require(array[2] == 3)

    let four: #simd [4] s32 = [opaqueInt(1), 2, 3, -4]
    Swag.require(cast(F32x4, four).w == -4)
}

// The functions on numbers work on each lane.
#test
{
    let v: F32x3 = [opaque(4), opaque(-9), opaque(0.25)]
    Swag.require(same(Swag.abs(v), 4, 9, 0.25))
    Swag.require(same(Swag.sqrt(Swag.abs(v)), 2, 3, 0.5))
    Swag.require(same(Swag.min(v, 1), 1, -9, 0.25))
    Swag.require(same(Swag.max(v, v.zzz), 4, 0.25, 0.25))
    Swag.require(same(Swag.floor(v + 0.5), 4, -9, 0))
    Swag.require(same(Swag.mulAdd(v, 2, 1), 9, -17, 1.5))
    Swag.require(same(Swag.exp2(cast(F32x3, [opaque(1), opaque(2), opaque(3)])), 2, 4, 8))

    let four: F32x4 = [opaque(1), opaque(2), opaque(3), opaque(4)]
    Swag.require(Swag.max(four, 2.5).x == 2.5 and Swag.max(four, 2.5).w == 4)
    Swag.require(Swag.pow(four, 2).w == 16)
    Swag.require(Swag.round(four * 0.5).z == 2)

    let u: U32x3 = [1, 6, 0]
    Swag.require(same(Swag.countOnes(u), 1, 2, 0))
    Swag.require(same(Swag.rol(u, 4), 16, 96, 0))
}

// The functions of geometry.
#test
{
    let v: F32x3 = [opaque(2), opaque(3), opaque(6)]
    let w: F32x3 = [opaque(1), opaque(0), opaque(-1)]
    Swag.require(Swag.vecDot(v, w) == -4)
    Swag.require(Swag.vecLength(v) == 7)
    Swag.require(same(Swag.vecNormalized(v), 2.0 / 7, 3.0 / 7, 6.0 / 7))
    Swag.require(same(Swag.vecCross(v, w), -3, 8, -3))

    let four: F32x4 = [opaque(1), opaque(2), opaque(3), opaque(4)]
    Swag.require(Swag.vecDot(four, four) == 30)
    let pair: F32x2 = [3, 4]
    Swag.require(Swag.vecLength(pair) == 5)
    Swag.require(Swag.vecReduceAdd(v) == 11 and Swag.vecReduceMin(v) == 2 and Swag.vecReduceMax(v) == 6)
}

// Everything is also known at compile time.
const One: F32x3 = [1, 2, 3]
const Doubled    = One * 2 + 1
const Swapped    = Doubled.zx
#assert(Doubled.y == 5 and Swapped[0] == 7 and Swapped.y == 3)
#assert(Swag.vecDot(One, One) == 14)
#assert(Swag.vecAll(One < 4))

// A vector is a value: what a function receives does not change with the variable of its caller.
func change(v: F32x3, target: *F32x3)->F32x3
{
    target.x = 100
    return v
}

#test
{
    var v: F32x3 = [opaque(1), opaque(2), opaque(3)]
    Swag.require(same(change(v, ref v), 1, 2, 3) and v.x == 100)
    let u = v + change(v, ref v)
    Swag.require(u.x == 200)

    var list: [4] F32x3
    for i in list.count
    {
        list[i] = [cast(f32, i), 1, 2]
    }

    var total: F32x3
    for item in list
    {
        total += item
    }

    Swag.require(same(total, 6, 4, 8))
    let index = cast(u64, opaqueInt(2))
    total[index] = 5
    Swag.require(total.z == 5)
}

// Named lanes and geometry for lanes of 64 bits.
#test
{
    var v: #simd [4] f64 = [opaque(1), opaque(2), opaque(3), opaque(4)]
    Swag.require(Swag.vecDot(v, v) == 30)
    v.wx = v.xy
    Swag.require(v[3] == 1 and v[0] == 2)

    let pair: #simd [2] f64 = [opaque(3), opaque(4)]
    Swag.require(Swag.vecLength(pair) == 5 and pair.yx.x == 4)
    Swag.require(Swag.vecNormalized(pair).x == 3.0 / 5)
}
