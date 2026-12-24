#global #[Swag.StrictSafety]
#global private
using Core

// What happens to an owner after the end of a group has nothing to do with its tasks.

struct Shown
{
    #[Swag.View]
    text: string
}

func textOf(name: *const String)->string
    where result from name => name.toString()

func ofAnInnerOwner() fail
{
    var group: Swag.TaskGroup
    scope
    {
        let name  = String.from("ab")
        let shown = Shown{name.toString()}
        group.spawn(func|shown|() { discard shown.text.count + #wrap 1; })     // swc-expected-error {{strict_err_escaping_view}}
    }

    try group.join()
}

// Right: the group and the view have ended when the owner is replaced.
func ownerReplacedLater() fail
{
    var name = String.from("ab")
    scope
    {
        let shown = Shown{name.toString()}
        var group: Swag.TaskGroup
        group.spawn(func|shown|() { discard shown.text.count + #wrap 1; })
        try group.join()
    }

    name = String.from("cd")
    let text = textOf(ref name)
    discard text.count
}

// Right: the same without the replacement.
func ownerReadLater() fail
{
    let name = String.from("ab")
    scope
    {
        let shown = Shown{name.toString()}
        var group: Swag.TaskGroup
        group.spawn(func|shown|() { discard shown.text.count + #wrap 1; })
        try group.join()
    }

    let text = textOf(ref name)
    discard text.count
}
