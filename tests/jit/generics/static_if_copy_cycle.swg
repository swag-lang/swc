#global private

// Two containers whose '#static if' asks whether their element can be copied, in a struct that holds both of itself. Each
// condition is met while the others are being decided: until one of them says no, everything can be copied.

namespace Info
{
    #[Swag.ConstExpr, Swag.Inline]
    func canCopy(type: typeinfo)->bool => (type.flags & Swag.TypeInfoFlags.CanCopy) ? true : false
}

struct List!{T}
{
    count: s32
}

impl List
{
    mtd opDrop() {}

    #static if Info.canCopy(T)
    {
        mtd opPostCopy() {}
    }
}

struct OwnedList!{T}
{
    using base: List!{*T}
}

impl OwnedList
{
    mtd opDrop() {}

    #static if Info.canCopy(T)
    {
        mtd opPostCopy() {}
    }
}

struct Node
{
    children: List!{*Node}
    values:   List!{s32}
    owner:    OwnedList!{Node}
}

struct Tree
{
    nodes: OwnedList!{Node}
    root:  maybe *Node
}

struct Holder
{
    trees: List!{Tree}
    tree:  Tree
}

#assert(Info.canCopy(#typeof(*Node)))
#assert(Info.canCopy(#typeof(List!{*Node})))
#assert(Info.canCopy(Node))
#assert(Info.canCopy(OwnedList!{Node}))
#assert(Info.canCopy(Tree))
#assert(Info.canCopy(Holder))

#test
{
    var one: Holder
    one.trees.count = 3
    let two = one
    Swag.require(two.trees.count == 3)
}
