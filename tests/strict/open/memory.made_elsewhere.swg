#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a function gives its caller an object that another function made, with a view of a parameter in it. The clause
// says nothing of an object that is behind an address, or there is none.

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

struct Pack
{
    #[Swag.View]
    note: maybe *Note
}

internal func noteOf(leaf: *const Leaf)->*Note
    where result from leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

internal func emptyPack()->Pack
    where result from nothing => Pack{Memory.new!{Note}()}

internal func give(place: *maybe *Note)
{
    deref place = Memory.new!{Note}()
}

internal func post(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note
}

internal func fromResult(desk: *Desk, leaf: *const Leaf)
    where desk keeps leaf
{
    desk.last = noteOf(leaf)     // swc-expected-error {{strict_err_missing_clause}}
}

internal func fromPack(desk: *Desk, leaf: *const Leaf)
{
    let pack = emptyPack()
    let note = pack.note
    if note
    {
        note.leaf = leaf
    }

    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

internal func fromPlace(desk: *Desk, leaf: *const Leaf)
{
    var note: maybe *Note = null
    give(ref note)
    if note
    {
        note.leaf = leaf
    }

    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

internal func fromLocal(desk: *Desk, leaf: *const Leaf)
{
    var here: Desk
    post(ref here, leaf)
    desk.last = here.last     // swc-expected-error {{strict_err_missing_clause}}
}

// The clause covers the note that the desk shows, and not the one behind it.
internal func behindTheLast(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let last = desk.last
    if last
    {
        let note = Memory.new!{Note}()
        note.leaf = leaf
        last.next = note     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Right: the clause names the address of the object.
internal func fromResultNamed(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    desk.last = noteOf(leaf)
}
