const Inner = 0x7E7E7E7E7E7E7E7E_u64
const Steps: [4] u32 = [1, 8, 7, 9]

var g_Nodes: s64

// The empty places at the end of a row of stones of the other player that starts next to one of ours.
func movesOf(own, other: u64)->u64
{
    var result = 0_u64
    for step in Steps
    {
        let mask = step == 8 ? other : other & Inner
        var up   = mask & (own << step)
        var down = mask & (own >> step)
        for _ in 5
        {
            up   |= mask & (up << step)
            down |= mask & (down >> step)
        }

        result |= (up << step) | (down >> step)
    }

    return result & ~(own | other)
}

func flipsOf(own, other: u64, place: u32)->u64
{
    let stone  = 1_u64 << place
    var result = 0_u64
    for step in Steps
    {
        let mask = step == 8 ? other : other & Inner
        var row  = 0_u64
        var at   = (stone << step) & mask
        while at
        {
            row |= at
            at  <<= step
            if at & own
            {
                result |= row
                break
            }

            at &= mask
        }

        row = 0
        at  = (stone >> step) & mask
        while at
        {
            row |= at
            at  >>= step
            if at & own
            {
                result |= row
                break
            }

            at &= mask
        }
    }

    return result
}

func countOf(bits: u64)->s32 => cast(s32, Swag.countOnes(bits))

func valueOf(own, other: u64)->s32
{
    const Corners = 0x8100000000000081_u64
    var result = countOf(movesOf(own, other)) - countOf(movesOf(other, own))
    result += 8 * (countOf(own & Corners) - countOf(other & Corners))
    return result * 4 + countOf(own) - countOf(other)
}

func search(own, other: u64, depth, low, high: s32, hasPassed: bool)->s32
{
    g_Nodes += 1
    if depth == 0
    {
        return valueOf(own, other)
    }

    var moves = movesOf(own, other)
    if moves == 0
    {
        return hasPassed ? 1000 * (countOf(own) - countOf(other)) : -search(other, own, depth - 1, -high, -low, true)
    }

    var best = low
    while moves
    {
        let place = cast(u32, Swag.trailingZeros(moves))
        moves &= moves - 1
        let flips = flipsOf(own, other, place)
        let score = -search(other ^ flips, own ^ flips ^ (1_u64 << place), depth - 1, -high, -best, false)
        if score > best
        {
            best = score
            if best >= high
            {
                break
            }
        }
    }

    return best
}

#main
{
    var own   = 0x0000000810000000_u64
    var other = 0x0000001008000000_u64
    var seed  = 12345_u32
    var sum   = 0_s64
    for _ in 24
    {
        var moves = movesOf(own, other)
        if moves == 0
        {
            let old = own
            own   = other
            other = old
            continue
        }

        sum = sum * #wrap 31 + #wrap search(own, other, 7, -100000, 100000, false)

        // Any move, so that the boards differ.
        seed = seed * #wrap 1664525 + #wrap 1013904223
        for _ in (seed >> 8) % cast(u32, Swag.countOnes(moves))
        {
            moves &= moves - 1
        }

        let place = cast(u32, Swag.trailingZeros(moves))
        let flips = flipsOf(own, other, place)
        let next  = own ^ flips ^ (1_u64 << place)
        own   = other ^ flips
        other = next
    }

    Swag.print(g_Nodes, " ", sum, "\n")
}
