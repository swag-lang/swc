#global private

// 'Swag.partsOf' and 'Swag.Partition' give each turn of a parallel loop something of its own.

#test
{
    var values: [1000] u32
    let parts = Swag.partsOf(values, 7)
    Swag.require(parts.count() == 143)
    Swag.require(parts[0].count == 7)
    Swag.require(parts[142].count == 6)

    parallel for |parts| index in parts.count()
    {
        for ref value in parts[index]
        {
            deref value = cast(u32, index)
        }
    }

    for value, i in values
    {
        Swag.require(value == cast(u32, i / 7))
    }

    let none: [..] u32 = []
    Swag.require(Swag.partsOf(none, 4).count() == 0)
}

#test
{
    var order: [1000] u64
    for ref value, i in order
    {
        deref value = (i * 7) % 1000
    }

    var values: [1000] u32
    let parts = Swag.Partition.from(order)
    Swag.require(parts.count() == 1000)
    parallel for |ref values, const parts| index in parts.count()
    {
        values[parts[index]] = cast(u32, index)
    }

    for value, i in order
    {
        Swag.require(values[value] == cast(u32, i))
    }

    Swag.require(Swag.Partition.from([]).count() == 0)
}

#test
{
    let isTwice = Swag.catchPanic(func() { discard Swag.Partition.from([4, 1, 4]); })
    Swag.require(isTwice.message() == "an index comes twice in a partition")
    let isEmpty = Swag.catchPanic(func() { var values: [2] u32; discard Swag.partsOf(values, 0); })
    Swag.require(isEmpty.raised)
    let isOutside = Swag.catchPanic(func() { var values: [2] u32; let parts = Swag.partsOf(values, 1); discard parts[2]; })
    Swag.require(isOutside.raised)
}

#test
{
    // The last column has 1 element, and the last row of tiles 2 rows.
    var values: [7 * 5] u32
    let tiles = Swag.tilesOf(values, 7, 3, 3)
    Swag.require(tiles.count() == 6)
    parallel for |tiles| index in tiles.count()
    {
        let tile = tiles[index]
        for y in tile.count()
        {
            for ref value in tile[y]
            {
                deref value += cast(u32, index + 1)
            }
        }
    }

    for value, i in values
    {
        Swag.require(value == cast(u32, i / 7 / 3 * 3 + i % 7 / 3 + 1))
    }

    Swag.require(tiles[2].width() == 1 and tiles[2].count() == 3)
    Swag.require(tiles[3].width() == 3 and tiles[3].count() == 2)

    let none: [..] u32 = []
    Swag.require(Swag.tilesOf(none, 4, 2, 2).count() == 0)
}

#test
{
    let isEmpty = Swag.catchPanic(func() { var values: [4] u32; discard Swag.tilesOf(values, 2, 0, 1); })
    Swag.require(isEmpty.raised)
    let isPartial = Swag.catchPanic(func() { var values: [5] u32; discard Swag.tilesOf(values, 2, 1, 1); })
    Swag.require(isPartial.raised)
    let isOutside = Swag.catchPanic(func() { var values: [4] u32; let tiles = Swag.tilesOf(values, 2, 1, 1); discard tiles[4]; })
    Swag.require(isOutside.raised)
    let isBelow = Swag.catchPanic(func() { var values: [4] u32; let tiles = Swag.tilesOf(values, 2, 1, 1); discard tiles[0][1]; })
    Swag.require(isBelow.raised)
}

// The parts counted from the end, the last one being shorter.
#test
{
    var values: [7] u32
    let parts = Swag.partsOf(values, 3)
    Swag.require(parts.fromEnd(0).count == 1 and parts.fromEnd(2).count == 3)
    parallel for |parts| index in parts.count()
    {
        for ref value in parts.fromEnd(index)
        {
            deref value = cast(u32, index)
        }
    }

    Swag.require(values == [2_u32, 2, 2, 1, 1, 1, 0])
}

// Lanes of whole rows, whose numbers of rows differ by one at most. The last row has 2 elements.
#test
{
    var values: [23] u32
    let lanes = Swag.lanesOf(values, 3, 3)
    Swag.require(lanes.count() == 3)
    Swag.require(lanes[0].count == 9 and lanes[1].count == 9 and lanes[2].count == 5)
    Swag.require(lanes.firstRow(0) == 0 and
                 lanes.firstRow(1) == 3 and
                 lanes.firstRow(2) == 6 and
                 lanes.firstRow(3) == 8)
    parallel for |lanes| index in lanes.count()
    {
        for ref value in lanes[index]
        {
            deref value += cast(u32, index + 1)
        }
    }

    for value, i in values
    {
        Swag.require(value == cast(u32, i / 9 + 1))
    }

    // There are never more lanes than rows.
    let few = Swag.lanesOf(values, 10, 8)
    Swag.require(few.count() == 3 and few[2].count == 3)
    let none: [..] u32 = []
    Swag.require(Swag.lanesOf(none, 4, 2).count() == 0 and Swag.lanesOf(none, 4, 2).firstRow(0) == 0)
}

// The tasks of a group take the lanes one by one.
#test
{
    var values: [100] u32
    scope
    {
        var lanes = Swag.lanesOf(values, 1, 7)
        var group: Swag.TaskGroup
        for index in lanes.count()
        {
            let lane = lanes.take()
            Swag.require(lane.buffer == lanes[index].buffer and lane.count == lanes[index].count)
            group.spawn(func|lane|()
            {
                for ref value in lane
                {
                    deref value += 1
                }
            })
        }
    }

    for value in values
    {
        Swag.require(value == 1)
    }
}

#test
{
    let isEmpty = Swag.catchPanic(func() { var values: [2] u32; discard Swag.lanesOf(values, 0, 1); })
    Swag.require(isEmpty.raised)
    let hasNone = Swag.catchPanic(func() { var values: [2] u32; discard Swag.lanesOf(values, 1, 0); })
    Swag.require(hasNone.raised)
    let isOutside = Swag.catchPanic(func() { var values: [2] u32; let lanes = Swag.lanesOf(values, 1, 2); discard lanes[2]; })
    Swag.require(isOutside.raised)
    let isTaken = Swag.catchPanic(func()
    {
        var values: [2] u32
        var lanes = Swag.lanesOf(values, 2, 1)
        discard lanes.take()
        discard lanes.take()
    })
    Swag.require(isTaken.message() == "every lane was taken")
}
