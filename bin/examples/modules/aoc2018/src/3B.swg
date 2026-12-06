/*
--- Part Two ---
Amidst the chaos, you notice that exactly one claim doesn't overlap by even a single square inch of fabric with any other claim. If you can somehow draw attention to it, maybe the Elves will be able to make Santa's suit after all!

For example, in the claims above, only claim 3 is intact after all claims are made.

What is the ID of the only claim that doesn't overlap?
*/

using Core

func day3B()
{
    let dataPath = Path.combine(Path.directoryName(#file), "3.txt")
    let lines    = expect File.readAllLines(dataPath)

    var r = expect Parser.RegExp.create(#raw "#(\d+) @ (\d+),(\d+): (\d+)x(\d+)")

    var ids:  Array!{s32}
    var here: HashSet!{s32}
    ids.resize(1000 * 1000)
    here.reserve(1000)
    for l in lines
    {
        discard r.match(deref l)
        let id     = expect StrConv.toS32(r[1])
        let startX = expect StrConv.toS32(r[2])
        let startY = expect StrConv.toS32(r[3])
        let width  = expect StrConv.toS32(r[4])
        let height = expect StrConv.toS32(r[5])

        var alone = true
        for x in startX until startX + width
        {
            for y in startY until startY + height
            {
                let re = ids.ptr2(x, y, 1000)
                if deref re
                {
                    alone = false
                    here.remove(deref re)
                }

                deref re = id
            }
        }

        if alone
        {
            here.add(id)
        }
    }

    Swag.assert(here.count == 1)
    Swag.assert(here.contains(251))
}
