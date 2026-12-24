#global #[Swag.StrictSafety]
#global private
using Core

// A view taken before a task received what it shows is ended, since the task can write it.

func viewTakenBefore() fail
{
    var name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|ref name|() { name.append("b"); })
    try group.join()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
