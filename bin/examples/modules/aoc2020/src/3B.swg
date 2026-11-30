/*
--- Part Two ---
Time to check the rest of the slopes - you need to minimize the probability of a sudden arboreal stop, after all.

Determine the number of trees you would encounter if, for each of the following slopes, you start at the top-left corner and traverse the map all the way to the bottom:

Right 1, down 1.
Right 3, down 1. (This is the slope you already checked.)
Right 5, down 1.
Right 7, down 1.
Right 1, down 2.
In the above example, these slopes would find 2, 7, 3, 4, and 2 tree(s) respectively; multiplied together, these produce the answer 336.

What do you get if you multiply together the number of trees encountered on each of the listed slopes?
*/

using Core

func day3B()
{
    let dataPath = Path.combine(Path.directoryName(#curlocation.fileName), "3.txt")
    let lines    = expect File.readAllLines(dataPath)

    var total: u64 = 1
    for slope in [(1, 1), (3, 1), (5, 1), (7, 1), (1, 2)]
    {
        let rightStep = cast(u64, slope.item0)
        let downStep  = slope.item1
        var column, row, treeCount: u32
        for
        {
            row += downStep
            if row >= lines.count
            {
                break
            }

            column    = cast(u32, ((column + rightStep) % lines[0].length))
            treeCount += lines[row][column] == '#' ? 1 : 0
        }

        total *= treeCount
    }

    Swag.assert(total == 3584591857)
}
