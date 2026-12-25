#global #[Swag.StrictSafety]
#global private
using Core

// A closure with something of its own can move to another variable.

// Right: a closure that moves does not run.
func movesClosure()
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    var clear = func|#move other, ref name|()
    {
        name.clear()
        discard other.length
    }

    var kept = #move clear
    discard text.count
    kept()
}

func movesAndRuns()
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    var clear = func|#move other, ref name|()
    {
        name.clear()
        discard other.length
    }

    var kept = #move clear
    kept()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
