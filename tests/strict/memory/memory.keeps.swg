#global #[Swag.StrictSafety]
#global public
using Core

// A function that leaves a view in a place of its caller says it, and the place then shows the parameter.

struct Reader
{
    #[Swag.View]
    text: string
    at:   u64
}

impl Reader
{
    // Right.
    mtd open(text: string)
        where .text keeps text
    {
        .text = text
        .at   = 0
    }

    mtd openSilently(text: string)
    {
        .text = text     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: the call keeps nothing of it.
    mtd measure(text: string)
    {
        .at = text.count
    }
}

func keepInList(all: *Array!{string}, text: string)
    where ends all.buffer
{
    all.add(text)     // swc-expected-error {{strict_err_missing_clause}}
}

// Right.
func keepSaid(all: *Array!{string}, text: string)
    where ends all.buffer
    where all keeps text
{
    all.add(text)
}

func readAfterText()
{
    var reader = Reader{"", 0}
    var name   = String.from("a")
    reader.open(name.toString())
    name.clear()
    discard reader.text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readAfterBlock()
{
    var reader = Reader{"", 0}
    scope
    {
        let name = String.from("a")
        reader.open(name.toString())
    }

    discard reader.text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: nothing was kept.
func measured()
{
    var reader = Reader{"", 0}
    var name   = String.from("a")
    reader.measure(name.toString())
    name.clear()
    discard reader.at
}

// Right: the reader shows another text by then.
func opened()
{
    var reader = Reader{"", 0}
    var name   = String.from("a")
    reader.open(name.toString())
    reader.open("constant")
    name.clear()
    discard reader.at
}
