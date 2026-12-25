#global #[Swag.StrictSafety]
#global public
using Core

// An object that a function makes shows the storage that it has a view of to those who receive this object, so that a clause is owed for it.

struct Row
{
    name: String
}

#[Swag.NoCopy]
struct Mark
{
    #[Swag.View]
    row: maybe *const Row
}

// Nobody receives a view of these rows.
struct Quiet
{
    private rows: Array!{Row}
}

// A mark that a function returns shows these.
struct Told
{
    private rows: Array!{Row}
}

// A mark that a function puts in an object of the caller shows these.
struct Stored
{
    private rows: Array!{Row}
}

struct Desk
{
    #[Swag.View]
    last: maybe *Mark
}

impl Quiet
{
    // Right: the mark does not leave.
    mtd clear()
    {
        .rows.clear()
    }

    mtd read()->u64
    {
        let mark = Memory.new!{Mark}()
        if .rows.count
        {
            mark.row = ref .rows[0]
        }

        let count = mark.row ? cast(u64, mark.row.name.length()) : 0_u64
        Memory.delete(mark)
        return count
    }
}

impl Told
{
    mtd clear()
    {
        .rows.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd mark()->*Mark
        where result from .rows
    {
        let mark = Memory.new!{Mark}()
        if .rows.count
        {
            mark.row = ref .rows[0]
        }

        return mark
    }
}

impl Stored
{
    mtd clear()
    {
        .rows.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd mark(desk: *Desk)
        where desk.last keeps .rows
    {
        let mark = Memory.new!{Mark}()
        desk.last = mark
        if .rows.count
        {
            mark.row = ref .rows[0]
        }
    }
}
