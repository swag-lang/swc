#global private

// Functional pipeline using closures: demonstrates capture semantics,
// higher-order functions, and closure chaining on fixed-size arrays.

const N = 8

// Basic lambda: double every element.
#test
{
    var src: [N] s32 = [1, 2, 3, 4, 5, 6, 7, 8]
    var dst: [N] s32

    let doubler: func||(s32)->s32 = func(x: s32)->s32 { return x * 2 }
    for i in src.count
    {
        dst[i] = doubler(src[i])
    }

    Swag.require(dst[0] == 2)
    Swag.require(dst[3] == 8)
    Swag.require(dst[7] == 16)
}

// Filter: keep only even numbers.
#test
{
    var src:   [N] s32 = [1, 2, 3, 4, 5, 6, 7, 8]
    var dst:   [N] s32
    var count: u32     = 0

    let isEven: func||(s32)->bool = func(x: s32)->bool { return x % 2 == 0 }
    for i in src.count
    {
        if isEven(src[i])
        {
            dst[count] = src[i]
            count      += 1
        }
    }

    Swag.require(count == 4)
    Swag.require(dst[0] == 2)
    Swag.require(dst[1] == 4)
    Swag.require(dst[2] == 6)
    Swag.require(dst[3] == 8)
}

// Reduce: sum using a combiner lambda.
#test
{
    var src: [N] s32 = [1, 2, 3, 4, 5, 6, 7, 8]

    let add:   func||(s32, s32)->s32 = func(a: s32, b: s32)->s32 { return a + b }
    var total: s32 = 0
    for i in src.count
    {
        total = add(total, src[i])
    }

    Swag.require(total == 36)
}

// Reduce: product.
#test
{
    var src:     [4] s32 = [2, 3, 4, 5]
    let mul:     func||(s32, s32)->s32 = func(a: s32, b: s32)->s32 { return a * b }
    var product: s32     = 1
    for i in src.count
    {
        product = mul(product, src[i])
    }

    Swag.require(product == 120)
}

// Closure with value capture: map with offset.
#test
{
    var src: [4] s32 = [10, 20, 30, 40]
    var dst: [4] s32

    var offset = 5
    let addOffset: func||(s32)->s32 = func|offset|(x: s32)->s32 { return x + offset }
    for i in src.count
    {
        dst[i] = addOffset(src[i])
    }

    Swag.require(dst[0] == 15)
    Swag.require(dst[1] == 25)
    Swag.require(dst[2] == 35)
    Swag.require(dst[3] == 45)
}

// Closure with reference capture: count how many pass the filter.
#test
{
    var src:      [N] s32 = [3, 7, 2, 9, 1, 8, 4, 6]
    var dst:      [N] s32
    var dstCount: u32     = 0

    var callCount: s32 = 0
    let aboveFive: func||(s32)->bool = func|ref callCount|(x: s32)->bool
    {
        callCount += 1
        return x > 5
    }

    for i in src.count
    {
        if aboveFive(src[i])
        {
            dst[dstCount] = src[i]
            dstCount      += 1
        }
    }

    Swag.require(dstCount == 4)
    Swag.require(callCount == cast(s32, N))
    Swag.require(dst[0] == 7)
    Swag.require(dst[1] == 9)
    Swag.require(dst[2] == 8)
    Swag.require(dst[3] == 6)
}

// Pipeline: square -> filter >10 -> sum.
#test
{
    var src:           [6] s32 = [1, 2, 3, 4, 5, 6]
    var mapped:        [6] s32
    var filtered:      [6] s32
    var filteredCount: u32     = 0

    let square: func||(s32)->s32      = func(x: s32)->s32 { return x * x }
    let gtTen:  func||(s32)->bool     = func(x: s32)->bool { return x > 10 }
    let add:    func||(s32, s32)->s32 = func(a: s32, b: s32)->s32 { return a + b }

    for i in src.count
    {
        mapped[i] = square(src[i])
    }

    for i in mapped.count
    {
        if gtTen(mapped[i])
        {
            filtered[filteredCount] = mapped[i]
            filteredCount += 1
        }
    }

    var result: s32 = 0
    for i in filteredCount
    {
        result = add(result, filtered[i])
    }

    // squares: 1, 4, 9, 16, 25, 36 -> >10: 16, 25, 36 -> sum: 77
    Swag.require(filteredCount == 3)
    Swag.require(result == 77)
}

// Multiple capture values.
#test
{
    var base       = 100
    var multiplier = 3
    let compute: func||(s32)->s32 = func|base, multiplier|(x: s32)->s32
    {
        return base + x * multiplier
    }

    Swag.require(compute(1) == 103)
    Swag.require(compute(10) == 130)
    Swag.require(compute(0) == 100)
}

// Struct capture.
struct Pair { a, b: s32 }

#test
{
    let pair:  Pair = Pair{a: 7, b: 4}
    let apply: func||(s32)->s32 = func|pair|(value: s32)->s32 { return pair.a + pair.b * value }
    Swag.require(apply(3) == 19)
    Swag.require(apply(0) == 7)
}

// Closure returned from factory function.
func makeCounter(start: s32)->(func||()->s32)
{
    var counter = start
    return func|var counter|()->s32
    {
        counter += 1
        return counter
    }
}

#test
{
    let counter = makeCounter(10)
    Swag.require(counter() == 11)
    Swag.require(counter() == 12)
    Swag.require(counter() == 13)
}

// Array of lambdas.
#test
{
    var ops: [3] maybe (func||(s32)->s32) = cast(maybe func||(s32)->s32, null)
    ops[0] = func(x: s32)->s32 { return x + 1 }
    ops[1] = func(x: s32)->s32 { return x * 2 }
    ops[2] = func(x: s32)->s32 { return x * x }

    var value: s32 = 3
    for i in ops.count
    {
        value = ops[i]!(value)
    }

    // 3 -> +1=4 -> *2=8 -> ^2=64
    Swag.require(value == 64)
}
