#global #[Swag.StrictSafety]
#global private

using Core

// A call leaves a view in an object that a list shows. The caller also has this object by its own name, and the list only had its address.

struct Leaf
{
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
    #[Swag.View]
    next: maybe *Note
}

struct Row
{
    #[Swag.View]
    note: maybe *Note
}

struct Desk
{
    #[Swag.View]
    notes: Array!{*Note}
    #[Swag.View]
    rows: Array!{Row}
}

func countOf(note: *const Note)->u64
{
    let leaf = note.leaf
    return leaf ? leaf.count : 0
}

internal func give(desk: *Desk, leaf: *const Leaf)
    where desk.notes keeps leaf
{
    if desk.notes.count != 0
    {
        desk.notes[0].leaf = leaf
    }
}

func giveHere(desk: *Desk, leaf: *const Leaf)
{
    if desk.notes.count != 0
    {
        desk.notes[0].leaf = leaf
    }
}

func byAClause()->u64
{
    var note: Note
    var desk: Desk
    desk.notes.add(ref note)
    if true
    {
        var leaf: Leaf
        give(ref desk, ref leaf)
    }

    return countOf(ref note)     // swc-expected-error {{strict_err_ended_view}}
}

func byAPrivateFunction()->u64
{
    var note: Note
    var desk: Desk
    desk.notes.add(ref note)
    if true
    {
        var leaf: Leaf
        giveHere(ref desk, ref leaf)
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

// Right: the leaf lives as long as the note.
func inOrder()->u64
{
    var leaf: Leaf
    var note: Note
    var desk: Desk
    desk.notes.add(ref note)
    give(ref desk, ref leaf)
    return countOf(ref note)
}
