#global private

// A function returning `x op self(...)` with an associative and commutative integer operation
// runs its last self-call as a loop carrying an accumulator. Each shape is checked against a
// loop computing the same value; subtraction, floats and a call with many parameters keep their
// recursion and must still be right.

#[Swag.NoInline]
func fib(n: s64)->s64
{
    if n < 2
    {
        return n
    }

    return fib(n - 1) + #wrap fib(n - 2)
}

#[Swag.NoInline]
func sumTo(n: u64)->u64
{
    if n == 0
    {
        return 0
    }

    return n + #wrap sumTo(n - 1)
}

#[Swag.NoInline]
func factorial(n: u64)->u64
{
    if n <= 1
    {
        return 1
    }

    return n * #wrap factorial(n - 1)
}

#[Swag.NoInline]
func foldXor(n: u32)->u32
{
    if n == 0
    {
        return 0x5A5A
    }

    return (n * #wrap 2654435761) ^ foldXor(n - 1)
}

#[Swag.NoInline]
func fib32(n: s32)->s32
{
    if n < 2
    {
        return n
    }

    return fib32(n - 1) + #wrap fib32(n - 2)
}

#[Swag.NoInline]
func alternate(n: s64)->s64
{
    if n <= 0
    {
        return 0
    }

    return n - alternate(n - 1)
}

#[Swag.NoInline]
func halves(n: f64)->f64
{
    if n < 1.0
    {
        return n
    }

    return n + halves(n * 0.5)
}

#[Swag.NoInline]
func weighted(n, a, b, c, d, e: s64)->s64
{
    if n <= 0
    {
        return a + b + c + d + e
    }

    return n * e + weighted(n - 1, b, c, d, e, a)
}

#test
{
    var a = 0_s64
    var b = 1_s64
    for i in 30
    {
        Swag.require(fib(cast(s64, i)) == a)
        let next = a + b
        a = b
        b = next
    }

    Swag.require(sumTo(0) == 0)
    Swag.require(sumTo(1000) == 500500)

    var fact = 1_u64
    for i in 1 to 25
    {
        fact = fact * #wrap cast(u64, i)
        Swag.require(factorial(cast(u64, i)) == fact)
    }

    var x = 0x5A5A_u32
    for i in 1 to 100
    {
        x = x ^ (cast(u32, i) * #wrap 2654435761)
    }

    Swag.require(foldXor(100) == x)

    var p = 0_s32
    var q = 1_s32
    for i in 25
    {
        Swag.require(fib32(cast(s32, i)) == p)
        let next = p + q
        p = q
        q = next
    }

    Swag.require(alternate(1) == 1)
    Swag.require(alternate(2) == 1)
    Swag.require(alternate(5) == 3)
    Swag.require(halves(8.0) == 15.5)

    var w        = [1_s64, 2, 3, 4, 5]
    var expected = 0_s64
    var n        = 7_s64
    while n > 0
    {
        expected += n * w[4]
        let first = w[0]
        w[0] = w[1]
        w[1] = w[2]
        w[2] = w[3]
        w[3] = w[4]
        w[4] = first
        n    -= 1
    }

    expected += w[0] + w[1] + w[2] + w[3] + w[4]
    Swag.require(weighted(7, 1, 2, 3, 4, 5) == expected)
}
