#global private

struct InlineBug11Node
{
    value: u32
    next:  maybe *InlineBug11Node
    prev:  maybe *InlineBug11Node
}

struct InlineBug11List
{
    head: maybe *InlineBug11Node
}

impl InlineBug11List
{
    #[Swag.Inline]
    mtd unlink(node: *InlineBug11Node)
    {
        let next = node.next
        let prev = node.prev

        if prev
        {
            prev.next = next
        }
        else
        {
            .head = next
        }

        if next
        {
            next.prev = prev
        }

        node.next, node.prev = null
    }

    mtd pop(outNode: **InlineBug11Node)->bool
    {
        let head = .head
        if not head
        {
            return false
        }

        let node = head
        deref outNode = node
        .unlink(node)
        return true
    }
}

#test
{
    var nodes: [2] InlineBug11Node
    nodes[0].value = 10
    nodes[1].value = 20
    nodes[0].next  = ref nodes[1]
    nodes[1].prev  = ref nodes[0]

    var list = InlineBug11List{ref nodes[0]}
    var popped: maybe *InlineBug11Node = null
    Swag.require(list.pop(ref popped))
    Swag.require(unwrap popped == ref nodes[0])
    Swag.require(list.head == ref nodes[1])
    Swag.require(nodes[0].next == null)
    Swag.require(nodes[0].prev == null)
    Swag.require(nodes[1].prev == null)
}
