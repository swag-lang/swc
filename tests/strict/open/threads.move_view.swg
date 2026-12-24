#global #[Swag.StrictSafety]
#global private
using Core

// A view that moves into a task still shows what its owner has here, so the owner is lent as if the view was copied.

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

func ownerChanged() fail
{
    var box:   Box
    var wrap = Wrap{ref box}
    var group: Swag.TaskGroup
    group.spawn(func|#move wrap|() { adds(wrap.box); })
    adds(ref box)     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func textOwnerChanged() fail
{
    var box:   Box
    var text = box.name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|#move text|() { discard text.count; })
    box.name.clear()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func twoTasks() fail
{
    var box:   Box
    var one = Wrap{ref box}
    var two = Wrap{ref box}
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { adds(one.box); })
    group.spawn(func|#move two|() { adds(two.box); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func ownerEnds() fail
{
    var group: Swag.TaskGroup
    var box:   Box
    var wrap = Wrap{ref box}
    group.spawn(func|#move wrap|() { adds(wrap.box); })     // swc-expected-error {{strict_err_escaping_view}}
    try group.join()
}

// Right: the task has the box for itself.
func ownerMoved() fail
{
    var box:   Box
    var group: Swag.TaskGroup
    group.spawn(func|#move box|() { adds(ref box); })
    box = Box{}
    adds(ref box)
    try group.join()
}

// Right: the box is used again after the 'join'.
func afterTheJoin() fail
{
    var box:   Box
    var wrap = Wrap{ref box}
    var group: Swag.TaskGroup
    group.spawn(func|#move wrap|() { adds(wrap.box); })
    try group.join()
    adds(ref box)
}
