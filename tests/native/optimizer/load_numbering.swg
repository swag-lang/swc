#global private

// The byte a scanner compares is the byte it consumes: value numbering feeds
// both from one load. Every case below checks the value, and that a write in
// between — a store, a call — is still honoured by a fresh load.

#[Swag.Optimize(true)]
func parseDigits(text: [*] u8, start, eol: u64)->u64
{
    var p   = start
    var qty = 0_u64
    while p < eol and text[p] != ','
    {
        qty = qty * 10 + cast(u64, (text[p] - 48))
        p   += 1
    }

    return qty
}

#[Swag.Optimize(true)]
func sameCellTwice(buf: [*] s32)->s32
{
    return buf[2] + buf[2]
}

#[Swag.Optimize(true)]
func storeBetweenLoads(buf: [*] s32)->s32
{
    let a = buf[0]
    buf[0] = a + 5
    let b = buf[0]
    return b - a
}

#[Swag.NoInline]
func bump(buf: [*] s32)
{
    buf[1] += 1
}

#[Swag.Optimize(true)]
func callBetweenLoads(buf: [*] s32)->s32
{
    let a = buf[1]
    bump(buf)
    let b = buf[1]
    return b - a
}

#[Swag.Optimize(true)]
func storeThroughOtherPointer(buf, other: [*] s32)->s32
{
    let a = buf[3]
    other[0] = a + 7
    let b = buf[3]
    return b - a
}

const Count = 64

var g_Cells: [Count] u32

// `g_Cells[i]` read once for the sum and again behind `i > 0` is one load: the second
// read goes through the address kept for it, which names the same cell.
#[Swag.Optimize(true)]
func weightedSorted()->u64
{
    var c  = 0_u64
    var ok = 1
    for i in Count
    {
        c += cast(u64, g_Cells[i]) * cast(u64, i + 1)
        if i > 0 and g_Cells[i - 1] > g_Cells[i]
        {
            ok = 0
        }
    }

    return c * 2 + cast(u64, ok)
}

// A store to the cell between the two reads keeps the second load: reusing the first would
// see `3 * i` instead of the 7 just written and count the first two cells as unsorted.
#[Swag.Optimize(true)]
func weightedAfterStore(other: [*] u32)->u64
{
    var c = 0_u64
    for i in Count
    {
        c        += cast(u64, g_Cells[i])
        other[i] = 7
        if i > 0 and g_Cells[i - 1] > g_Cells[i]
        {
            c += 1000
        }
    }

    return c
}

#test
{
    var digits: [8] u8 = ['1', '2', '3', ',', '4', '5', '\n', 0]
    Swag.require(parseDigits(ref digits[0], 0, 7) == 123)
    Swag.require(parseDigits(ref digits[0], 4, 6) == 45)

    var buf: [4] s32 = [10, 20, 30, 40]
    Swag.require(sameCellTwice(ref buf[0]) == 60)
    Swag.require(storeBetweenLoads(ref buf[0]) == 5)
    Swag.require(buf[0] == 15)
    Swag.require(callBetweenLoads(ref buf[0]) == 1)
    Swag.require(buf[1] == 21)
    Swag.require(storeThroughOtherPointer(ref buf[0], ref buf[3]) == 7)
    Swag.require(buf[3] == 47)

    for i in Count
    {
        g_Cells[i] = cast(u32, i * 3)
    }

    Swag.require(weightedSorted() == 524161)
    g_Cells[10] = 1
    Swag.require(weightedSorted() == 523522)

    for i in Count
    {
        g_Cells[i] = cast(u32, i * 3)
    }

    Swag.require(weightedAfterStore(ref g_Cells[0]) == 6048)
}
