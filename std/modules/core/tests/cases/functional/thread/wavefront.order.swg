#global private

using Swag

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
