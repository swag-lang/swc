#global #[Swag.StrictSafety]

using Core

// A dense line can reuse its predecessor's order, including after a local crossing.
#test
{
    var scratch: ScanScratch
    var line:    Array!{Crossing}
    for sample in 3
    {
        line.clear()
        for i in 192
        {
            var index = (i * 83) % 192
            if sample == 1
            {
                if index == 90
                {
                    index = 91
                }
                else if index == 91
                {
                    index = 90
                }
            }
            else if sample == 2
            {
                index = 191 - index
            }

            line.add({cast(f32, index), cast(s32, (i * 83) % 192)})
        }

        scratch.sortLine(ref line)
        for sorted, i in line
        {
            Swag.require(sorted.x == cast(f32, i))
            var original = cast(s32, i)
            if sample == 1
            {
                if original == 90
                {
                    original = 91
                }
                else if original == 91
                {
                    original = 90
                }
            }
            else if sample == 2
            {
                original = 191 - original
            }

            Swag.require(sorted.winding == original)
        }
    }
}

// Ordered crossing rows keep coincident windings, and a late inversion still sorts.
#test
{
    var scratch: ScanScratch
    var line:    Array!{Crossing}
    for count in [9_u64, 127]
    {
        line.clear()
        for index in count
        {
            line.add({cast(f32, index / 3), cast(s32, index)})
        }

        scratch.sortLine(ref line)
        for crossing, index in line
        {
            Swag.require(crossing.x == cast(f32, index / 3) and crossing.winding == cast(s32, index))
        }

        swap(ref line[count - 1], ref line[count - 4])
        scratch.sortLine(ref line)
        var seen: [127] bool
        for crossing, index in line
        {
            let original = cast(u64, crossing.winding)
            Swag.require(original < count and not seen[original])
            seen[original] = true
            Swag.require(crossing.x == cast(f32, index / 3) and crossing.x == cast(f32, original / 3))
        }
    }
}

// Small stroke interval rows use a fixed comparison network before the coverage union.
#test
{
    const Cases: [3] [4] ScanInterval = [
        [{2, 3}, {0, 1}, {0, 0}, {0, 0}],
        [{2.5, 4}, {0, 2}, {1.5, 3}, {0, 0}],
        [{2, 3}, {0, 1}, {0.5, 2.5}, {3.5, 4}]]
    const Counts:   [3] u64     = [2, 3, 4]
    const Expected: [3] [4] f32 = [
        [1, 0, 1, 0],
        [1, 1, 1, 1],
        [1, 1, 1, 0.5]]

    var scratch: ScanScratch
    let rows = scratch.startIntervalRows(1)
    for index in 3
    {
        rows[0].count = Counts[index]
        rows[0].local = Cases[index]
        let result = scratch.resolveIntervals(rows, 0, 4)
        Swag.require(result.values == scratch.coverage.buffer)
        for column in 4
        {
            Swag.require(scratch.coverage[column] == Expected[index][column])
        }
    }
}
