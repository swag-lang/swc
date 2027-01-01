#global #[Swag.StrictSafety]
#global private

using Swag

struct PriorityItem
{
    priority: s32
    id:       s32
}

tls var g_PriorityItemDrops: s32

impl PriorityItem
{
    mtd opDrop()
    {
        if .id
        {
            g_PriorityItemDrops += 1
        }
    }
}

func borrowedPriority(queue: PriorityQueue!{PriorityItem})->s32
{
    let item = queue.peekPtr()
    #assert(#typeof(item) == *const PriorityItem)
    return item.priority
}

#test
{
    var queue: PriorityQueue!{s32}
    let failed = Swag.catchPanic(func|ref queue|() { queue.push(1) })
    Swag.require(failed.raised and failed.message() == "priority queue has not been initialized with a comparator")
    Swag.require(queue.isEmpty())
}

// Empty queues reject every operation that needs a top element.
#test
{
    var queue: PriorityQueue!{s32}
    let peekFailed         = Swag.catchPanic(func|ref queue|() { discard queue.peek() })
    let popFailed          = Swag.catchPanic(func|ref queue|() { discard queue.pop() })
    let pointerFailed      = Swag.catchPanic(func|ref queue|() { discard queue.peekPtr() })
    let constQueue         = cast(*const PriorityQueue!{s32}, ref queue)
    let constPointerFailed = Swag.catchPanic(func|constQueue|() { discard constQueue.peekPtr() })

    Swag.require(peekFailed.raised and popFailed.raised and pointerFailed.raised and constPointerFailed.raised)
    Swag.require(queue.isEmpty())
}

#test
{
    var queue: PriorityQueue!{s32}
    queue.initialize(func(left, right: *const s32)->s32 => deref left <=> deref right)
    queue.push(5)
    queue.push(1)
    queue.push(3)
    queue.push(1)

    Swag.require(queue.peek() == 1)
    Swag.require(queue.pop() == 1)
    Swag.require(queue.pop() == 1)
    Swag.require(queue.pop() == 3)
    Swag.require(queue.pop() == 5)
    Swag.require(queue.isEmpty())
}

#test
{
    var queue: PriorityQueue!{s32}
    queue.initialize(func(left, right: *const s32)->s32 => deref right <=> deref left)
    queue.reserve(8)
    queue.push(2)
    queue.push(9)
    queue.push(4)

    Swag.require(queue.capacity() >= 8)
    Swag.require(queue.pop() == 9)
    Swag.require(queue.pop() == 4)
    Swag.require(queue.pop() == 2)
}

#test
{
    g_PriorityItemDrops = 0
    scope
    {
        var queue: PriorityQueue!{PriorityItem}
        queue.initialize(func(left, right: *const PriorityItem)->s32 => left.priority <=> right.priority)
        var later  = PriorityItem{priority: 4, id: 4}
        var first  = PriorityItem{priority: 1, id: 1}
        var second = PriorityItem{priority: 2, id: 2}
        queue.push(#move later)
        queue.push(#move first)
        queue.push(#move second)

        Swag.require(borrowedPriority(queue) == 1)
        Swag.require(g_PriorityItemDrops == 0)

        let poppedFirst = queue.pop()
        Swag.require(poppedFirst.id == 1)
        let poppedSecond = queue.pop()
        Swag.require(poppedSecond.id == 2)
    }

    Swag.require(g_PriorityItemDrops == 3)
}

// Reserving less storage preserves the elements and their existing capacity.
#test
{
    var queue = PriorityQueue!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    queue.push(42)
    let capacity = queue.capacity()
    queue.reserve(0)
    Swag.require(queue.count == 1 and queue.capacity() == capacity)
    Swag.require(queue.pop() == 42)
}

// Clearing retains storage and its comparator so the queue can be reused.
#test
{
    var queue = PriorityQueue!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    queue.reserve(8)
    queue.push(4)
    queue.push(1)
    let capacity = queue.capacity()

    queue.clear()
    Swag.require(queue.isEmpty() and queue.capacity() == capacity)

    queue.push(3)
    queue.push(2)
    Swag.require(queue.pop() == 2)
    Swag.require(queue.pop() == 3)
}

// Growing an existing heap keeps every value in priority order.
#test
{
    var queue = PriorityQueue!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    queue.push(7)
    queue.push(1)
    queue.push(5)
    queue.push(3)

    let requestedCapacity = queue.capacity() + 8
    queue.reserve(requestedCapacity)
    Swag.require(queue.capacity() >= requestedCapacity)

    queue.push(2)
    Swag.require(queue.pop() == 1)
    Swag.require(queue.pop() == 2)
    Swag.require(queue.pop() == 3)
    Swag.require(queue.pop() == 5)
    Swag.require(queue.pop() == 7)
    Swag.require(queue.isEmpty())
}

// Freeing releases the heap storage but preserves the comparator for later pushes.
#test
{
    var queue = PriorityQueue!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    queue.push(4)
    queue.push(1)
    queue.free()
    Swag.require(queue.isEmpty() and queue.capacity() == 0)

    queue.push(3)
    queue.push(2)
    let first = queue.pop()
    let last  = queue.pop()
    Swag.require(first == 2 and last == 3)
}
