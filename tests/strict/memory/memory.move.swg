#global #[Swag.StrictSafety]
#global private
using Core

// A value that was moved out is not read, and a view of its place ends.

struct Thing
{
    value: u32
}

func consume(thing: #move Own!{Thing}) { discard thing.isEmpty() }

func readAfterMove()
{
    var thing = Own!{Thing}.create(Thing{1})
    consume(#move thing)
    discard thing.get().value     // swc-expected-error {{strict_err_moved_value}}
}

func movedInOneBranch(isGiven: bool)
{
    var thing = Own!{Thing}.create(Thing{1})
    if isGiven
    {
        consume(#move thing)
    }

    discard thing.get().value     // swc-expected-error {{strict_err_moved_value}}
}

func movedByEachTurn()
{
    var thing = Own!{Thing}.create(Thing{1})
    for _ in 2
    {
        consume(#move thing)     // swc-expected-error {{strict_err_moved_value}}
    }
}

func shownAfterMove()
{
    var thing = Own!{Thing}.create(Thing{1})
    let shown = thing.get()
    consume(#move thing)
    discard shown.value     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the variable receives another value first.
func filledAgain()
{
    var thing = Own!{Thing}.create(Thing{1})
    consume(#move thing)
    thing = Own!{Thing}.create(Thing{2})
    discard thing.get().value
}

// Right: each turn has its own value.
func madeByEachTurn()
{
    for _ in 2
    {
        var thing = Own!{Thing}.create(Thing{1})
        consume(#move thing)
    }
}

// Right: the two branches move it, and nothing reads it after them.
func movedByBoth(isFirst: bool)
{
    var thing = Own!{Thing}.create(Thing{1})
    if isFirst
    {
        consume(#move thing)
    }
    else
    {
        consume(#move thing)
    }
}
