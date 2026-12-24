#global #[Swag.StrictSafety]
#global private
using Core

// A task has for itself what its closure received with '#move'.

struct Document
{
    title: String
}

struct Node
{
    #[Swag.Up]
    parent:   maybe *Node
    children: Children!{Node}
    value:    u32
}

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

// Right: the task has the value for itself.
func moved() fail
{
    var name = String.from("a")
    var group: Swag.TaskGroup
    group.spawn(func|#move name|() { discard name.length; })
    name = String.from("b")
    try group.join()
}

// Right: the task has the document for itself.
func givesTheDocument(document: #move Document) fail
{
    var own = #move document
    var group: Swag.TaskGroup
    group.spawn(func|#move own|() { own.title.append("b"); })
    try group.join()
}

// Right: the whole tree moves.
func givesTheTree(root: #move Own!{Node}) fail
{
    var own = #move root
    var group: Swag.TaskGroup
    group.spawn(func|#move own|() { own.getMutable().value += 1; })
    try group.join()
}
// Right: the task takes what it needs.
func givesToATask(task: *Swag.Task!{void})
{
    var name = String.from("a")
    task.submit(func|#move name|() { discard name.length; })
}
