#global #[Swag.StrictSafety]
#global private

using Swag

// Spins for a time that depends on the cell, so that the lanes meet in many orders.
#[Swag.NoInline]
func delay(seed: u32)->u32
{
    var state = seed * #wrap 2654435761 + #wrap 12345
    state ^= state >> 15
    let turns = state % 7 == 0 ? state % 20_000 : state % 200
    for _ in turns
    {
        state = state * #wrap 1664525 + #wrap 1013904223
    }

    if state % 31 == 0
    {
        Threading.Thread.yield()
    }

    return state
}

// Each cell marks its whole area with its own number, waits, and finds nothing else there.
func checkAreasApart(columns, rows, width, height, left, above, lanes, seed: u32)
{
    let stride = cast(u64, columns) * width
    var owners: Array!{AtomicValue!{u32}}
    var meets:  AtomicValue!{u32}
    var turns:  AtomicValue!{u32}
    owners.resize(stride * rows * height)
    var front: Threading.Wavefront
    front.init(columns, rows)
    let areas = front.areasOf(owners.toSlice(), stride, width, height, left, above)
    let bad   = ref meets
    let all   = ref turns
    front.run(lanes, func|const areas, bad, all, columns, seed|(cell)
    {
        let mine = cell.row() * columns + cell.column() + 1
        let area = areas[cell]
        for pass in 2
        {
            for y in area.count()
            {
                for ref owner in area[y]
                {
                    if owner.exchange(mine) != mine and pass == 1
                    {
                        discard bad.add(1)
                    }
                }
            }

            discard delay(mine + seed)
        }

        discard all.add(1)
    })

    Swag.require(meets.load() == 0)
    Swag.require(turns.load() == columns * rows)
}

#[Swag.TestTag("stress")]
#test
{
    for seed in 40_u32
    {
        checkAreasApart(9, 12, 6, 5, 6, 5, 2 + seed % 7, seed * 1000)
        checkAreasApart(2, 20, 4, 4, 3, 4, 2 + seed % 7, seed * 1000)
        checkAreasApart(1, 20, 4, 4, 4, 1, 4, seed * 1000)
        checkAreasApart(20, 2, 4, 4, 1, 4, 4, seed * 1000)
    }
}
