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
    let parts = expect Swag.Partition.from(order)
    Swag.require(parts.count() == 1000)
    parallel for |ref values, const parts| index in parts.count()
    {
        values[parts[index]] = cast(u32, index)
    }

    for value, i in order
    {
        Swag.require(values[value] == cast(u32, i))
    }

    Swag.require((expect Swag.Partition.from([])).count() == 0)
}

#test
{
    var isTwice = false
    catch { discard try Swag.Partition.from([4, 1, 4]) } as e { isTwice = e is Swag.PartsMeet }
    Swag.require(isTwice)
    let isEmpty = Swag.catchPanic(func()
    {
        var values: [2] u32
        discard Swag.partsOf(values, 0)
    })
    Swag.require(isEmpty.raised)
    let isOutside = Swag.catchPanic(func()
    {
        var values: [2] u32
        let parts = Swag.partsOf(values, 1)
        discard parts[2]
    })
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
    let isEmpty = Swag.catchPanic(func()
    {
        var values: [4] u32
        discard Swag.tilesOf(values, 2, 0, 1)
    })
    Swag.require(isEmpty.raised)
    let isPartial = Swag.catchPanic(func()
    {
        var values: [5] u32
        discard Swag.tilesOf(values, 2, 1, 1)
    })
    Swag.require(isPartial.raised)
    let isOutside = Swag.catchPanic(func()
    {
        var values: [4] u32
        let tiles = Swag.tilesOf(values, 2, 1, 1)
        discard tiles[4]
    })
    Swag.require(isOutside.raised)
    let isBelow = Swag.catchPanic(func()
    {
        var values: [4] u32
        let tiles = Swag.tilesOf(values, 2, 1, 1)
        discard tiles[0][1]
    })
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

// The first part can be the shorter one.
#test
{
    var values: [11] u32
    let parts = Swag.partsOf(values, 4, 2)
    Swag.require(parts.count() == 4)
    Swag.require(parts[0].count == 2 and parts[1].count == 4 and parts[2].count == 4 and parts[3].count == 1)
    Swag.require(parts.fromEnd(0).buffer == parts[3].buffer and parts.fromEnd(3).count == 2)
    parallel for |parts| index in parts.count()
    {
        for ref value in parts[index]
        {
            deref value += cast(u32, index + 1)
        }
    }

    Swag.require(values == [1_u32, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4])
}

// The parts cover every element once, whatever the sizes.
#test
{
    var values: [9] u32
    for count in 10_u32
    {
        for size in 1 to 10
        {
            for first in 0 to size
            {
                let taken = values[0 until count]
                let parts = Swag.partsOf(taken, size, first)
                var next  = 0_u64
                for index in parts.count()
                {
                    let part = parts[index]
                    let own  = cast(u64, index == 0 and first != 0 ? first : size)
                    Swag.require(part.buffer == taken.buffer + next and part.count != 0)
                    Swag.require(part.count == Swag.min(own, taken.count - next))
                    Swag.require(parts.fromEnd(parts.count() - 1 - index).buffer == part.buffer)
                    next += part.count
                }

                Swag.require(next == count)
            }
        }
    }
}

#test
{
    let isLarge = Swag.catchPanic(func()
    {
        var values: [9] u32
        discard Swag.partsOf(values, 3, 4)
    })
    Swag.require(isLarge.message() == "the first part cannot have more elements than the others")
    let isOutside = Swag.catchPanic(func()
    {
        var values: [9] u32
        let parts = Swag.partsOf(values, 4, 1)
        discard parts[3]
    })
    Swag.require(isOutside.raised)
    let isBefore = Swag.catchPanic(func()
    {
        var values: [9] u32
        let parts = Swag.partsOf(values, 4, 1)
        discard parts.fromEnd(3)
    })
    Swag.require(isBefore.raised)
    let isNone = Swag.catchPanic(func()
    {
        var values: [9] u32
        let parts = Swag.partsOf(values[0 until 0], 4, 1)
        discard parts[0]
    })
    Swag.require(isNone.raised)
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
    let isEmpty = Swag.catchPanic(func()
    {
        var values: [2] u32
        discard Swag.lanesOf(values, 0, 1)
    })
    Swag.require(isEmpty.raised)
    let hasNone = Swag.catchPanic(func()
    {
        var values: [2] u32
        discard Swag.lanesOf(values, 1, 0)
    })
    Swag.require(hasNone.raised)
    let isOutside = Swag.catchPanic(func()
    {
        var values: [2] u32
        let lanes = Swag.lanesOf(values, 1, 2)
        discard lanes[2]
    })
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

// The runs cover every tile once, and their numbers of tiles differ by one at most.
#test
{
    var values: [7 * 5] u32
    let tiles = Swag.tilesOf(values, 7, 2, 2)
    for count in 1 to 14
    {
        let runs = tiles.runs(cast(u64, count))
        Swag.require(runs.count() == Swag.min(cast(u64, count), tiles.count()))
        var next = 0_u64
        for index in runs.count()
        {
            let run = runs[index]
            Swag.require(run.first() == next and (run.count() == tiles.count() / runs.count() or run.count() == tiles.count() / runs.count() + 1))
            for i in run.count()
            {
                Swag.require(run[i][0].buffer == tiles[next + i][0].buffer)
            }

            next += run.count()
        }

        Swag.require(next == tiles.count())
    }
}

#test
{
    var values: [7 * 5] u32
    var runs = Swag.tilesOf(values, 7, 2, 2).runs(3)
    scope
    {
        var group: Swag.TaskGroup
        for _ in runs.count()
        {
            let run = runs.take()
            group.spawn(func|run|()
            {
                for i in run.count()
                {
                    let tile = run[i]
                    for y in tile.count()
                    {
                        for ref value in tile[y]
                        {
                            deref value += cast(u32, run.first() + i + 1)
                        }
                    }
                }
            })
        }
    }

    for value, i in values
    {
        Swag.require(value == cast(u32, i / 7 / 2 * 4 + i % 7 / 2 + 1))
    }

    let none: [..] u32 = []
    Swag.require(Swag.tilesOf(none, 4, 2, 2).runs(3).count() == 0)
    Swag.require(Swag.tilesOf(none, 4, 2, 2, 1).count() == 0)
}

// The first row of tiles can have less rows than the others, and the tiles cover each element once.
#test
{
    var values: [7 * 5] u32
    for first in 0_u32 to 3
    {
        for ref value in values { deref value = 0 }
        let tiles = Swag.tilesOf(values, 7, 4, 3, first)
        let rows  = first == 0 ? 3_u64 : first
        Swag.require(tiles.count() == 2 * (1 + (5 - rows + 2) / 3) and
                     tiles[0].count() == rows and
                     tiles[2][0].buffer == ref values[rows * 7])
        for i in tiles.count()
        {
            for y in tiles[i].count()
            {
                for ref value in tiles[i][y]
                {
                    deref value += 1
                }
            }
        }

        for value in values
        {
            Swag.require(value == 1)
        }
    }

    // All the rows are in the first tiles.
    Swag.require(Swag.tilesOf(values, 7, 7, 9, 8).count() == 1 and Swag.tilesOf(values, 7, 7, 9, 8)[0].count() == 5)
    let isLarger = Swag.catchPanic(func()
    {
        var values: [4] u32
        discard Swag.tilesOf(values, 2, 1, 1, 2)
    })
    Swag.require(isLarger.raised)
}

#test
{
    let isEmpty = Swag.catchPanic(func()
    {
        var values: [4] u32
        discard Swag.tilesOf(values, 2, 1, 1).runs(0)
    })
    Swag.require(isEmpty.raised)
    let isOutside = Swag.catchPanic(func()
    {
        var values: [4] u32
        let runs = Swag.tilesOf(values, 2, 1, 1).runs(2)
        discard runs[2]
    })
    Swag.require(isOutside.raised)
    let isBeyond = Swag.catchPanic(func()
    {
        var values: [4] u32
        let run = Swag.tilesOf(values, 2, 1, 1).runs(2)[0]
        discard run[2]
    })
    Swag.require(isBeyond.raised)
    let isTaken = Swag.catchPanic(func()
    {
        var values: [4] u32
        var runs = Swag.tilesOf(values, 2, 1, 1).runs(1)
        discard runs.take()
        discard runs.take()
    })
    Swag.require(isTaken.raised)
}

#test
{
    var values: [6] u32 = [1, 2, 3, 0, 0, 0]
    let cut    = Swag.splitAt(values, 3)
    let before = cut.before
    let after  = Swag.partsOf(cut.after, 1)
    Swag.require(before.count == 3 and cut.after.count == 3)
    parallel for |before, after| index in after.count()
    {
        let part = after[index]
        part[0] = before[index] * 2
    }

    Swag.require(values == [1, 2, 3, 2, 4, 6])
    Swag.require(Swag.splitAt(values, 0).before.count == 0 and Swag.splitAt(values, 6).after.count == 0)
    let isBeyond = Swag.catchPanic(func()
    {
        var values: [4] u32
        discard Swag.splitAt(values, 5)
    })
    Swag.require(isBeyond.raised)
}
