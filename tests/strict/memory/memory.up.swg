#global #[Swag.StrictSafety]
#global private
using Core

// Only 'Children' holds an object that has an 'Up' field, and only the compiler writes this field.

struct Node
{
    #[Swag.Up]
    parent:   maybe *Node
    children: Children!{Node}
    name:     String
}

struct Forest
{
    trees: Array!{Node}     // swc-expected-error {{strict_err_up_outside_children}}
}

// Right.
struct Tree
{
    #[Swag.Up]
    parent: maybe *Tree
    under:  Children!{Tree}
}

func inALocalList()
{
    var all: Array!{Node}     // swc-expected-error {{strict_err_up_outside_children}}
    all.clear()
}

func writesTheLink(child, parent: *Node)
{
    child.parent = parent     // swc-expected-error {{strict_err_untrusted_operation}}
}

func readsAfterTheRelease(root: *Node)
    where ends root.children
    where ends any Node
{
    let first = root.children.at(0)
    root.children.clear()
    discard first.name.length     // swc-expected-error {{strict_err_ended_view}}
}

// Right: climbing the links ends nothing.
func depthOf(node: *const Node)->u32
{
    var depth = 0_u32
    var at    = node.parent
    while at
    {
        depth += 1
        at    = at.parent
    }

    return depth
}

// Right: the parent of what is still in the tree.
func renamesTheParent(node: *Node)
    where ends any Node.name
{
    if let parent = node.parent
    {
        parent.name = String.from("b")
    }
}

// Right: a root is a local, and its children follow it.
func builds()
{
    var root = Node{name: String.from("root")}
    discard root.children.addNew(ref root, Node{name: String.from("leaf")})
    discard depthOf(root.children.at(0))
}
