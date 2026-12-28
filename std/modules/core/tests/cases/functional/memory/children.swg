#global private

struct ChildrenTestNode
{
    #[Swag.Up]
    parent:   maybe *ChildrenTestNode
    children: Children!{ChildrenTestNode}
    value:    u64
}

struct ChildrenTestLeaf
{
    using node: ChildrenTestNode
    name:       String
}

var g_ChildrenTestLinks = 0

struct ChildrenTestItem
{
    #[Swag.Up]
    owner: maybe *ChildrenTestList
}

struct ChildrenTestList
{
    count: u64
    items: Children!{ChildrenTestItem, ChildrenTestList}
}

impl ChildrenTestItem
{
    mtd opDrop()
    {
        g_ChildrenTestLinks += .owner != null ? 1 : 0
    }
}

// An object shows its owner from its insertion until it leaves.
#test
{
    var root  = ChildrenTestNode{value: 1}
    let first = root.children.addNew(ref root, ChildrenTestNode{value: 2})
    let leaf  = root.children.addNew(ref root, ChildrenTestLeaf{node: {value: 3}, name: "leaf"})
    let under = first.children.addNew(first, ChildrenTestNode{value: 4})
    Swag.require(first.parent == ref root and leaf.parent == ref root and under.parent == first)
    Swag.require(root.children.count() == 2 and
                 root.children.indexOf(leaf) == 1 and
                 root.children.at(0).value == 2)

    var taken = root.children.take(0)
    Swag.require(taken.get().parent == null and root.children.count() == 1)
    Swag.require(taken.get().children.at(0).parent == taken.get())
    let again = root.children.insertAt(0, ref root, #move taken)
    Swag.require(again.parent == ref root and root.children.indexOf(again) == 0)

    root.children.deleteAt(1)
    Swag.require(root.children.count() == 1)
    root.children.clear()
    Swag.require(root.children.isEmpty())
}

// An owner that moves takes the links with it, and an array that grows moves its elements.
#test
{
    var roots: Array!{ChildrenTestNode}
    for i in 20
    {
        var root = ChildrenTestNode{value: i}
        discard root.children.addNew(ref root, ChildrenTestNode{value: i + 100})
        roots.add(#move root)
    }

    roots.removeAtOrdered(2)
    for i in roots.count
    {
        let root = roots.opIndexPtr(i)
        Swag.require(root.children.count() == 1 and root.children.at(0).parent == root)
        Swag.require(root.children.at(0).value == root.value + 100)
    }
}

// The links are gone before the first object ends.
#test
{
    scope
    {
        var list: ChildrenTestList
        for _ in 3
        {
            discard list.items.addNew(ref list, ChildrenTestItem{})
        }

        Swag.require(list.items.at(2).owner == ref list)
        g_ChildrenTestLinks = 0
    }

    Swag.require(g_ChildrenTestLinks == 0)
}
