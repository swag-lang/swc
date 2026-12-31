// Rows of unsigned costs, where each element is the smallest of the one before plus one, the one above plus one,
// and the one above on the left plus one when two bytes differ. The loops say it in different ways, and the
// ones that only look alike must keep their own result.

#global private
using Swag

const Len = 611

var g_Text: [Len + 8] u8
var g_Row:  [Len + 1] u32

// The reference: a plain loop on the same costs that the optimizer does not rewrite.
#[Swag.Optimize(false)]
func reference(row: [..] u32, key: u8, start, shift: s64, insert, delete, change: u32, same: bool)
{
    var corner = row[start - 1]
    var left   = corner
    for x in start to Len
    {
        let up    = row[x]
        let differ = same ? g_Text[x + shift] == key : g_Text[x + shift] != key
        var best   = corner + #wrap (differ ? change : 0)
        if up + #wrap delete < best
        {
            best = up + #wrap delete
        }

        if left + #wrap insert < best
        {
            best = left + #wrap insert
        }

        row[x] = best
        left   = best
        corner = up
    }
}

#[Swag.NoInline]
func minOfNeighbors(key: u8)
{
    var corner = g_Row[0]
    for x in 1 to Len
    {
        let above = g_Row[x]
        let other = corner + #wrap (g_Text[x - 1] != key ? 1_u32 : 0)
        g_Row[x] = Swag.min(other, Swag.min(g_Row[x - 1], above) + #wrap 1)
        corner   = above
    }
}

#[Swag.NoInline]
func threeTerms(wanted: u8)
{
    var diagonal = g_Row[0]
    var left     = g_Row[0]
    for position in 1 to Len
    {
        let above = g_Row[position]
        let step  = Swag.min(1_u32 + #wrap above, left + #wrap 1)
        let best  = Swag.min(step, (wanted != g_Text[position - 1] ? 1_u32 : 0) + #wrap diagonal)
        diagonal = above
        left     = best
        g_Row[position] = best
    }
}

// Starts at the fifth element, and reads the bytes from the start.
#[Swag.NoInline]
func fromTheFifth(key: u8)
{
    var corner = g_Row[4]
    var left   = g_Row[4]
    for x in 5 to Len
    {
        let above = g_Row[x]
        let value = Swag.min(Swag.min(above, left) + #wrap 1, corner + #wrap (g_Text[x - 5] != key ? 1_u32 : 0))
        g_Row[x] = value
        left     = value
        corner   = above
    }
}

// An insertion costs two.
#[Swag.NoInline]
func costlyInsertion(key: u8)
{
    var corner = g_Row[0]
    var left   = g_Row[0]
    for x in 1 to Len
    {
        let above = g_Row[x]
        let value = Swag.min(Swag.min(above + #wrap 1, left + #wrap 2), corner + #wrap (g_Text[x - 1] != key ? 1_u32 : 0))
        g_Row[x] = value
        left     = value
        corner   = above
    }
}

// A change costs two.
#[Swag.NoInline]
func costlyChange(key: u8)
{
    var corner = g_Row[0]
    var left   = g_Row[0]
    for x in 1 to Len
    {
        let above = g_Row[x]
        let value = Swag.min(Swag.min(above, left) + #wrap 1, corner + #wrap (g_Text[x - 1] != key ? 2_u32 : 0))
        g_Row[x] = value
        left     = value
        corner   = above
    }
}

// Pays for the bytes that are the same.
#[Swag.NoInline]
func paysWhenSame(key: u8)
{
    var corner = g_Row[0]
    var left   = g_Row[0]
    for x in 1 to Len
    {
        let above = g_Row[x]
        let value = Swag.min(Swag.min(above, left) + #wrap 1, corner + #wrap (g_Text[x - 1] == key ? 1_u32 : 0))
        g_Row[x] = value
        left     = value
        corner   = above
    }
}

// The element on the left is two back.
#[Swag.NoInline]
func skipsOne(key: u8)
{
    var corner = g_Row[1]
    for x in 2 to Len
    {
        let above = g_Row[x]
        let value = Swag.min(Swag.min(above, g_Row[x - 2]) + #wrap 1, corner + #wrap (g_Text[x - 1] != key ? 1_u32 : 0))
        g_Row[x] = value
        corner   = above
    }
}

func fill(seed: u32, base: u32)
{
    var state = seed
    for i in Len + 8
    {
        state     = state * #wrap 1664525 + #wrap 1013904223
        g_Text[i] = cast(u8, state >> 24 & 3)
    }

    for i in Len + 1
    {
        state    = state * #wrap 1664525 + #wrap 1013904223
        g_Row[i] = base + #wrap (state >> 25)
    }
}

func same(shape: func(u8), start, shift: s64, insert, delete, change: u32, isSame: bool)->bool
{
    // Costs near the wrapping value keep the scalar loop.
    for base in [0_u32, 0x7FFFFF00, 0x80000000, 0xFFFFF000]
    {
        for key in 5_u32
        {
            var expected: [Len + 1] u32
            fill(key * 77 + 3, base)
            expected = g_Row
            reference(expected, cast(u8, key), start, shift, insert, delete, change, isSame)
            shape(cast(u8, key))
            for i in Len + 1 where g_Row[i] != expected[i]
            {
                return false
            }
        }
    }

    return true
}

// The plain form of `skipsOne`.
#[Swag.Optimize(false)]
func plainSkipsOne(row: [..] u32, key: u8)
{
    var corner = row[1]
    for x in 2 to Len
    {
        let above = row[x]
        var value = corner + #wrap (g_Text[x - 1] != key ? 1_u32 : 0)
        let other = Swag.min(above, row[x - 2]) + #wrap 1
        if other < value
        {
            value = other
        }

        row[x] = value
        corner = above
    }
}

func sameAsPlain(key: u8)->bool
{
    var expected: [Len + 1] u32
    fill(11, 0)
    expected = g_Row
    plainSkipsOne(expected, key)
    skipsOne(key)
    for i in Len + 1 where g_Row[i] != expected[i]
    {
        return false
    }

    return true
}

#test
{
    Swag.require(same(ref minOfNeighbors, 1, -1, 1, 1, 1, false))
    Swag.require(same(ref threeTerms, 1, -1, 1, 1, 1, false))
    Swag.require(same(ref fromTheFifth, 5, -5, 1, 1, 1, false))
    Swag.require(same(ref costlyInsertion, 1, -1, 2, 1, 1, false))
    Swag.require(same(ref costlyChange, 1, -1, 1, 1, 2, false))
    Swag.require(sameAsPlain(3))
    Swag.require(same(ref paysWhenSame, 1, -1, 1, 1, 1, true))
}
