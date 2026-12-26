#global #[Swag.StrictSafety]
#global private
using Core

// Right code that the checker refuses: the list changes before the new object comes in the pile. The storage of the pile is not told apart from
// what its end deletes, so the function is not sure that this storage was empty. `memory/memory.made_after.swg` has the cases that are judged.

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
