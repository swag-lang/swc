#global #[Swag.StrictSafety]
#global private
using Core

// A closure that empties a list which owns its objects ends them, whoever runs it.

struct Node
{
    name: String
    #[Swag.Owns]
    nodes: Array!{*Node}
}

struct Holder
{
    #[Swag.View]
    tree: *Node
}

impl Node
{
    mtd opDrop()
        where ends .nodes
        where drops Node
    {
        .clear()
    }

    mtd clear()
        where ends .nodes
        where drops Node
    {
        while not .nodes.isEmpty()
        {
            Memory.delete(.nodes.popBack())
        }
    }

    mtd create()->*Node
        where ends .nodes
    {
        let node = Memory.new!{Node}()
        .nodes.add(node)
        return node
    }
}

func runNow(what: func||()) => what()

func runHere(what: func||())
{
    what()
}

func clearHere(tree: *Node)
{
    tree.clear()
}

func directly()
{
    var root: Node
    let kid = root.create()
    root.clear()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byAPrivateFunction()
{
    var root: Node
    let kid = root.create()
    clearHere(ref root)
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byName()
{
    var root: Node
    let kid = root.create()
    let end = func|ref root|()
    {
        root.clear()
    }

    end()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byCopy()
{
    var root: Node
    let kid = root.create()
    let end = func|ref root|()
    {
        root.clear()
    }

    let other = end
    other()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byAParameter()
{
    var root: Node
    let kid = root.create()
    runNow(func|ref root|()
        {
            root.clear()
        })
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byAPrivateParameter()
{
    var root: Node
    let kid = root.create()
    runHere(func|ref root|()
        {
            root.clear()
        })
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byAClosureInAClosure()
{
    var root: Node
    let kid = root.create()
    let outer = func|ref root|()
    {
        let inner = func|ref root|()
        {
            root.clear()
        }

        inner()
    }

    outer()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byAMovedList()
{
    var root: Node
    let kid = root.create()
    let end = func|#move root|()
    {
        root.clear()
    }

    end()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byAFieldOfTheCapture()
{
    var root: Node
    var holder = Holder{ref root}
    let kid    = root.create()
    let end = func|ref holder|()
    {
        holder.tree.clear()
    }

    end()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

func byACopiedHolder()
{
    var root: Node
    let holder = Holder{ref root}
    let kid    = root.create()
    let end = func|holder|()
    {
        holder.tree.clear()
    }

    end()
    discard kid.name.length     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the list grows, and its objects stay.
func grows()
{
    var root: Node
    let kid = root.create()
    let more = func|ref root|()
    {
        discard root.create()
    }

    more()
    discard kid.name.length
}

// Right: the closure empties another list.
func clearsAnother()
{
    var root: Node
    var other: Node
    let kid = root.create()
    let end = func|ref other|()
    {
        other.clear()
    }

    end()
    discard kid.name.length
}

// Right: nothing runs it before the last read.
func runsLater()
{
    var root: Node
    let kid = root.create()
    let end = func|ref root|()
    {
        root.clear()
    }

    discard kid.name.length
    end()
}

// The same without a closure: the function says that it ends a list behind a view.
struct Leaf
{
    name: String
}

struct Forest
{
    #[Swag.Owns]
    leaves: Array!{*Leaf}
}

struct View
{
    #[Swag.View]
    forest: *Forest
}

impl Forest
{
    mtd opDrop()
        where ends .leaves
        where drops Leaf
    {
        .clear()
    }

    mtd clear()
        where ends .leaves
        where drops Leaf
    {
        while not .leaves.isEmpty()
        {
            Memory.delete(.leaves.popBack())
        }
    }

    mtd create()->*Leaf
        where ends .leaves
    {
        let leaf = Memory.new!{Leaf}()
        .leaves.add(leaf)
        return leaf
    }
}

func clearsBehind(view: *View)
    where ends view.forest.leaves
    where drops Leaf
{
    view.forest.clear()
}

func byAView()
{
    var forest: Forest
    var view = View{ref forest}
    let leaf = forest.create()
    clearsBehind(ref view)
    discard leaf.name.length     // swc-expected-error {{strict_err_ended_view}}
}
