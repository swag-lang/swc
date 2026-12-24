#global #[Swag.StrictSafety]
#global private
using Core

// What others can reach does not go to a task: it is moved out first, or guarded.

struct Document
{
    title: String
}

struct App
{
    count: u32
}

tls var g_Scratch: App

struct Node
{
    #[Swag.Up]
    parent:   maybe *Node
    children: Children!{Node}
    value:    u32
}

func lendsTls() fail
{
    var group: Swag.TaskGroup
    group.spawn(func|ref count = g_Scratch.count|() { count += 1; })     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}

func lendsFromAHandle(table: *HandleTable!{Document}, handle: Handle!{Document}) fail
{
    var group: Swag.TaskGroup
    let document = unwrap table.find(handle)
    group.spawn(func|document|() { document.title.append("b"); })     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}

func lendsANode() fail
{
    var root = Node{value: 1}
    let leaf = root.children.addNew(ref root, Node{value: 2})
    var group: Swag.TaskGroup
    group.spawn(func|leaf|() { leaf.value += 1; })     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}

func lendsTheParent(node: *Node) fail
{
    var group: Swag.TaskGroup
    let parent = unwrap node.parent
    group.spawn(func|parent|() { parent.value += 1; })     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}
