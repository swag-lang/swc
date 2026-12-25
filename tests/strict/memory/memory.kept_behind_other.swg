#global #[Swag.StrictSafety]
#global private
using Core

// When the place that a clause names has nothing of the type that is kept, the callers look at what its addresses show. What is behind another
// field of the same parameter is not there, and the function is refused.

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
}

struct Source
{
    #[Swag.View]
    leaf: maybe *const Leaf
    #[Swag.View]
    note: maybe *Note
}

public func keepLeafByNote(desk: *Desk, source: *Source)
    where desk.last keeps source.note
{
    let note = Memory.new!{Note}()
    note.leaf = source.leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

public func keepNoteByLeaf(desk: *Desk, source: *Source)
    where desk.last keeps source.leaf
{
    let note = Memory.new!{Note}()
    note.next = source.note
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: each clause names the field that shows it.
public func keepBoth(desk: *Desk, source: *Source)
    where desk.last keeps source.leaf
    where desk.last keeps source.note
{
    let note = Memory.new!{Note}()
    note.leaf = source.leaf
    note.next = source.note
    desk.last = note
}

// Right: a source has no leaf of its own, so that the clause is about what it shows.
public func keepAny(desk: *Desk, source: *Source)
    where desk.last keeps source
{
    let note = Memory.new!{Note}()
    note.leaf = source.leaf
    desk.last = note
}

public func endsTheLeaf()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        var source = Source{leaf: ref leaf}
        keepBoth(ref desk, ref source)
    }

    let note = desk.last
    if not note
    {
        return 0
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}
