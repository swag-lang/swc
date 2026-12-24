#global #[Swag.StrictSafety]
#global private
using Core

// A view leaves for a place that outlives what it shows.

struct Cursor
{
    #[Swag.View]
    text: string
    at:   u64
}

func returnsLocal()->string
    where result from nothing
{
    let name = String.from("a")
    return name.toString()     // swc-expected-error {{strict_err_escaping_view}}
}

func returnsAddress()->*u32
    where result from nothing
{
    var number = 1_u32
    return ref number     // swc-expected-error {{strict_err_escaping_view}}
}

func returnsCursor()->Cursor
    where result from nothing
{
    let name = String.from("a")
    return {name.toString(), 0}     // swc-expected-error {{strict_err_escaping_view}}
}

func fillsWithLocal(cursor: *Cursor)
{
    let name = String.from("a")
    cursor.text = name.toString()     // swc-expected-error {{strict_err_escaping_view}}
}

func listsLocal(all: *Array!{string})
    where ends all.buffer
{
    let name = String.from("a")
    all.add(name.toString())     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the local value moves out, and not a view of it.
func returnsOwner()->String
{
    var name = String.from("a")
    name.append("b")
    return name
}

// Right: the cursor shows what the caller gave.
func returnsGiven(text: string)->Cursor => {text, 0}

// Right: the cursor ends before the text.
func localCursor()->u64
{
    let name   = String.from("a")
    var cursor = Cursor{name.toString(), 0}
    cursor.at += 1
    return cursor.text.count + cursor.at
}
