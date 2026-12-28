#global #[Swag.StrictSafety]
#global private

using Core

// A clause says how far a function stores: in the place that it names, in what this place owns, or in the objects that the views of this place
// show. The callers look there and no further, so that a store further than the clause is refused.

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

struct Desk
{
    #[Swag.View]
    last: maybe *Note
    #[Swag.View]
    notes: Array!{*Note}
}

func countOf(note: *const Note)->u64
{
    let leaf = note.leaf
    return leaf ? leaf.count : 0
}

// In the note that the desk shows.
internal func atOne(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let last = desk.last
    if last
    {
        last.leaf = leaf
    }
}

// In the note behind it.
internal func atTwo(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let last = desk.last
    let next = last ? last.next : null
    if next
    {
        next.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func atOneOfList(desk: *Desk, leaf: *const Leaf)
    where desk.notes keeps leaf
{
    if desk.notes.count != 0
    {
        desk.notes[0].leaf = leaf
    }
}

internal func atTwoOfList(desk: *Desk, leaf: *const Leaf)
    where desk.notes keeps leaf
{
    let next = desk.notes.count != 0 ? desk.notes[0].next : null
    if next
    {
        next.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The desk itself has no place for a leaf.
internal func atTheDesk(desk: *Desk, leaf: *const Leaf)
    where desk keeps leaf
{
    let last = desk.last
    if last
    {
        last.leaf = leaf     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Each turn puts the note of the turn before behind the new one.
internal func inALoop(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    var first: maybe *Note = null
    for _ in 3
    {
        let note = Memory.new!{Note}()
        note.leaf = leaf
        note.next = first
        first     = note
    }

    desk.last = first     // swc-expected-error {{strict_err_escaping_view}}
}

// Without clause, the function tells its callers the same two distances.
func atOneHere(desk: *Desk, leaf: *const Leaf)
{
    let last = desk.last
    if last
    {
        last.leaf = leaf
    }
}

func readsAtOne()->u64
{
    var note: Note
    var desk: Desk
    desk.last = ref note
    if true
    {
        var leaf: Leaf
        atOneHere(ref desk, ref leaf)
    }

    return countOf(ref note)     // swc-expected-error {{strict_err_ended_view}}
}

// Further than these two, no fact can say it.
func atTwoHere(desk: *Desk, leaf: *const Leaf)
{
    let last = desk.last
    let next = last ? last.next : null
    if next
    {
        next.leaf = leaf     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// The function stores the leaf in the desk, and in a note that it made: one does not hide the other.
struct Shelf
{
    #[Swag.View]
    leaf: maybe *const Leaf
    #[Swag.View]
    note: maybe *Note
}

func inBoth(shelf: *Shelf, leaf: *const Leaf)
{
    shelf.leaf = leaf
    let note = Memory.new!{Note}()
    note.leaf  = leaf
    shelf.note = note
}

func readsTheNote()->u64
{
    var shelf: Shelf
    if true
    {
        var leaf: Leaf
        inBoth(ref shelf, ref leaf)
        shelf.leaf = null
    }

    let note = shelf.note
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}

// What the made note has is what the value shows, and not the value.
struct Way
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

func ofAValue(desk: *Desk, way: Way)
{
    let note = Memory.new!{Note}()
    note.leaf = way.leaf
    desk.last = note
}

func readsOfAValue()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        ofAValue(ref desk, {ref leaf})
    }

    let note = desk.last
    return note ? countOf(note) : 0     // swc-expected-error {{strict_err_ended_view}}
}
