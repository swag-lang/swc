#global private

// A pair loop, `for j in i + 1 until N` inside `for i in N`, has a constant number of pairs
// although the inner trip count changes with the outer counter. The optimizer unrolls the
// outer loop and then every inner loop, so each pair addresses its two elements directly.
// The results must match the loops as written, for the nests that flatten and for the ones
// that stay loops.

const N = 5

struct Cell
{
    value:  s64
    weight: s64
}

// Ten pairs over five cells: each pair exchanges a share of its weights.
#[Swag.NoInline]
#[Swag.Optimize(true)]
func exchange(cells: [*] Cell)
{
    for i in N
    {
        let a = ref cells[i]
        for j in i + 1 until N
        {
            let b     = ref cells[j]
            let delta = (a.value - b.value) * (j - i)
            a.value -= delta * b.weight
            b.value += delta * a.weight
        }
    }
}

// The inner start does not follow the outer counter, so nothing fixes its trip count.
#[Swag.NoInline]
#[Swag.Optimize(true)]
func exchangeFrom(cells: [*] Cell, first: s64)
{
    for i in N
    {
        let a = ref cells[i]
        for j in first until N
        {
            let b = ref cells[j]
            a.value += b.weight * (j + i)
        }
    }
}

// Sixteen elements make a hundred and twenty pairs: too much code, the nest stays.
#[Swag.NoInline]
#[Swag.Optimize(true)]
func pairSum(values: [*] s64)->s64
{
    var total = 0_s64
    for i in 16
    {
        for j in i + 1 until 16
        {
            values[i] += values[j] & 3
            total     += values[i] * (j - i)
        }
    }

    return total
}

// A loop that runs exactly once keeps its body and nothing else.
#[Swag.NoInline]
#[Swag.Optimize(true)]
func lastCell(cells: [*] Cell)->s64
{
    var total = 0_s64
    for i in N - 1 until N
    {
        total += cells[i].value * cells[i].weight
    }
    return total
}

func exchangeReference(cells: [*] Cell)
{
    var i = 0
    while i < N
    {
        var j = i + 1
        while j < N
        {
            let delta = (cells[i].value - cells[j].value) * (j - i)
            cells[i].value -= delta * cells[j].weight
            cells[j].value += delta * cells[i].weight
            j += 1
        }

        i += 1
    }
}

#test
{
    var cells:    [N] Cell = [Cell{7, 1}, Cell{-3, 2}, Cell{11, -1}, Cell{4, 3}, Cell{-9, 2}]
    var expected: [N] Cell = [Cell{7, 1}, Cell{-3, 2}, Cell{11, -1}, Cell{4, 3}, Cell{-9, 2}]
    exchange(ref cells[0])
    exchangeReference(ref expected[0])
    for i in N
    {
        Swag.require(cells[i].value == expected[i].value and cells[i].weight == expected[i].weight)
    }
    Swag.require(cells[0].value == -3740 and cells[2].value == -82771 and cells[4].value == 127551)

    var plain: [N] Cell = [Cell{1, 1}, Cell{2, 2}, Cell{3, 3}, Cell{4, 4}, Cell{5, 5}]
    exchangeFrom(ref plain[0], 3)
    Swag.require(plain[0].value == 33 and plain[1].value == 43 and plain[2].value == 53)
    Swag.require(plain[3].value == 63 and plain[4].value == 73)

    var values: [16] s64
    for i in 16
    {
        values[i] = i * 7 + 1
    }
    let total = pairSum(ref values[0])
    Swag.require(total == 25596)
    Swag.require(values[0] == 24 and values[14] == 101 and values[15] == 106)

    let last = lastCell(ref plain[0])
    Swag.require(last == 365)
}
