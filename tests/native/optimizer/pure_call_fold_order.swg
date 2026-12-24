#global private

// An optional fold of a pure call with constant arguments waits for the callee's analysis, so the
// outcome does not depend on which body finishes first. Recursion, mutual recursion and helper
// chains must all compile and keep their values.

func foldFib(n: s64)->s64
{
    if n < 2
    {
        return n
    }

    return foldFib(n - 1) + foldFib(n - 2)
}

func foldIsEven(n: s64)->bool
{
    if n == 0
    {
        return true
    }

    return foldIsOdd(n - 1)
}

func foldIsOdd(n: s64)->bool
{
    if n == 0
    {
        return false
    }

    return foldIsEven(n - 1)
}

func foldTwice(n: s64)->s64 => n * 2
func foldChain(n: s64)->s64 => foldTwice(foldTwice(n)) + 1

// The caller is analyzed before its callees: its purity must not depend on that order.
func foldOuter(n: s64)->s64  => foldMiddle(n) + 1
func foldMiddle(n: s64)->s64 => foldInner(n) * 2
func foldInner(n: s64)->s64  => n + 3

#test
{
    Swag.require(foldFib(20) == 6765)
    Swag.require(foldIsEven(10) and not foldIsOdd(10))
    Swag.require(foldChain(5) == 21)
    Swag.require(foldOuter(2) == 11)
}
