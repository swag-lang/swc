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
