#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a right clause says that the desk keeps the leaf, and the caller ties nothing, since a desk has no address of a leaf
// itself. The leaf can be behind an object that the desk only shows.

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

internal func post(desk: *Desk, leaf: *const Leaf)
    where desk keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note
}

internal func readsAfter()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        post(ref desk, ref leaf)
    }

    let note = desk.last
    if note
    {
        let leaf = note.leaf
        return leaf ? leaf.count : 0     // swc-expected-error {{strict_err_ended_view}}
    }

    return 0
}

// The same for a function without clause, which its callers know by what it does.
func postHere(desk: *Desk, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note
}

internal func readsAfterPrivate()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        postHere(ref desk, ref leaf)
    }

    let note = desk.last
    if note
    {
        let leaf = note.leaf
        return leaf ? leaf.count : 0     // swc-expected-error {{strict_err_ended_view}}
    }

    return 0
}
