#global #[Swag.StrictSafety]
#global public
using Core

// Right code that is refused: the nodes of a tree with `Swag.Up` have views too, as the windows of `gui` have a style. The checker keeps one
// region for all the nodes, so that what a new node shows seems to come from its parent, and the growth of a list seems to end what the
// other nodes are. The program must be accepted, except for the reads of an ended style.

struct Style
{
    count: u64
}

struct Node
{
    #[Swag.Up]
    parent:   maybe *Node
    children: Children!{Node}
    #[Swag.View]
    style: maybe *const Style
    count: u64
}

func create(parent: *Node, style: *const Style)->*Node
    where ends parent.children
    where result from parent.children
    where parent.children keeps style
{
    let node = parent.children.addNew(parent, Node{})
    node.style = style
    return node
}

func createEdit(parent: *Node, style: *const Style)->*Node
    where ends parent.children
    where result from parent.children
    where parent.children keeps style
{
    let node = create(parent, style)
    node.count = style.count
    return node
}

// A node stays at its place when the list of its parent grows.
func addsTwo(parent: *Node)->u64
    where ends parent.children
{
    let first  = parent.children.addNew(parent, Node{})
    let second = parent.children.addNew(parent, Node{})
    first.count  = 1
    second.count = 2
    return first.count + second.count
}

func addsBrother(node: *Node)->u64
    where ends any Node.children
{
    if let parent = node.parent
    {
        discard parent.children.addNew(parent, Node{})
    }

    return node.count
}

func reads()->u64
{
    let style = Style{count: 1}
    var root: Node
    let node  = createEdit(ref root, ref style)
    let shown = node.style
    return node.count + (shown ? shown.count : 0)
}

func readsAfter()->u64
{
    var root: Node
    if true
    {
        let style = Style{count: 1}
        discard createEdit(ref root, ref style)
    }

    let shown = root.children.at(0).style     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.count : 0
}
