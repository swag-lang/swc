#global #[Swag.StrictSafety]
#global private
using Core

// A method gives a pointer to a field, and a view taken through this pointer ends with the field.

struct Cell
{
    value: String
    other: String
}

impl Cell
{
    mtd get()->*String
        where result from me => ref .value

    mtd getSaid()->*String
        where result from .value => ref .value

    mtd set(value: #move String)
        where ends .value
    {
        .value = #move value
    }

    mtd setOther(value: #move String)
        where ends .other
    {
        .other = #move value
    }

    mtd wipe()
        where ends me
    {
        .value.clear()
    }
}

func setAfter()
{
    var cell = Cell{value: String.from("a")}
    let text = cell.get().toString()
    cell.set(String.from("b"))
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func setAfterSaid()
{
    var cell = Cell{value: String.from("a")}
    let text = cell.getSaid().toString()
    cell.set(String.from("b"))
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func wipedAfter()
{
    var cell = Cell{value: String.from("a")}
    let text = cell.get().toString()
    cell.wipe()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func clearedAfter()
{
    var cell = Cell{value: String.from("a")}
    let text = cell.get().toString()
    cell.value.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the signature says which field it is.
func otherField()
{
    var cell = Cell{value: String.from("a")}
    let text = cell.getSaid().toString()
    cell.setOther(String.from("b"))
    discard text.count
}

// Right.
func takenAgain()
{
    var cell = Cell{value: String.from("a")}
    cell.set(String.from("b"))
    discard cell.get().toString().count
}
