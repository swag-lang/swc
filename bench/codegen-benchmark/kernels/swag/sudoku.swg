struct Board
{
    rows, columns, squares: [9] u16
    cells: [81] u8
    tries: s64
}

const Puzzles: [4] string = [
    "800000000003600000070090200050007000000045700000100030001000068008500010090000400",
    "000000010400000000020000000000050407008000300001090000300400200050100000000806000",
    "000000907000420180000705026100904000050000040000507009920108000034059000507000000",
    "100007090030020008009600500005300900010080002600004000300000010040000007007000300"]

func bits(value: u32)->s32
{
    var v = value
    var n = 0_s32
    while v != 0
    {
        v &= v - 1
        n += 1
    }

    return n
}

func lowest(value: u32)->s32
{
    var v = value
    var n = 0_s32
    while (v & 1) == 0
    {
        v >>= 1
        n += 1
    }

    return n
}

impl Board
{
    mtd put(at, digit: s32)
    {
        let bit = cast(u16, 1_u32 << cast(u32, digit))
        let r   = at / 9
        let c   = at % 9
        .rows[r]    ^= bit
        .columns[c] ^= bit
        .squares[r / 3 * 3 + c / 3] ^= bit
    }

    mtd const freeOf(at: s32)->u32
    {
        let r = at / 9
        let c = at % 9
        return ~cast(u32, .rows[r] | .columns[c] | .squares[r / 3 * 3 + c / 3]) & 0x1FF
    }

    mtd solve()->bool
    {
        var best    = -1_s32
        var least   = 10_s32
        var choices = 0_u32
        for at in 81_s32 where .cells[at] == 0
        {
            let free = .freeOf(at)
            let n    = bits(free)
            if n < least
            {
                least   = n
                best    = at
                choices = free
                if n < 2
                {
                    break
                }
            }
        }

        if best < 0
        {
            return true
        }

        while choices != 0
        {
            let digit = lowest(choices)
            choices      &= choices - 1
            .tries       += 1
            .cells[best] = cast(u8, digit + 1)
            .put(best, digit)
            if .solve()
            {
                return true
            }

            .cells[best] = 0
            .put(best, digit)
        }

        return false
    }
}

#main
{
    var tries, solved: s64
    var sum = 0_u64
    for round in 120_s32
    {
        for puzzle in Puzzles
        {
            var b: Board
            for i in 81_s32
            {
                let from  = (round & 1) != 0 ? 80 - i : i
                var digit = cast(s32, puzzle[from] - '0')
                if digit != 0
                {
                    digit = (digit + round) % 9 + 1
                }

                b.cells[i] = cast(u8, digit)
                if digit != 0
                {
                    b.put(i, digit - 1)
                }
            }

            solved += b.solve() ? 1 : 0
            tries  += b.tries
            for i in 81
            {
                sum = sum * #wrap 31 + #wrap b.cells[i]
            }
        }
    }

    Swag.print(solved, " ", tries, " ", sum, "\n")
}
