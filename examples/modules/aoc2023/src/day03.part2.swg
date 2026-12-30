#global #[Swag.StrictSafety]

/*
--- Part Two ---
The engineer finds the missing part and installs it in the engine! As the engine springs to life, you jump in the closest gondola, finally ready to ascend to the water source.

You don't seem to be going very fast, though. Maybe something is still wrong? Fortunately, the gondola has a phone labeled "help", so you pick it up and the engineer answers.

Before you can explain the situation, she suggests that you look out the window. There stands the engineer, holding a phone in one hand and waving with the other. You're going so slowly that you haven't even left the station. You exit the gondola.

The missing part wasn't the only issue - one of the gears in the engine is wrong. A gear is any * symbol that is adjacent to exactly two part numbers. Its gear ratio is the result of multiplying those two numbers together.

This time, you need to find the gear ratio of every gear and add them all up so that the engineer can figure out which gear needs to be replaced.

Consider the same engine schematic again:

467..114..
...*......
..35..633.
......#...
617*......
.....+.58.
..592.....
......755.
...$.*....
.664.598..
In this schematic, there are two gears. The first is in the top left; it has part numbers 467 and 35, so its gear ratio is 16345. The second gear is in the lower right; its gear ratio is 451490. (The * adjacent to 617 is not a gear because it is only adjacent to one part number.) Adding up all of the gear ratios produces 467835.

What is the sum of all of the gear ratios in your engine schematic?
*/

using Core

func day3B()
{
    let lines = readPuzzleLines("day03.txt")

    var symbols: Array!{struct { s, x, y: s32 }}
    var nums:    Array!{struct { num, x, lx, y: s32 }}
    var parts:   Array!{struct { num, x, lx, y: s32 }}

    for l, y in lines
    {
        let length = cast(s32, l.length)
        for var x = 0; x < length; x += 1
        {
            var c = l[x]
            if c >= '0' and c <= '9'
            {
                let sx  = x
                var num = 0
                while x < length
                {
                    c = l[x]
                    if c < '0' or c > '9'
                    {
                        break
                    }

                    num *= 10
                    num += c - '0'
                    x   += 1
                }

                nums.add({num, x: sx, lx: x - 1, y: cast(s32, y)})
            }

            if c != '.' and x < length
            {
                symbols.add({s: c, x, y: cast(s32, y)})
            }
        }
    }

    let hasSymbol = func|ref symbols|(x, y: s32)->bool
    {
        for s in symbols
        {
            if s.x == x and s.y == y
            {
                return true
            }
        }

        return false
    }

    var total = 0_u64
    for n in nums
    {
        for x in n.x to n.lx
        {
            if hasSymbol(x, n.y - 1) or
               hasSymbol(x, n.y + 1) or
               hasSymbol(x - 1, n.y - 1) or
               hasSymbol(x - 1, n.y) or
               hasSymbol(x - 1, n.y + 1) or
               hasSymbol(x + 1, n.y - 1) or
               hasSymbol(x + 1, n.y) or
               hasSymbol(x + 1, n.y + 1)
            {
                parts.add({num: n.num, x: n.x, lx: n.lx, y: n.y})
                break
            }
        }
    }

    for s in symbols
    {
        if s.s != '*'
        {
            continue
        }

        var gear = 1
        var cpt  = 0
        for n in parts
        {
            if n.y < s.y - 1 or n.y > s.y + 1
            {
                continue
            }

            if s.x >= n.x - 1 and s.x <= n.lx + 1
            {
                gear *= n.num
                cpt  += 1
            }
        }

        if cpt == 2
        {
            total += gear
        }
    }

    Swag.assert(total == 93994191)
}
