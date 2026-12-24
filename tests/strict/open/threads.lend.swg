#global #[Swag.StrictSafety]
#global private
using Core

// What a task can still reach is not used before 'join'.

func readWhileLent() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
    let seen = total     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    discard seen
}

func writtenWhileLent() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
    total = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func fieldWhileLent() fail
{
    var name = String.from("a")
    var group: Swag.TaskGroup
    group.spawn(func|ref name|() { name.append("b"); })
    let size = name.length     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    discard size
}

func viewTakenBefore() fail
{
    var name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|ref name|() { name.append("b"); })
    try group.join()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func whatAViewShows() fail
{
    var name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|text|() { discard text.count; })
    name.clear()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func whatAPointerShows() fail
{
    var count = 0_u32
    let shown = ref count
    var group: Swag.TaskGroup
    group.spawn(func|shown|() { deref shown += 1; })
    count += 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func joinedInOneBranch(isJoined: bool) fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
    if isJoined
    {
        try group.join()
    }

    total += 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func anotherGroupJoined() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    var other: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
    try other.join()
    total += 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: the task ended.
func usedAfterJoin() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
    try group.join()
    total += 1
}

// Right: a number is copied into the task.
func copied() fail
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|total|() { discard total + 1; })
    total += 1
    try group.join()
}

// Right: both read a text that nobody writes.
func bothRead() fail
{
    let name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|text|() { discard text.count; })
    discard text.count + name.length
    try group.join()
}

// Right: another variable.
func anotherVariable() fail
{
    var total = 0_u32
    var other = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
    other += 1
    try group.join()
    total += other
}
