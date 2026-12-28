#global #[Swag.StrictSafety]
#global private
using Core

// A private function makes an object, gives it a view, and puts it in an object that its caller has: what the caller reads there shows the view.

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

func countOf(note: *const Note)->u64
{
    let leaf = note.leaf
    return leaf ? leaf.count : 0
}

func giveRow(row: *Row, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    row.note  = note
}

func inAVariable()->u64
{
    var row: Row
    if true
    {
        var leaf: Leaf
        giveRow(ref row, ref leaf)
    }

    let note = row.note
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

func inAnObject()->u64
{
    let row = Memory.new!{Row}()
    if true
    {
        var leaf: Leaf
        giveRow(row, ref leaf)
    }

    let note = row.note
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

func giveFirst(rows: *Array!{Row}, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    if rows.count != 0
    {
        rows[0].note = note
    }
}

func directRows()->u64
{
    var rows: Array!{Row}
    rows.add({})
    if true
    {
        var leaf: Leaf
        giveFirst(ref rows, ref leaf)
    }

    let note = rows[0].note     // swc-expected-error {{strict_err_ended_view}}
    return note ? countOf(note) : 0
}

func besideRows()->u64
{
    var rows: Array!{Row}
    rows.add({})
    let row = ref rows[0]
    if true
    {
        var leaf: Leaf
        giveFirst(ref rows, ref leaf)
    }

    let note = row.note
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the same reads, when what the note shows has not ended.
func beforeTheEnd()->u64
{
    var rows: Array!{Row}
    rows.add({})
    var leaf: Leaf
    giveFirst(ref rows, ref leaf)
    let note = rows[0].note
    return note ? countOf(note) : 0
}

// Right: only something else ended.
func besideAnEnd()->u64
{
    var rows: Array!{Row}
    rows.add({})
    var leaf: Leaf
    if true
    {
        var other: Leaf
        other.count = 2
        giveFirst(ref rows, ref leaf)
    }

    let note = rows[0].note
    return note ? countOf(note) : 0
}

struct Box
{
    #[Swag.Owns]
    row: maybe *Row
}

impl Box
{
    mtd opDrop()
        where ends .row
        where drops Row
    {
        if let old = .row
        {
            .row = null
            Memory.delete(old)
        }
    }
}

func giveBox(box: *Box, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    if box.row
    {
        box.row.note = note
    }
}

func directBox()->u64
{
    var box: Box
    box.row = Memory.new!{Row}()
    if true
    {
        var leaf: Leaf
        giveBox(ref box, ref leaf)
    }

    if not box.row
    {
        return 0
    }

    let note = box.row.note
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

struct Pile
{
    notes: Array!{*Note}
}

func addNew(pile: *Pile, leaf: *const Leaf)->*Note
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    pile.notes.add(note)
    return note
}

// Right: the call ends the storage of the list before the new object is there.
func usesTheNewOne(leaf: *const Leaf)->u64
{
    var pile: Pile
    let note = addNew(ref pile, leaf)
    return countOf(note)
}

func usesTheOneBefore()->u64
{
    var pile: Pile
    var last: maybe *Note
    var sum = 0_u64
    for _ in 3
    {
        if last
        {
            sum += countOf(last)     // swc-expected-error {{strict_err_ended_view}}
        }

        var leaf: Leaf
        last = addNew(ref pile, ref leaf)
    }

    return sum
}

func usesOneOfTwo(old: *const Leaf, isOld: bool)->u64
{
    var pile: Pile
    var note = addNew(ref pile, old)
    if true
    {
        var leaf: Leaf
        note = isOld ? note : addNew(ref pile, ref leaf)
    }

    return countOf(note)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the leaf lasts.
func inOrder(leaf: *const Leaf)->u64
{
    var row: Row
    giveRow(ref row, leaf)
    let note = row.note
    return note ? countOf(note) : 0
}
