#global #[Swag.StrictSafety]
#global private
using Core

// The caller knows what goes behind an address, when the clause names the address or the list that has the object, and when a function without
// clause made the object.

struct Leaf
{
    items: Array!{u64}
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
    notes: Array!{*Note}
    #[Swag.View]
    last: maybe *Note
}

internal func post(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note
}

func readsAfter()->u64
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
        let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
        return leaf ? leaf.count : 0
    }

    return 0
}

internal func postIn(desk: *Desk, leaf: *const Leaf)
    where desk.notes keeps leaf
    where ends desk.notes
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.notes.add(note)
}

func readsTheList()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        postIn(ref desk, ref leaf)
    }

    let note = desk.notes.count ? desk.notes[0] : null     // swc-expected-error {{strict_err_ended_view}}
    if note
    {
        let leaf = note.leaf
        return leaf ? leaf.count : 0
    }

    return 0
}

// The function did not make the note: it was in the list.
internal func setFirst(desk: *Desk, leaf: *const Leaf)
    where desk.notes keeps leaf
{
    if desk.notes.count
    {
        desk.notes[0].leaf = leaf
    }
}

func readsTheFirst()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        setFirst(ref desk, ref leaf)
    }

    let note = desk.notes.count ? desk.notes[0] : null     // swc-expected-error {{strict_err_ended_view}}
    if note
    {
        let leaf = note.leaf
        return leaf ? leaf.count : 0
    }

    return 0
}

func postHere(desk: *Desk, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note
}

func readsAfterPrivate()->u64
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
        let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
        return leaf ? leaf.count : 0
    }

    return 0
}

func addNote(desk: *Desk, note: *Note)
{
    desk.last = note
}

func postByCall(desk: *Desk, leaf: *const Leaf)
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    addNote(desk, note)
}

func readsAfterCall()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        postByCall(ref desk, ref leaf)
    }

    let note = desk.last
    if note
    {
        let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
        return leaf ? leaf.count : 0
    }

    return 0
}

func postTwo(desk: *Desk, leaf: *const Leaf)
{
    let first  = Memory.new!{Note}()
    let second = Memory.new!{Note}()
    second.leaf = leaf
    first.next  = second
    desk.last   = first
}

func readsTheSecond()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        postTwo(ref desk, ref leaf)
    }

    let note = desk.last ? desk.last.next : null     // swc-expected-error {{strict_err_ended_view}}
    if note
    {
        let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
        return leaf ? leaf.count : 0
    }

    return 0
}

internal func ofLeaf(leaf: *const Leaf)->*Note
    where result from leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

func readsTheResult()->u64
{
    var note = Memory.new!{Note}()
    if true
    {
        var leaf: Leaf
        note = ofLeaf(ref leaf)
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

func ofLeafHere(leaf: *const Leaf)->*Note
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

func readsTheResultHere()->u64
{
    var note = Memory.new!{Note}()
    if true
    {
        var leaf: Leaf
        note = ofLeafHere(ref leaf)
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

// Right: the leaf is there as long as the desk is read.
func readsBefore()->u64
{
    var leaf: Leaf
    var desk: Desk
    post(ref desk, ref leaf)
    postIn(ref desk, ref leaf)
    let note = desk.last
    if note
    {
        let known = note.leaf
        return known ? known.count : 0
    }

    return 0
}

// A value that the callee receives too can lead to a note. The clause does not name it, so it says nothing of the leaf.
internal func ofLeafWith(desk: #move Desk, leaf: *const Leaf)->*Note
    where result from leaf
{
    discard desk.notes.count
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

func readsWithTheDesk()->u64
{
    var note = Memory.new!{Note}()
    if true
    {
        var leaf: Leaf
        var desk: Desk
        note = ofLeafWith(#move desk, ref leaf)
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

func byClosure()->u64
{
    var note = Memory.new!{Note}()
    if true
    {
        var leaf: Leaf
        let make = func|ref leaf|()->*Note
        {
            let made = Memory.new!{Note}()
            made.leaf = ref leaf
            return made
        }

        note = make()
    }

    let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

func byClosureThatStores()->u64
{
    var desk: Desk
    if true
    {
        var leaf: Leaf
        let set = func|ref desk, ref leaf|()
        {
            let made = Memory.new!{Note}()
            made.leaf = ref leaf
            desk.last = made
        }

        set()
    }

    let note = desk.last
    if note
    {
        let leaf = note.leaf     // swc-expected-error {{strict_err_ended_view}}
        return leaf ? leaf.count : 0
    }

    return 0
}

struct Folder
{
    #[Swag.View]
    leaves: Array!{*const Leaf}
}

struct Shelf
{
    folders: Array!{*Folder}
}

// The object owns a list, which has the view.
internal func fill(shelf: *Shelf, leaf: *const Leaf)
    where shelf.folders keeps leaf
    where ends shelf.folders
{
    let folder = Memory.new!{Folder}()
    folder.leaves.add(leaf)
    shelf.folders.add(folder)
}

func readsTheFolder()->u64
{
    var shelf: Shelf
    if true
    {
        var leaf: Leaf
        fill(ref shelf, ref leaf)
    }

    var sum = 0_u64
    for i in shelf.folders.count
    {
        let folder = shelf.folders[i]     // swc-expected-error {{strict_err_ended_view}}
        sum += folder.leaves.count ? folder.leaves[0].count : 0
    }

    return sum
}

func ofTwoHere(leaf: *const Leaf)->*Note
{
    let first  = Memory.new!{Note}()
    let second = Memory.new!{Note}()
    second.leaf = leaf
    first.next  = second
    return first
}

func readsTheSecondOfTwo()->u64
{
    var note = Memory.new!{Note}()
    if true
    {
        var leaf: Leaf
        note = ofTwoHere(ref leaf)
    }

    let next = note.next     // swc-expected-error {{strict_err_ended_view}}
    let leaf = next ? next.leaf : null     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

struct Pack
{
    #[Swag.View]
    note: maybe *Note
}

internal func packOf(leaf: *const Leaf)->Pack
    where result from leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return Pack{note}
}

func readsThePack()->u64
{
    var pack: Pack
    if true
    {
        var leaf: Leaf
        pack = packOf(ref leaf)
    }

    let note = pack.note
    let leaf = note ? note.leaf : null     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

func packOfTwoHere(leaf: *const Leaf)->Pack
{
    let first  = Memory.new!{Note}()
    let second = Memory.new!{Note}()
    second.leaf = leaf
    first.next  = second
    return Pack{first}
}

func readsThePackOfTwo()->u64
{
    var pack: Pack
    if true
    {
        var leaf: Leaf
        pack = packOfTwoHere(ref leaf)
    }

    let note = pack.note
    let next = note ? note.next : null     // swc-expected-error {{strict_err_ended_view}}
    let leaf = next ? next.leaf : null     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}
