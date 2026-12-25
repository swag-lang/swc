#global #[Swag.StrictSafety]
#global private
using Core

// An object that the function made goes to its caller with all that it shows: the views in it need a clause as if the function stored them
// itself. The clause names the address of the object, or the list that has it.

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

// The whole desk is not the place: what is behind its addresses is not in it.
internal func namesTheDesk(desk: *Desk, leaf: *const Leaf)
    where desk keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// Two objects: the clause says what the first one has, and the leaf is in the second one.
internal func inTheSecond(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let first  = Memory.new!{Note}()
    let second = Memory.new!{Note}()
    second.leaf = leaf
    first.next  = second
    desk.last   = first     // swc-expected-error {{strict_err_escaping_view}}
}

// The same object is near and far.
internal func inBoth(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    note.next = note
    desk.last = note     // swc-expected-error {{strict_err_escaping_view}}
}

// The object is one that the function made, or the one of an argument.
internal func madeOrGiven(desk: *Desk, given: *Note)
{
    let made = Memory.new!{Note}()
    let note = Memory.new!{Note}()
    note.next = given.leaf ? made : given
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// A variable of the function goes with the object.
internal func local(desk: *Desk)
{
    var leaf: Leaf
    let note = Memory.new!{Note}()
    note.leaf = ref leaf
    desk.last = note     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the clause names the address that shows the object.
internal func namesTheField(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note
}

// Right: the clause names the list that has the object.
internal func namesTheList(desk: *Desk, leaf: *const Leaf)
    where desk.notes keeps leaf
    where ends desk.notes
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.notes.add(note)
}

// Right: nothing goes out.
internal func staysIn(desk: *const Desk, leaf: *const Leaf)->u64
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    let known = note.leaf
    return desk.notes.count + (known ? known.count : 0)
}

// Right: the new object shows what the desk showed.
internal func inFront(desk: *Desk)
{
    let note = Memory.new!{Note}()
    note.next = desk.last
    desk.last = note
}

// Right: the result is an object that a leaf cannot lead to.
internal func ofLeaf(leaf: *const Leaf)->*Note
    where result from leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

private var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
private var g_Kept: Leaf

// The view of a global variable goes with the object too.
internal func ofGlobal()->*Note
    where result from nothing
{
    let note = Memory.new!{Note}()
    Swag.scopedLock(ref g_Lock)
    note.leaf = ref g_Kept
    return note     // swc-expected-error {{strict_err_wrong_result}}
}

// The leaf is one that the function made, or the one of an argument.
internal func leafMadeOrGiven(desk: *Desk, given: *const Leaf)
{
    let made: *const Leaf = Memory.new!{Leaf}()
    let note = Memory.new!{Note}()
    note.leaf = given.count ? made : given
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// The first note is near, then far behind the second one.
internal func inACircle(desk: *Desk, leaf: *const Leaf)
    where desk.last keeps leaf
{
    let first  = Memory.new!{Note}()
    let second = Memory.new!{Note}()
    first.leaf  = leaf
    first.next  = second
    second.next = first
    desk.last   = first     // swc-expected-error {{strict_err_escaping_view}}
}

// The clause names an address further than the one that receives the object.
internal func namesTheNext(desk: *Desk, leaf: *const Leaf)
    where desk.last.next keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// A value that the function receives goes in a place without a clause, and not behind an object.
internal func movesBehind(desk: *Desk, given: #move Note)
{
    let note = Memory.new!{Note}()
    note.leaf = given.leaf
    desk.last = note     // swc-expected-error {{strict_err_missing_clause}}
}

// The desk can lead to a note, so the callers take the result for one of its notes, and do not look for a leaf in it.
internal func ofBoth(desk: *Desk, leaf: *const Leaf)->*Note
    where result from desk or leaf
{
    if desk.notes.count
    {
        return desk.notes[0]
    }

    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note     // swc-expected-error {{strict_err_wrong_result}}
}

// The list can have the address of the given note itself: this is what the callers understand.
internal func behindItsType(desk: *Desk, given: *Note)
    where desk.notes keeps given
    where ends desk.notes
{
    let note = Memory.new!{Note}()
    note.next = given
    desk.notes.add(note)     // swc-expected-error {{strict_err_missing_clause}}
}

interface IShown
{
    mtd const count()->u64;
}

impl IShown for Note
{
    mtd const impl count()->u64 => .leaf ? .leaf.count : 0
}

// Nothing tells the callers what the object has.
internal func asInterface(leaf: *const Leaf)->IShown
    where result from leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note     // swc-expected-error {{strict_err_wrong_result}}
}
