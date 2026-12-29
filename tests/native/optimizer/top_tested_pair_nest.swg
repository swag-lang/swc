#global private

// `for i in N { for var j = i + 1; j < N; j += k {...} }` tests the inner counter at
// the top, so the last outer copy runs no inner trip. A nest like this may be
// flattened whole once each inner start folds to a constant. Every ordered pair
// must still be visited once, in order, with its own indices, as many times as
// the outer steps ask.

#[Swag.NoInline]
func pairExchange(values, flows: [*] s64, steps: u32)
{
    for _ in steps
    {
        for i in 5
        {
            for var j = i + 1; j < 5; j += 1
            {
                let d = values[i] - values[j]
                flows[i] -= d * (cast(s64, j) + 1)
                flows[j] += d * (cast(s64, i) + 2)
            }
        }

        for i in 5
        {
            values[i] += flows[i] % 17
        }
    }
}

#[Swag.NoInline]
func evenPairs(order: [*] u64)->u64
{
    var count = 0_u64
    for i in 7
    {
        for var j = i + 2; j < 8; j += 2
        {
            order[count] = i * 8 + j
            count        += 1
        }
    }
    return count
}

#[Swag.NoInline]
func countFromOne(values: [*] s64)->s64
{
    var total = 0_s64
    for var j = 1; j < 6; j += 1
    {
        total = total * 3 + values[j]
    }
    return total
}

// The same exchange over an explicit pair list.
func pairExchangeReference(values, flows: [*] s64, steps: u32)
{
    var pairs: [20] u64
    var count = 0_u64
    for i in 5_u64
    {
        for j in 5_u64
        {
            if j > i
            {
                pairs[count]     = i
                pairs[count + 1] = j
                count            += 2
            }
        }
    }

    for _ in steps
    {
        for p in 10
        {
            let i = pairs[p * 2]
            let j = pairs[p * 2 + 1]
            let d = values[i] - values[j]
            flows[i] -= d * (cast(s64, j) + 1)
            flows[j] += d * (cast(s64, i) + 2)
        }

        for i in 5
        {
            values[i] += flows[i] % 17
        }
    }
}

#test
{
    for steps in 4_u32
    {
        var values:   [5] s64 = [3, -7, 11, 2, 5]
        var flows:    [5] s64 = [1, 0, -2, 4, 0]
        var expected: [5] s64 = [3, -7, 11, 2, 5]
        var expFlows: [5] s64 = [1, 0, -2, 4, 0]
        pairExchange(values.buffer, flows.buffer, steps)
        pairExchangeReference(expected.buffer, expFlows.buffer, steps)
        for i in 5
        {
            Swag.require(values[i] == expected[i])
            Swag.require(flows[i] == expFlows[i])
        }
    }

    var order: [16] u64
    Swag.require(evenPairs(order.buffer) == 12)
    const expectedOrder = [2_u64, 4, 6, 11, 13, 15, 20, 22, 29, 31, 38, 47]
    for i in 12
    {
        Swag.require(order[i] == expectedOrder[i])
    }

    var digits: [6] s64 = [100, 1, 2, 3, 4, 5]
    Swag.require(countFromOne(digits.buffer) == 1 * 81 + 2 * 27 + 3 * 9 + 4 * 3 + 5)
}
