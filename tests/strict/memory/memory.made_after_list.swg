#global #[Swag.StrictSafety]
#global private
using Core

// The pile owns the notes that have been inserted, but the first note has no view before its construction.

struct Note
{
    #[Swag.View]
    numbers: maybe [..] const u64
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

// Right: the list changes before the object comes.
func byANewOneAfter()->u64
{
    var list: Array!{u64}
    var pile: Pile
    list.add(5)
    pile.notes.add(newNoteOf(list.toSlice()))
    return pile.notes.count
}

// Making another note does not refresh the earlier note's view.
func besideAnOldOne()->u64
{
    var list: Array!{u64}
    var pile: Pile
    pile.notes.add(newNoteOf(list.toSlice()))
    list.add(5)
    pile.notes.add(newNoteOf(list.toSlice()))     // swc-expected-error {{strict_err_ended_view}}
    return pile.notes.count
}

// A view borrowed from another owner before the local list changes still ends with its own storage.
func withAnEndedInput()->u64
{
    var outside: Array!{u64}
    outside.add(7)
    let numbers = outside.toSlice()

    var list: Array!{u64}
    var pile: Pile
    list.add(5)
    outside.add(9)
    pile.notes.add(newNoteOf(numbers))     // swc-expected-error {{strict_err_ended_view}}
    return pile.notes.count
}
