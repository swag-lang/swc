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
    var owners: Array!{u32}
    var meets:  AtomicValue!{u32}
    var turns:  AtomicValue!{u32}
    owners.resize(stride * rows * height)
    var front: Threading.Wavefront
    front.init(columns, rows)
    let areas = front.areasOf(owners.toSlice(), stride, width, height, left, above)
    let shown = ref areas
    let bad   = ref meets
    let all   = ref turns
    front.run(lanes, func|shown, bad, all, columns, seed|(cell)
    {
        let mine = cell.row() * columns + cell.column() + 1
        let area = (deref shown)[cell]
        for pass in 2
        {
            for y in area.count()
            {
                for ref owner in area[y]
                {
                    let place = cast(*AtomicValue!{u32}, owner)
                    if place.exchange(mine) != mine and pass == 1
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

// A cell reads what the cells before it wrote: the result is the one of a single thread.
func addsBefore(columns, rows, lanes: u32)->Array!{u32}
{
    var values: #returntype
    values.resize(cast(u64, columns) * rows * 4)
    for ref value, i in values
    {
        deref value = cast(u32, i * 7 % 11)
    }

    var front: Threading.Wavefront
    front.init(columns, rows)
    let areas = front.areasOf(values.toSlice(), cast(u64, columns) * 2, 2, 2, 2, 1)
    let shown = ref areas
    front.run(lanes, func|shown|(cell)
    {
        let area = (deref shown)[cell]
        for y in 1 until area.count()
        {
            let row = area[y]
            for x in 1 until row.count
            {
                row[x] = row[x] * #wrap 3 + #wrap area[y - 1][x] + #wrap row[x - 1]
            }
        }
    })

    return #move values
}

#test
{
    for size in [[1_u32, 1], [1, 9], [9, 1], [7, 8], [16, 5]]
    {
        let one = addsBefore(size[0], size[1], 1)
        for lanes in [0_u32, 2, 3, 8, 64]
        {
            let many = addsBefore(size[0], size[1], lanes)
            Swag.require(Slice.equals(one.toSlice(), many.toSlice()))
        }
    }
}

// The areas of the first cells have nothing before them, and those that leave the buffer are cut.
#test
{
    var values: [35] u32
    var front:  Threading.Wavefront
    front.init(3, 3)
    let areas = front.areasOf(values, stride: 7, width: 3, height: 2, left: 1, above: 2)
    let shown = ref areas
    front.run(1, func|shown|(cell)
    {
        let area = (deref shown)[cell]
        Swag.require(area.columnsBefore() == (cell.column() ? 1 : 0))
        Swag.require(area.rowsAbove() == (cell.row() ? 2 : 0))
        Swag.require(area.count() == (cell.row() == 0 ? 2 : (cell.row() == 1 ? 4 : 3)))
        Swag.require(area[0].count == (cell.column() == 0 ? 3 : (cell.column() == 1 ? 4 : 2)))
        area[area.rowsAbove()][area.columnsBefore()] += 1 + cell.row() * 3 + cell.column()
    })

    Swag.require(values[0] == 1 and values[3] == 2 and values[6] == 3)
    Swag.require(values[14] == 4 and values[17] == 5 and values[20] == 6)
    Swag.require(values[28] == 7 and values[31] == 8 and values[34] == 9)
}

// A grid without a cell runs nothing.
#test
{
    var front: Threading.Wavefront
    front.run(4, func(_) { Swag.panic("no cell", #curlocation) })
    front.init(0, 5)
    front.run(4, func(_) { Swag.panic("no cell", #curlocation) })
    front.init(5, 0)
    front.run(4, func(_) { Swag.panic("no cell", #curlocation) })
}
