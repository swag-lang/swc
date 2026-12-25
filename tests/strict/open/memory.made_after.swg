#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: an object that the function makes receives a view after the last change of what this view shows. The checker keeps no
// order for the fields of an object that has no name: it takes the change for one that comes after the view.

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
    for 3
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
