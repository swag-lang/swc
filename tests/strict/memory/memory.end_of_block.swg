#global #[Swag.StrictSafety]
#global private
using Core

// A local ends at the end of its block, before what is declared around it.

func use(text: string)->u64 => text.count

func shownAfterItsBlock()
{
    var text = ""
    scope
    {
        let name = String.from("a")
        text = name.toString()
    }

    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func shownByTheNextTurn()
{
    var last = ""
    for _ in 4
    {
        discard use(last)     // swc-expected-error {{strict_err_ended_view}}
        let name = String.from("a")
        last = name.toString()
    }
}

func shownNumber()
{
    var number = 1
    var shown  = ref number
    scope
    {
        var inner = 2
        shown = ref inner
    }

    deref shown = 3     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the block has its own view, and the outer one shows something else.
func shownInside()
{
    var text = "kept"
    scope
    {
        let name  = String.from("a")
        let inner = name.toString()
        discard use(inner)
    }

    discard use(text)
    text = ""
}

// Right: what is shown is around the loop.
func shownFromAround()
{
    let name = String.from("a")
    var last = ""
    for _ in 4
    {
        discard use(last)
        last = name.toString()
    }
}
