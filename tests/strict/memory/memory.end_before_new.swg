#global #[Swag.StrictSafety, Swag.NeverLocks]
#global private
using Core

// Returning either the new child or its parent does not end the parent when the old child is deleted.

struct Node
{
    #[Swag.Owns]
    next: maybe *Node
    id:   u32
}

impl Node
{
    mtd opDrop()
        where ends .next
        where drops Node
    {
        if .next
        {
            Memory.delete(.next)
            .next = null
        }
    }

    mtd opPostCopy()
    {
        .next = null
    }

    mtd renews()->*Node
        where ends .next
        where drops Node
    {
        let copy = Memory.new!{Node}()
        if .next
        {
            Memory.delete(.next)
        }

        .next = copy
        return .next orelse me
    }
}

func picks(first, second: *Node, chooseFirst: bool)->*Node
    where result from first or second
{
    return chooseFirst ? first : second
}

#test
{
    var root = Node{id: 77}
    let first = root.renews()
    Swag.require(first != ref root and first.id == 0)
    first.id = 11

    let successor = root.renews()
    Swag.require(successor != ref root and successor.id == 0)
    Swag.require(root.id == 77)
    Swag.require(picks(ref root, successor, true) == ref root)
    Swag.require(picks(ref root, successor, false) == successor)
}
