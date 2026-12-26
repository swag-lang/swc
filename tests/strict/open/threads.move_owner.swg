#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: each task receives by '#move' a table that owns its rows and shows its own array. The move counts as another use
// of the variable. A table without the rows is accepted. The program must be accepted.

struct Table
{
    rows:  Array!{u64}
    cells: [..] u32 = []
}

internal func tableOf(cells: [..] u32)->Table
    where result from cells
{
    var result: Table
    result.cells = cells
    return result
}

func writes(table: *Table)
{
    if table.cells.count != 0
    {
        table.cells[0] = 1
    }
}

func twoTables() fail
{
    var values, others: [4] u32
    var one = tableOf(values[0 until 4])
    var two = tableOf(others[0 until 4])
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { writes(ref one); })
    group.spawn(func|#move two|() { writes(ref two); })
    try group.join()
}
