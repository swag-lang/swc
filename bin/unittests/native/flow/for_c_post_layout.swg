// The post statement of a C-style loop is laid out behind the body, where it
// executes. Control that enters it from the body, from a `continue`, or from
// inside the post statement itself must still reach the same code.

#global private

#[Swag.NoInline]
func traceSteps(limit: s32)->s64
{
    // The post statement runs its own C-style loop and records every visit.
    var trace = 0_s64
    for var i = 0; i < limit; for var j = 0; j < 2; j += 1
    {
        trace = trace * 10 + 1
        i     += 1
    }
    {
        if i == 2
        {
            continue
        }
        trace = trace * 10 + 7
    }

    return trace
}

#[Swag.NoInline]
func firstSquareAbove(values: const [..] s32, limit: s32)->s32
{
    // An early return leaves from the body, before the post statement runs.
    for var i = 0_u64; i < values.count; i += 1
    {
        let square = values[i] * values[i]
        if square > limit
        {
            return square
        }
    }

    return -1
}

#[Swag.NoInline]
func deferredSum(limit: s32)->s32
{
    // Deferred statements of the body run before the post statement.
    var sum = 0
    for var i = 0; i < limit; i += 1
    {
        defer sum += i * 100
        if i % 2 == 0
        {
            continue
        }
        sum += i
    }

    return sum
}

#[Swag.NoInline]
func nestedSieve(n: u64)->u64
{
    // Two nested C-style loops whose inner bound depends on the outer index.
    var flags: [64] bool
    var count = 0_u64
    for var i = 2_u64; i < n; i += 1
    {
        if flags[i]
        {
            continue
        }
        count += 1
        for var j = i * i; j < n; j += i
        {
            flags[j] = true
        }
    }

    return count
}

#test
{
    Swag.require(traceSteps(0) == 0)
    Swag.require(traceSteps(4) == 71111)
    Swag.require(traceSteps(6) == 71111711)

    let values: [5] s32 = [1, 3, 2, 6, 4]
    Swag.require(firstSquareAbove(values, 8) == 9)
    Swag.require(firstSquareAbove(values, 30) == 36)
    Swag.require(firstSquareAbove(values, 40) == -1)

    Swag.require(deferredSum(0) == 0)
    Swag.require(deferredSum(4) == 604)

    Swag.require(nestedSieve(2) == 0)
    Swag.require(nestedSieve(30) == 10)
    Swag.require(nestedSieve(64) == 18)
}
