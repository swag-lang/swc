#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: an object that the function made shows a parameter, and goes where the caller finds it. What it shows goes with
// it, and no clause says so.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Desk
{
    notes: Array!{*Note}
    #[Swag.View]
    last: maybe *const Note
}

internal func byStore(desk: *Desk, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

internal func byAdd(desk: *Desk, leaf: *const Leaf)
    where ends desk.notes
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.notes.add(note)     // swc-expected-error {{strict_err_missing_clause}}
}

internal func storedAfter(desk: *Desk, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
    note.leaf = leaf
}

internal func byResult(desk: *Desk, leaf: *const Leaf)->*Note
    where result from desk
{
    let note = Memory.new!{Note}()
    note.leaf = desk.notes.count ? desk.notes[0].leaf : leaf
    return note     // swc-expected-error {{strict_err_wrong_result}}
}
