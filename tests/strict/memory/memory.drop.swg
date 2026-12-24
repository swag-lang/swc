#global #[Swag.StrictSafety]
#global public
using Core

// The end of a value runs code that no line shows: it is a call like another one.

struct Cleaner
{
    #[Swag.View]
    text: maybe *String
}

impl Cleaner
{
    mtd opDrop()
        where ends .text
    {
        .text!.clear()
    }
}

struct Silent
{
    #[Swag.View]
    text: maybe *String
}

impl Silent
{
    mtd opDrop()
    {
        .text!.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

struct Wnd
{
    title: String
}

func use(text: string)->u64 => text.count

func endOfABlock()
{
    var name = String.from("a")
    let text = name.toString()
    scope
    {
        let cleaner = Cleaner{ref name}
        discard cleaner.text
    }

    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func elementRemoved()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{Cleaner}
    all.add(Cleaner{ref name})
    all.clear()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func ownersRemoved(windows: *Array!{Own!{Wnd}})
    where ends windows.buffer
    where ends any Wnd
{
    let window = windows[0].get()
    windows.clear()
    discard window.title.length     // swc-expected-error {{strict_err_ended_view}}
}

// Right: what the list has ends nothing else.
func otherElementRemoved()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{String}
    all.add(String.from("b"))
    all.clear()
    discard use(text)
}
