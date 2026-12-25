#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a call finds a row, a private function puts a new object in this row, and the caller reads the row that it has.
// The new object shows a local that ended.

struct Leaf
{
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Row
{
    #[Swag.View]
    note: maybe *Note
}

struct Desk
{
    #[Swag.View]
    rows: Array!{Row}
}

func countOf(note: *const Note)->u64
{
    let leaf = note.leaf
    return leaf ? leaf.count : 0
}

func giveInARow(desk: *Desk, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    if desk.rows.count != 0
    {
        desk.rows[0].note = note
    }
}

func firstRow(desk: *Desk)->maybe *Row
    where result from desk.rows
{
    return desk.rows.count != 0 ? ref desk.rows[0] : null
}

func inARowThatACallFound()->u64
{
    var desk: Desk
    desk.rows.add({})
    let row = firstRow(ref desk)
    if true
    {
        var leaf: Leaf
        giveInARow(ref desk, ref leaf)
    }

    let note = row ? row.note : null
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the leaf lives as long as the desk.
func inOrder()->u64
{
    var leaf: Leaf
    var desk: Desk
    desk.rows.add({})
    let row = firstRow(ref desk)
    giveInARow(ref desk, ref leaf)
    let note = row ? row.note : null
    return note ? countOf(note) : 0
}
