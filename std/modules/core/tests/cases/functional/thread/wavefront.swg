#global #[Swag.StrictSafety]
#global private

using Swag

// The areas of the first cells have nothing before them, and those that leave the buffer are cut.
#test
{
    var values: [35] AtomicValue!{u32}
    var front:  Threading.Wavefront
    front.init(3, 3)
    let areas = front.areasOf(values, stride: 7, width: 3, height: 2, left: 1, above: 2)
    front.run(1, func|const areas|(cell)
    {
        let area = areas[cell]
        Swag.require(area.columnsBefore() == (cell.column() ? 1 : 0))
        Swag.require(area.rowsAbove() == (cell.row() ? 2 : 0))
        Swag.require(area.count() == (cell.row() == 0 ? 2 : (cell.row() == 1 ? 4 : 3)))
        Swag.require(area[0].count == (cell.column() == 0 ? 3 : (cell.column() == 1 ? 4 : 2)))
        discard area[area.rowsAbove()][area.columnsBefore()].add(1 + cell.row() * 3 + cell.column())
    })

    Swag.require(values[0].load() == 1 and values[3].load() == 2 and values[6].load() == 3)
    Swag.require(values[14].load() == 4 and values[17].load() == 5 and values[20].load() == 6)
    Swag.require(values[28].load() == 7 and values[31].load() == 8 and values[34].load() == 9)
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
