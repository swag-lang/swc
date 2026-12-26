#global export

using Swag

// A node of a doubly linked [[Core.List]], holding one value.
struct ListEntry!{T}
{
    public readonly
    {
        prev: maybe *ListEntry     // Pointer to the previous node in the list.
        next: maybe *ListEntry     // Pointer to the next node in the list.
    }

    public value: T     // The value stored in the node.
}

// A doubly linked list that owns its nodes and their values.
//
// Insertion and removal at a known node take constant time, and a node stays at the same address
// until it is removed, so node pointers survive changes to the rest of the list.
struct List!{T}
{
    public readonly
    {
        #[Swag.Owns]
        head:  maybe *ListEntry     // Pointer to the first node in the list.
        tail:  maybe *ListEntry     // Pointer to the last node in the list.
        count: u64     // The total number of elements in the list.
    }
}

// Iterates a mutable borrowed list from its tail to its head.
#[Swag.Opaque]
struct ReversedList!{T}
{
    source: *List!{T}
}

impl ReversedList
{
    // Visits borrowed list elements from tail to head, with a zero-based traversal index.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, node, index: u64))
    {
        var node = .source.tail
        var index: u64
        scope(Up)
        while node
        {
            let current = node orelse cast(*ListEntry!{T}, 1_u64)
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            item = cast(*T, ref current.value),
                            node = current,
                            index = index,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            item = visitedValue(ref current.value),
                            node = current,
                            index = index,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            node  = current.prev
            index += 1
        }
    }
}

// Iterates a const borrowed list from its tail to its head.
#[Swag.Opaque]
struct ConstReversedList!{T}
{
    source: *const List!{T}
}

impl ConstReversedList
{
    // Visits const borrowed list elements from tail to head, with a zero-based traversal index.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, node, index: u64))
    {
        var node:  maybe *const ListEntry!{T} = .source.tail
        var index: u64
        scope(Up)
        while node
        {
            let current = node orelse cast(*const ListEntry!{T}, 1_u64)
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            item = cast(*const T, ref current.value),
                            node = current,
                            index = index,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            item = visitedValue(ref current.value),
                            node = current,
                            index = index,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            node  = current.prev
            index += 1
        }
    }
}

impl List
{
    private mtd createNode(value: #fwd T)->*ListEntry
    {
        var entry = ListEntry!{T}{prev: null, next: null, value: #fwd value}
        let node  = cast(*ListEntry!{T}, Memory.alloc(#sizeof(ListEntry!{T}), alignment: #alignof(ListEntry!{T})))
        deref node = #relocate entry
        Swag.postMove(node, 1)
        return node
    }

    // Returns the number of elements in the list.
    #[Swag.Inline]
    mtd const opCount()->u64 => .count

    // Returns whether the list contains no elements.
    #[Swag.Inline]
    mtd const isEmpty()->bool => .count == 0

    // Returns whether both lists hold equal elements in the same order.
    mtd const opEquals(other: List)->bool
    {
        if .count != other.count
        {
            return false
        }

        var left  = .head
        var right = other.head
        while left and right
        {
            if not Slice.equalValues(left.value, right.value)
            {
                return false
            }

            left  = left.next
            right = right.next
        }

        return true
    }

    // Copies the nodes into independently owned storage while preserving their order.
    mtd opPostCopy()
    {
        if not .head
        {
            return
        }

        let oldHead = .head
        .head, .tail = null
        .count       = 0

        var n = oldHead
        while n
        {
            discard .addBack(n.value)
            n = n.next
        }
    }

    // Deletes every node.
    mtd opDrop()
        where drops T
        where never writes
    {
        .clear()
    }

    // Visits every element from head to tail.
    //
    // The visited code receives:
    // - `item`, the value, or a pointer to it when visiting by address or when it is a struct.
    // - `node`, the address of the [[Core.ListEntry]] holding it.
    // - `index`, its zero-based position.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, node, index: u64))
    {
        var n = .head
        var ordinal: u64 = 0
        scope(Up)
        while n
        {
            let node = n orelse cast(*ListEntry!{T}, 1_u64)
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            item = cast(*T, ref node.value),
                            node = node,
                            index = ordinal,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            item = visitedValue(ref node.value),
                            node = node,
                            index = ordinal,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            n       = node.next
            ordinal += 1
        }
    }

    // Visits every element from head to tail through const borrows.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, node, index: u64))
    {
        var n:       maybe *const ListEntry!{T} = .head
        var ordinal: u64
        scope(Up)
        while n
        {
            let node = n orelse cast(*const ListEntry!{T}, 1_u64)
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            item = cast(*const T, ref node.value),
                            node = node,
                            index = ordinal,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            item = visitedValue(ref node.value),
                            node = node,
                            index = ordinal,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            n       = node.next
            ordinal += 1
        }
    }

    // Returns a reverse view with mutable or const element borrows matching this list.
    mtd reversed()->ReversedList!{T} => {source: me}
    mtd const reversed()->ConstReversedList!{T} => {source: me}

    // Deletes every node and leaves the list empty.
    mtd clear()
        where ends .head
    {
        var n = .head
        while n
        {
            let next = n.next
            Memory.delete(n)
            n = next
        }

        .head, .tail = null
        .count       = 0
    }

    // Unlinks and deletes `node`, which must belong to this list.
    mtd remove(node: *ListEntry)
        where node.next keeps node.prev
        where node.prev keeps node.next
        where ends node
        where drops ListEntry
    {
        if node.prev
        {
            node.prev.next = node.next
        }
        else
        {
            .head = node.next
        }

        if node.next
        {
            node.next.prev = node.prev
        }
        else
        {
            .tail = node.prev
        }

        .count -= 1
        Memory.delete(node)
    }

    // Adds `value` in a new node at the head of the list and returns that node.
    //
    // The value is copied; pass it with `#move` to move it instead.
    #[Discardable]
    mtd addFront(value: #fwd T)->*ListEntry
        where .head keeps value
        where .tail keeps value
    {
        let n = .createNode(#fwd value)
        .count += 1

        if .head
        {
            n.next = .head
            .head.prev, .head = n
        }
        else
        {
            .head, .tail = n
        }

        return n
    }

    // Adds `value` in a new node at the tail of the list and returns that node.
    //
    // The value is copied; pass it with `#move` to move it instead.
    #[Discardable]
    mtd addBack(value: #fwd T)->*ListEntry
        where .head keeps value
        where .tail keeps value
    {
        let n = .createNode(#fwd value)
        .count += 1

        if .tail
        {
            n.prev = .tail
            .tail.next, .tail = n
        }
        else
        {
            .head, .tail = n
        }

        return n
    }

    // Inserts `value` in a new node before `node` and returns the new node.
    //
    // `node` must belong to this list. The value is copied; pass it with `#move` to move it instead.
    #[Discardable]
    mtd insertBefore(node: *ListEntry, value: #fwd T)->*ListEntry
        where result keeps node
        where result keeps node.prev
        where .head keeps value
        where node.prev keeps value
    {
        let n = .createNode(#fwd value)
        .count += 1

        n.next = node
        n.prev = node.prev
        if not n.prev
        {
            .head = n
        }
        else
        {
            n.prev.next = n
        }

        node.prev = n
        return n
    }

    // Inserts `value` in a new node after `node` and returns the new node.
    //
    // `node` must belong to this list. The value is copied; pass it with `#move` to move it instead.
    #[Discardable]
    mtd insertAfter(node: *ListEntry, value: #fwd T)->*ListEntry
        where result keeps node
        where result keeps node.next
        where .tail keeps value
        where node.next keeps value
    {
        let n = .createNode(#fwd value)
        .count += 1

        n.prev = node
        n.next = node.next
        if not n.next
        {
            .tail = n
        }
        else
        {
            n.next.prev = n
        }

        node.next = n
        return n
    }
}
