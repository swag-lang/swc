#global #[Swag.StrictSafety]
#global private

using Swag

// An array can be copied exactly when its elements can, however deeply arrays are nested. The
// answer waits for the condition around each `opPostCopy`, also when a type contains itself.

struct NestedOwner
{
    value: s32
}

impl NestedOwner
{
    mtd opDrop() { .value = 0 }
}

struct OwnerTerm
{
    owner: NestedOwner
}

struct OwnerReading
{
    terms: Array!{OwnerTerm}
}

struct OwnerQuery
{
    readings: Array!{OwnerReading}
}

struct CopyNode
{
    name:  String
    nodes: Array!{CopyNode}
}

struct CopyLeft
{
    rights: Array!{CopyRight}
}

struct CopyRight
{
    lefts: Array!{CopyLeft}
    name:  String
}

struct OwnerLeft
{
    rights: Array!{OwnerRight}
}

struct OwnerRight
{
    lefts: Array!{OwnerLeft}
    owner: NestedOwner
}

#test
{
    #assert(not Reflection.canCopy(OwnerTerm))
    #assert(not Reflection.canCopy(OwnerReading))
    #assert(not Reflection.canCopy(OwnerQuery))
    #assert(not Reflection.canCopy(OwnerLeft))
    #assert(not Reflection.canCopy(OwnerRight))
    #assert(Reflection.canCopy(CopyNode))
    #assert(Reflection.canCopy(CopyLeft))
    #assert(Reflection.canCopy(CopyRight))

    var query: OwnerQuery
    query.readings.add(OwnerReading{})
    query.readings[0].terms.add(OwnerTerm{owner: {value: 4}})
    let moved = #move query
    Swag.require(moved.readings[0].terms[0].owner.value == 4)
}

#test
{
    var node: CopyNode
    node.nodes.add(CopyNode{name: "child"})
    var copy = node
    copy.nodes[0].name = "changed"
    Swag.require(node.nodes[0].name == "child" and copy.nodes[0].name == "changed")
}
