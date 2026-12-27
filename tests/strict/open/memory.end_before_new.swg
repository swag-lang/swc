#global #[Swag.StrictSafety, Swag.NeverLocks]
#global private
using Core

// Right code that is refused: a node deletes the next one, then takes a new one. The result is the next node or this one, so that the checker
// takes both for one object, and asks for 'ends me'. Without the delete, or without this result, the program is accepted.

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
