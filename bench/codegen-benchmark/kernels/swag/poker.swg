const N = 8000000

var g_Deck: [52] u8
var g_Seed: u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func highest(ranks: u32)->u32 => ranks ? 31 - Swag.leadingZeros(ranks) : 0

// Returns the highest rank of five that follow each other, an ace counting below the two as well, or zero.
func straight(ranks: u32)->u32
{
    let all = ranks << 1 | ranks >> 12
    return highest((all & (all >> 1) & (all >> 2) & (all >> 3) & (all >> 4)) << 4)
}

func top(ranks, count: u32)->u32
{
    var left = ranks
    var kept = 0_u32
    for _ in count
    {
        if left == 0
        {
            break
        }

        let one = 1_u32 << highest(left)
        kept |= one
        left ^= one
    }

    return kept
}

// Returns the best hand of five among seven cards: its kind, then the ranks that decide.
func valueOf(cards: [*] const u8)->u32
{
    var suits: [4] u32
    var once, twice, thrice, four = 0_u32
    for i in 7
    {
        let bit = 1_u32 << (cards[i] / 4)
        suits[cards[i] % 4] |= bit
        four   |= thrice & bit
        thrice |= twice & bit
        twice  |= once & bit
        once   |= bit
    }

    for suit in suits where Swag.countOnes(suit) >= 5
    {
        let run = straight(suit)
        return run ? 8 << 26 | run : 5 << 26 | top(suit, 5)
    }

    if four
    {
        return 7 << 26 | highest(four) << 13 | top(once & ~four, 1)
    }

    let three = 1_u32 << highest(thrice)
    if thrice and twice & ~three
    {
        return 6 << 26 | highest(thrice) << 13 | highest(twice & ~three)
    }

    let run = straight(once)
    if run
    {
        return 4 << 26 | run
    }

    if thrice
    {
        return 3 << 26 | highest(thrice) << 13 | top(once & ~three, 2)
    }

    let pairs = top(twice, 2)
    if pairs & (pairs - #wrap 1)
    {
        return 2 << 26 | pairs << 13 | top(once & ~pairs, 1)
    }

    return twice ? 1 << 26 | pairs << 13 | top(once & ~pairs, 3) : top(once, 5)
}

#main
{
    var kinds: [9] s64
    var wins = 0_s64
    var sum  = 0_u64
    var last = 0_u32
    for i in 52
    {
        g_Deck[i] = cast(u8, i)
    }

    for _ in N
    {
        for i in 7_u32
        {
            let j    = i + next() % (52 - i)
            let card = g_Deck[j]
            g_Deck[j] = g_Deck[i]
            g_Deck[i] = card
        }

        let value = valueOf(cast([*] const u8, ref g_Deck[0]))
        kinds[value >> 26] += 1
        wins += value > last ? 1 : 0
        sum  = sum * #wrap 31 + #wrap value
        last = value
    }

    for kind in kinds
    {
        Swag.print(kind, " ")
    }

    Swag.print(wins, " ", sum, "\n")
}
