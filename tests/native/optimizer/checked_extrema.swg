#global private
#global #[Swag.Safety(.Overflow, true)]

const Width = 67
var rows:   [2][Width] s32
var values: [Width + 2] s32
var bias:   s32

#[Swag.NoInline, Swag.Optimize(true)]
func improve(from, into: s64, delta: s32)
{
    let source = from & 1
    let dest   = into & 1
    for i in Width
    {
        if delta + rows[source][i] < rows[dest][i]
        {
            rows[dest][i] = delta + rows[source][i]
        }
    }
}

// Include both signs of overflow, each possible position and a second failure at the end.
#test
{
    for delta in [1_s32, -1]
    {
        bias = delta
        for stop in Width
        {
            for i in Width
            {
                rows[0][i] = i == stop or i == Width - 1 ? (delta > 0 ? Swag.S32.Max : Swag.S32.Min) : 0
                rows[1][i] = 100
            }

            let caught = Swag.catchPanic(func() { improve(0, 1, bias) })
            Swag.require(caught.raised)
            for i in Width
            {
                Swag.require(rows[1][i] == (i < stop ? delta : 100))
            }
        }
    }
}

// Only the selected lanes can change, including in a pair with one empty mask.
#test
{
    const Changed = [3, 10, 18, 62, 66]
    for i in Width
    {
        rows[0][i] = 10
        rows[1][i] = 4
    }

    for i in Changed
    {
        rows[1][i] = 100
    }

    improve(0, 1, 1)
    for i in Width
    {
        var expected = 4
        for index in Changed where index == i
        {
            expected = 11
        }

        Swag.require(rows[1][i] == expected)
    }
}

// The smallest bias still fits at each end of the row, even in place.
#test
{
    for i in Width
    {
        rows[1][i] = i & 1 ? Swag.S32.Max : 0
    }

    improve(1, 1, Swag.S32.Min)
    for i in Width
    {
        Swag.require(rows[1][i] == (i & 1 ? -1 : Swag.S32.Min))
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func propagate(first, second: s64, delta: s32)
{
    for i in Width
    {
        if delta + values[first + i] < values[second + i]
        {
            values[second + i] = delta + values[first + i]
        }
    }
}

// Every original input admits the addition, but one write changes the next input.
#test
{
    for i in Width + 2
    {
        values[i] = 0
    }

    values[1] = Swag.S32.Min + 1
    let caught = Swag.catchPanic(func() { propagate(1, 2, -1) })
    Swag.require(caught.raised)
    Swag.require(values[2] == Swag.S32.Min and values[3] == 0)
}

var scores: [Width] s32
var shifts: [3] s32
var gains:  [3] s32

#[Swag.NoInline, Swag.Optimize(true)]
func updateScores()
{
    for i in 3
    {
        var index = cast(s32, Width - 1)
        while index >= shifts[i]
        {
            let total = scores[index - shifts[i]] + gains[i]
            if total > scores[index]
            {
                scores[index] = total
            }

            index -= 1
        }
    }
}

// Read the original lower elements even when source and destination overlap.
// Include a short pass and an empty pass after the long one.
#test
{
    shifts = [1, 66, 67]
    gains  = [1, 3, Swag.S32.Max]
    for i in Width
    {
        scores[i] = 0
    }

    updateScores()
    for i in Width
    {
        Swag.require(scores[i] == (i == 0 ? 0 : i == Width - 1 ? 3 : 1))
    }
}

#test
{
    shifts = [1, 1, 1]
    gains  = [1, 1, 1]
    for stop in Width - 1
    {
        for i in Width
        {
            scores[i] = i == stop ? Swag.S32.Max : 0
        }

        let caught = Swag.catchPanic(func() { updateScores() })
        Swag.require(caught.raised)
        for i in Width
        {
            let expected = i == stop ? Swag.S32.Max : i > stop + 1 ? 1 : 0
            Swag.require(scores[i] == expected)
        }
    }
}
