#global private

func identity!{T}(value: T)->T => value
func double!{T}(value: T)->T   => value + value

func minVal!{T}(a: T, b: T)->T
{
    if a < b
    {
        return a
    }
    return b
}

func maxVal!{T}(a: T, b: T)->T
{
    if a > b
    {
        return a
    }
    return b
}

func clamp!{T}(value: T, lo: T, hi: T)->T
{
    return maxVal(lo, minVal(value, hi))
}

func absValue!{T}(value: T)->T
{
    if value < 0
    {
        return -value
    }
    return value
}

// Chained generics
func addOne!{T}(value: T)->T => value + 1
func addTwo!{T}(value: T)->T => addOne(addOne(value))

// Cast between types
func castTo!{A, B}(value: A)->B => cast(B, value)

// Generic with const params and expressions
func constProduct!{N: s32, M: s32}()->s32 => N * M
func constDoubled!{N: s32}()->s32         => N + N

struct Box!{T}
{
    value: T
}

func makeBox!{T}(value: T)->Box!{T}
{
    return {value: value}
}

func unbox!{T}(box: Box!{T})->T => box.value

// Compile-time type assertions
#assert(#typeof(identity(42)) == s32)
#assert(#typeof(identity(true)) == bool)
#assert(#typeof(identity(3.14)) == f64)
#assert(#typeof(double(5)) == s32)
#assert(#typeof(double(1.0_f64)) == f64)
#assert(#typeof(castTo!{s32, f64}(1)) == f64)
#assert(#typeof(castTo!{bool, s32}(true)) == s32)
#assert(#typeof(makeBox(42)) == Box!{s32})
#assert(#typeof(makeBox("hi")) == Box!{string})
#assert(#typeof(makeBox(true).value) == bool)

#test
{
    Swag.require(minVal(3, 7) == 3)
    Swag.require(maxVal(3, 7) == 7)
    Swag.require(clamp(5, 0, 10) == 5)
    Swag.require(clamp(-5, 0, 10) == 0)
    Swag.require(clamp(15, 0, 10) == 10)
}

#test
{
    Swag.require(absValue(-5) == 5)
    Swag.require(absValue(5) == 5)
    Swag.require(absValue(0) == 0)
    Swag.require(absValue(-3.5) == 3.5)
}

#test
{
    Swag.require(addTwo(0) == 2)
    Swag.require(addTwo(10) == 12)
    Swag.require(addTwo(1.5) == 3.5)
}

#test
{
    Swag.require(castTo!{s32, f64}(42) == 42.0)
    Swag.require(castTo!{bool, s32}(true) == 1)
    Swag.require(castTo!{f64, s32}(3.7) == 3)
}

#test
{
    Swag.require(constProduct!{3, 4}() == 12)
    Swag.require(constProduct!{0, 100}() == 0)
    Swag.require(constDoubled!{7}() == 14)
}

#test
{
    let b = makeBox(99)
    Swag.require(b.value == 99)
    Swag.require(unbox(b) == 99)

    let b2 = makeBox(makeBox(42))
    Swag.require(b2.value.value == 42)
    Swag.require(unbox(b2).value == 42)
}
