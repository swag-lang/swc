#global private

struct Node {}

struct GuardedNode {}

impl GuardedNode
{
    mtd check()->bool
    {
        return true
    }
}

func pick()->bool
{
    var n: maybe *Node = null
    return pick(n)
}

func pick(n: maybe *Node)->bool
{
    return n != null
}

func select(n: maybe *Node)->bool
{
    if not n
    {
        return false
    }
    return select(n)
}

func select(n: *Node)->bool
{
    return n != null
}

func guardedMethod(n: maybe *GuardedNode)->bool
{
    if n
    {
        return n.check()
    }
    return false
}

func guardedNotNull(n: maybe *GuardedNode)->bool
{
    if n
    {
        let checked = n
        return checked.check()
    }
    return false
}

func semaTest001()
{
    var node:        Node
    var guardedNode: GuardedNode
    Swag.assert(not pick())
    Swag.assert(select(ref node))
    Swag.assert(guardedMethod(ref guardedNode))
    Swag.assert(guardedNotNull(ref guardedNode))
}
