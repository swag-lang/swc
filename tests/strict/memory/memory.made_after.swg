#global #[Swag.StrictSafety]
#global private
using Core

// An object that the function makes receives a view after the last change of what this view shows: nothing was in its field at the time of the
// change. Whatever puts a view there before the change makes it an error again.

struct Note
{
    #[Swag.View]
    numbers: maybe [..] const u64
}

internal func noteOf(numbers: [..] const u64)->*Note
    where result from numbers
{
    let note = Memory.new!{Note}()
    note.numbers = numbers
    return note
}

func madeHere()->u64
{
    var list: Array!{u64}
    list.add(5)
    let note = Memory.new!{Note}()
    note.numbers = list.toSlice()
    let numbers = note.numbers
    return numbers ? numbers.count : 0
}

func madeByACall()->u64
{
    var list: Array!{u64}
    list.add(5)
    let note    = noteOf(list.toSlice())
    let numbers = note.numbers
    return numbers ? numbers.count : 0
}

// The change comes after the view.
func changedAfter()->u64
{
    var list: Array!{u64}
    let note = noteOf(list.toSlice())
    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

// Each turn changes the list, and the note is the one of the turn before.
func inALoop()->u64
{
    var list:  Array!{u64}
    var last:  maybe *Note = null
    var count: u64
    for _ in 3
    {
        list.add(5)
        if last
        {
            let numbers = last.numbers     // swc-expected-error {{strict_err_ended_view}}
            count += numbers ? numbers.count : 0
        }

        last = noteOf(list.toSlice())
    }

    return count
}

// Each way to put the view there before the change.

func byACopy()->u64
{
    var list: Array!{u64}
    let note = Memory.new!{Note}()
    deref note = Note{list.toSlice()}
    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

func byAnAddress()->u64
{
    var list: Array!{u64}
    let note  = Memory.new!{Note}()
    let field = ref note.numbers
    deref field = list.toSlice()
    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

internal func give(note: *Note, numbers: [..] const u64)
    where note.numbers keeps numbers
{
    note.numbers = numbers
}

func byACall()->u64
{
    var list: Array!{u64}
    let note = Memory.new!{Note}()
    give(note, list.toSlice())
    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

private func giveInside(note: *Note, numbers: [..] const u64)
{
    note.numbers = numbers
}

func byAPrivateCall()->u64
{
    var list: Array!{u64}
    let note = Memory.new!{Note}()
    giveInside(note, list.toSlice())
    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

func byAClosure()->u64
{
    var list: Array!{u64}
    let note = Memory.new!{Note}()
    let put  = func|note, ref list|() { note.numbers = list.toSlice() }
    put()
    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

// The first of two objects has it, and the second one does not yet.
func byTheFirst(isFirst: bool)->u64
{
    var list: Array!{u64}
    let one  = Memory.new!{Note}()
    let two  = Memory.new!{Note}()
    var some = two
    if isFirst
    {
        some = one
    }

    one.numbers = list.toSlice()
    list.add(5)
    two.numbers = list.toSlice()
    let numbers = some.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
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

internal func newNoteOf(numbers: [..] const u64)->*Note
    where result keeps numbers
{
    let note = Memory.new!{Note}()
    note.numbers = numbers
    return note
}

func byANewOne()->u64
{
    var list: Array!{u64}
    var pile: Pile
    pile.notes.add(newNoteOf(list.toSlice()))
    list.add(5)
    if pile.notes.isEmpty()     // swc-expected-error {{strict_err_ended_view}}
    {
        return 0
    }

    let numbers = pile.notes[0].numbers
    return numbers ? numbers.count : 0
}

func byAList()->u64
{
    var list: Array!{u64}
    var pile: Pile
    let note = Memory.new!{Note}()
    note.numbers = list.toSlice()
    pile.notes.add(note)
    list.add(5)
    if pile.notes.isEmpty()     // swc-expected-error {{strict_err_ended_view}}
    {
        return 0
    }

    let numbers = pile.notes[0].numbers
    return numbers ? numbers.count : 0
}

struct Outer
{
    #[Swag.View]
    note: maybe *Note
}

func byAnotherObject()->u64
{
    var list: Array!{u64}
    let outer = Memory.new!{Outer}()
    let note  = Memory.new!{Note}()
    outer.note = note
    if let held = outer.note
    {
        held.numbers = list.toSlice()
    }

    list.add(5)
    let numbers = note.numbers     // swc-expected-error {{strict_err_ended_view}}
    return numbers ? numbers.count : 0
}

// Right: the first object only has a view of another list.
func ofAnotherList()->u64
{
    var list, other: Array!{u64}
    let note = Memory.new!{Note}()
    note.numbers = other.toSlice()
    list.add(5)
    let numbers = note.numbers
    return numbers ? numbers.count : 0
}

// The same for the storage of a list of the function: it is empty at the start.
func inOwnList()->u64
{
    var list:  Array!{u64}
    var views: Array!{#type [..] const u64}
    list.add(5)
    views.add(list.toSlice())
    return views[0].count
}

func inOwnListBefore()->u64
{
    var list:  Array!{u64}
    var views: Array!{#type [..] const u64}
    views.add(list.toSlice())
    list.add(5)
    return views[0].count     // swc-expected-error {{strict_err_ended_view}}
}

func inOwnListOfTurns()->u64
{
    var list:  Array!{u64}
    var views: Array!{#type [..] const u64}
    for _ in 3
    {
        list.add(5)
        views.add(list.toSlice())     // swc-expected-error {{strict_err_ended_view}}
    }

    return views[0].count
}

// The list belongs to the function, and came with views.
func inGivenList(views: #move Array!{#type [..] const u64}, list: *Array!{u64})->u64
    where ends list.buffer
{
    var mine = #move views
    list.add(5)
    mine.add(list.toSlice())
    return mine[0].count
}
