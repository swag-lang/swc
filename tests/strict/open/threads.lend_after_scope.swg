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

struct Box
{
    name:  String
    count: u32
}

// Right: the assignment comes after the 'join'.
func fieldReplacedAfterTheJoin() fail
{
    var box:   Box
    var group: Swag.TaskGroup
    group.spawn(func|ref box|() { box.count += #wrap 1; })
    try group.join()
    box.name = String.from("cd")
}

// Right: the tasks have ended with the block of their group.
func fieldReplacedAfterTheBlock() fail
{
    var box: Box
    scope
    {
        var group: Swag.TaskGroup
        group.spawn(func|ref box|() { box.count += #wrap 1; })
    }

    box.name = String.from("cd")
}

func fieldReplacedBeforeTheJoin() fail
{
    var box:   Box
    var group: Swag.TaskGroup
    group.spawn(func|ref box|() { box.count += #wrap 1; })
    box.name = String.from("cd")     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}
