#global private
#global #[Swag.Safety(.Overflow, true), Swag.Safety(.BoundCheck, true)]

const Last = 96_s32
var row: [Last + 1] s32

#[Swag.NoInline, Swag.Optimize(true)]
func update(distance, amount: s32)
{
    var i = Last
    while i >= distance
    {
        let next = row[i - distance] + amount
        if next > row[i]
        {
            row[i] = next
        }

        i -= 1
    }
}

#test
{
    for distance in 0_s32 to Last + 1
    {
        for i in 0_s32 to Last
        {
            row[i] = i
        }

        update(distance, 100)
        for i in 0_s32 to Last
        {
            Swag.require(row[i] == (i < distance ? i : i - distance + 100))
        }
    }
}

// The entry condition cannot justify a negative subtrahend. The first
// subtraction either overflows or produces an index beyond the array.
#test
{
    Swag.memset(ref row, 0, #sizeof(row))
    for distance in [-1_s32, Swag.S32.Min]
    {
        let caught = Swag.catchPanic(func|distance|() { update(distance, 1) })
        Swag.require(caught.raised and row[Last] == 0)
    }
}

// The addition still needs a check. Earlier stores must survive its failure.
#test
{
    for stop in 1_s32 to Last
    {
        Swag.memset(ref row, 0, #sizeof(row))
        row[stop - 1] = Swag.S32.Max
        let caught = Swag.catchPanic(func() { update(1, 1) })
        Swag.require(caught.raised)
        for i in stop to Last
        {
            Swag.require(row[i] == (i == stop ? 0 : 1))
        }
    }
}
