#global #[Swag.StrictSafety]
#global private
using Core

// A struct with an 'opDrop' ends what it owns, and can also borrow: a slice, a text or a field with 'Swag.View' says so by itself. A task that
// has such a struct still uses what it borrows.

struct Table
{
    rows: Array!{u64}
    cells: [..] u32 = []
}

impl Table
{
    mtd opDrop()
    {
        .rows.clear()
    }
}

struct Marked
{
    rows: Array!{u64}
    #[Swag.View]
    cells: maybe *Array!{u32}
}

impl Marked
{
    mtd opDrop()
    {
        .rows.clear()
    }
}

struct Outer
{
    names: Array!{u64}
    table: Table
}

impl Outer
{
    mtd opDrop()
    {
        .names.clear()
    }
}

struct Apart
{
    rows: Array!{u64}
}

impl Apart
{
    mtd opDrop()
    {
        .rows.clear()
    }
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

func byStruct() fail
{
    var values: [4] u32
    var part  = values[0 until 4]
    var table = tableOf(part)
    var group: Swag.TaskGroup
    group.spawn(func|#move table|() { writes(ref table); })
    group.spawn(func|#move part|() { part[0] = 2; })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func byOuter() fail
{
    var values: [4] u32
    var part = values[0 until 4]
    var outer: Outer
    outer.table.cells = part
    var group: Swag.TaskGroup
    group.spawn(func|#move outer|() { writes(ref outer.table); })
    group.spawn(func|#move part|() { part[0] = 2; })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func byMark() fail
{
    var values: Array!{u32}
    var marked: Marked
    marked.cells = ref values
    var group: Swag.TaskGroup
    group.spawn(func|#move marked|()
    {
        let cells = marked.cells
        if cells
        {
            cells.add(1)
        }
    })
    values.add(2)     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: each task has a struct that owns all that it shows.
func ownsAll() fail
{
    var one, two: Apart
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { one.rows.add(1); })
    group.spawn(func|#move two|() { two.rows.add(2); })
    one = Apart{}
    one.rows.add(3)
    try group.join()
}

// Right: the part inside says that it owns its bytes, and the struct around it ends them.
struct Part
{
    #[Swag.Owns]
    bytes: maybe *Array!{u8}
    count: u64
}

struct Whole
{
    first: Part
    rows:  Array!{u64}
}

impl Whole
{
    mtd opDrop()
    {
        .rows.clear()
    }
}

func partOwns() fail
{
    var one, two: Whole
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { one.rows.add(1); })
    group.spawn(func|#move two|() { two.rows.add(2); })
    try group.join()
}
