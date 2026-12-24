#global #[Swag.StrictSafety]
#global private
using Core

// What is lent outlives the task: a group joins its children before it ends, also after an error.

func mayFail() fail {}

func declaredAfterTheGroup()
{
    var group: Swag.TaskGroup
    var total = 0_u32
    group.spawn(func|ref total|() { total += 1; })     // swc-expected-error {{strict_err_escaping_view}}
}

func leavesBetween() fail
{
    var group: Swag.TaskGroup
    var name = String.from("a")
    group.spawn(func|ref name|() { name.append("b"); })     // swc-expected-error {{strict_err_escaping_view}}
    try mayFail()
    try group.join()
}

func innerBlock(group: *Swag.TaskGroup)
{
    var total = 0_u32
    group.spawn(func|ref total|() { total += 1; })     // swc-expected-error {{strict_err_escaping_view}}
}

func outOfALoop() fail
{
    var group: Swag.TaskGroup
    for i in 4
    {
        var own = i
        group.spawn(func|ref own|() { own += 1; })     // swc-expected-error {{strict_err_escaping_view}}
    }

    try group.join()
}

func taskThatLeaves(task: *Swag.Task!{void})
{
    var total = 0_u32
    task.submit(func|ref total|() { total += 1; })     // swc-expected-error {{strict_err_escaping_view}}
}

struct Box
{
    name:    String
    numbers: Array!{u32}
}

struct Wrap
{
    #[Swag.View]
    box: *Box
}

func adds(box: *Box) { box.numbers.add(1); }

func ownerEnds() fail
{
    var group: Swag.TaskGroup
    var box:   Box
    var wrap = Wrap{ref box}
    group.spawn(func|#move wrap|() { adds(wrap.box); })     // swc-expected-error {{strict_err_escaping_view}}
    try group.join()
}

// Right: the group ends first, and waits.
func declaredBeforeTheGroup()
{
    var total = 0_u32
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total += 1; })
}

// Right.
func leavesWithTheGroup() fail
{
    var name = String.from("a")
    var group: Swag.TaskGroup
    group.spawn(func|ref name|() { name.append("b"); })
    try mayFail()
    try group.join()
}
