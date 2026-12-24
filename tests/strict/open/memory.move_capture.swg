#global #[Swag.StrictSafety]
#global private
using Core

// A capture with '#move' ends the variable here, and the views of it.

func readAfterItsMove() fail
{
    var name = String.from("a")
    var group: Swag.TaskGroup
    group.spawn(func|#move name|() { discard name.length; })
    discard name.length     // swc-expected-error {{strict_err_moved_value}}
    try group.join()
}

func shownAfterItsMove() fail
{
    var name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|#move name|() { discard name.length; })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
    try group.join()
}
