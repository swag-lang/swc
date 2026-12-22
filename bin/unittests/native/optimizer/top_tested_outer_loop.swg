#global private

// Both loops of a pair nest written with `while` test their counters at the top, and
// the outer step may reuse the next index the inner start was computed from. Once
// the nest is flattened whole, every pair must still be visited once and in order.
// A nest whose inner limit varies, or whose outer counter steps twice on some
// trips, keeps its loops and its results.

#[Swag.NoInline]
func whilePairs(order: [*] s32)->s32
{
    var count = 0
    var i     = 0
    while i < 5
    {
        var j = i + 1
        while j < 5
        {
            order[count] = i * 8 + j
            count        += 1
            j            += 1
        }

        i += 1
    }
    return count * 10 + i
}

#[Swag.NoInline]
func whilePairsUpTo(order: [*] s32, limit: s32)->s32
{
    var count = 0
    var i     = 0
    while i < 5
    {
        var j = i + 1
        while j < limit
        {
            order[count] = i * 8 + j
            count        += 1
            j            += 1
        }

        i += 1
    }
    return count * 10 + i
}

#[Swag.NoInline]
func skippingPairs(order: [*] s32, skip: s32)->s32
{
    var count = 0
    var i     = 0
    while i < 5
    {
        var j = i + 1
        while j < 5
        {
            order[count] = i * 8 + j
            count        += 1
            j            += 1
        }

        if i == skip
        {
            i += 1
        }

        i += 1
    }
    return count * 10 + i
}

#test
{
    const expected = [1, 2, 3, 4, 10, 11, 12, 19, 20, 28]

    var order: [16] s32
    Swag.require(whilePairs(order.buffer) == 105)
    for k in 10
    {
        Swag.require(order[k] == expected[k])
    }

    var bounded: [16] s32
    Swag.require(whilePairsUpTo(bounded.buffer, 5) == 105)
    for k in 10
    {
        Swag.require(bounded[k] == expected[k])
    }
    Swag.require(whilePairsUpTo(bounded.buffer, 3) == 35)
    Swag.require(bounded[0] == 1 and bounded[1] == 2 and bounded[2] == 10)

    // The trip of index 1 steps twice, so index 2 never runs.
    var skipped: [16] s32
    Swag.require(skippingPairs(skipped.buffer, 1) == 85)
    Swag.require(skipped[4] == 10 and skipped[6] == 12 and skipped[7] == 28)
    Swag.require(skippingPairs(skipped.buffer, 4) == 106)
}
