#global #[Swag.StrictSafety]
#global private
using Core

// An object that a call made can go in a list that owns it, though the object shows something: the clause `result keeps` says that it is new.
// One that something else has too cannot.

struct Leaf
{
    count: u64
}

struct Note
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Pile
{
    #[Swag.Owns]
    notes: Array!{*Note}
}

impl Pile
{
    mtd opDrop()
        where ends .notes
        where drops Note
    {
        while .notes.count
        {
            Memory.delete(.notes.popBack())
        }
    }
}

internal func newNote(leaf: *const Leaf)->*Note
    where result keeps leaf
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

internal func newOrOld(leaf: *const Leaf, old: *Note)->*Note
    where result keeps leaf
    where result from old
{
    return leaf.count == 0 ? old : newNote(leaf)
}

func makeNote(leaf: *const Leaf)->*Note
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    return note
}

func makeOrOld(leaf: *const Leaf, old: *Note)->*Note
{
    return leaf.count == 0 ? old : makeNote(leaf)
}

// It gives the object to a pile, and returns it.
func makeIn(pile: *Pile, leaf: *const Leaf)->*Note
{
    let note = Memory.new!{Note}()
    note.leaf = leaf
    pile.notes.add(note)
    return note
}

func addsNew()->u64
{
    let leaf = Leaf{count: 1}
    var pile: Pile
    pile.notes.add(newNote(ref leaf))
    pile.notes.add(makeNote(ref leaf))
    let note = newNote(ref leaf)
    pile.notes.add(note)
    return pile.notes.count
}

func addsInALoop(leaf: *const Leaf)->u64
{
    var pile: Pile
    for _ in 3
    {
        pile.notes.add(newNote(leaf))
    }

    return pile.notes.count
}

func addsTwice(leaf: *const Leaf)->u64
{
    var pile: Pile
    let note = newNote(leaf)
    pile.notes.add(note)
    pile.notes.add(note)     // swc-expected-error {{strict_err_escaping_view}}
    return pile.notes.count
}

func addsInTwo(leaf: *const Leaf)->u64
{
    var pile, other: Pile
    let note = makeNote(leaf)
    pile.notes.add(note)
    other.notes.add(note)     // swc-expected-error {{strict_err_escaping_view}}
    return pile.notes.count
}

func addsInEachTurn(leaf: *const Leaf)->u64
{
    var pile: Pile
    let note = newNote(leaf)
    for _ in 3
    {
        pile.notes.add(note)     // swc-expected-error {{strict_err_escaping_view}}
    }

    return pile.notes.count
}

func addsOld(leaf: *const Leaf, old: *Note)->u64
{
    var pile: Pile
    pile.notes.add(newOrOld(leaf, old))     // swc-expected-error {{strict_err_escaping_view}}
    return pile.notes.count
}

func addsMadeOrOld(leaf: *const Leaf, old: *Note)->u64
{
    var pile: Pile
    pile.notes.add(makeOrOld(leaf, old))     // swc-expected-error {{strict_err_escaping_view}}
    return pile.notes.count
}

func addsKept(leaf: *const Leaf)->u64
{
    var pile, other: Pile
    pile.notes.add(makeIn(ref other, leaf))     // swc-expected-error {{strict_err_escaping_view}} {{strict_err_ended_view}}
    return pile.notes.count
}

// The object goes in the list, and its end is the one of the list.
func deletesToo(leaf: *const Leaf)->u64
{
    var pile: Pile
    let note = newNote(leaf)
    pile.notes.add(note)
    Memory.delete(note)     // swc-expected-error {{strict_err_escaping_view}}
    return pile.notes.count
}

// The pile lasts longer than what the note shows.
func outlives()->u64
{
    var pile: Pile
    if true
    {
        let leaf = Leaf{count: 1}
        pile.notes.add(newNote(ref leaf))
    }

    return pile.notes.count == 0 ? 0 : pile.notes[0].leaf!.count     // swc-expected-error {{strict_err_ended_view}}
}
