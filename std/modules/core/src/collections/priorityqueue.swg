#global export

using Swag

// A binary-heap priority queue whose comparator selects the element returned first.
//
// A comparator returns a negative value when its left operand has higher priority than its right
// operand. Call [[PriorityQueue.initialize]] before the first operation to select the ordering
// explicitly. Growth can invalidate every pointer borrowed from the queue.
struct PriorityQueue!{T}
{
    private
    {
        items:      Array!{T}
        comparator: maybe func(*const T, *const T)->s32
    }

    public readonly count: u64     // The number of elements in the queue.
}

impl PriorityQueue
{
    // Creates an empty priority queue that uses `comparator` to order elements.
    func create(comparator: func(*const T, *const T)->s32)->PriorityQueue
    {
        var result: #returntype
        result.initialize(comparator)
        return result
    }

    // Selects the comparator used by subsequent operations.
    //
    // The queue must be empty so that no element was positioned by another ordering.
    mtd initialize(comparator: func(*const T, *const T)->s32)
    {
        Swag.assert(comparator != null)
        Swag.assert(.isEmpty(), "priority queue is not empty")
        .comparator = comparator
    }

    // Returns the number of elements in the queue.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Returns whether the queue contains no elements.
    #[Inline]
    mtd const isEmpty()->bool => .count == 0

    // Returns whether both queues hold equal elements, whatever order they were pushed in.
    //
    // The comparators do not count.
    mtd const opEquals(other: PriorityQueue)->bool
    {
        if .count != other.count
        {
            return false
        }

        if .items == other.items
        {
            return true
        }

        // Equal elements have one priority, so ordering both sides leaves only equal priorities to match.
        let left  = .itemsByPriority(ref .items)
        var right = .itemsByPriority(ref other.items)
        var first = 0_u64
        while first < .count
        {
            var last = first + 1
            while last < .count and .compareItems(deref left[first], deref left[last]) == 0
            {
                last += 1
            }

            for index in first until last
            {
                var match = index
                while match < last and not Slice.equalValues(deref left[index], deref right[match])
                {
                    match += 1
                }

                if match == last
                {
                    return false
                }

                right.swap(index, match)
            }

            first = last
        }

        return true
    }

    private mtd const itemsByPriority(source: *const Array!{T})->Array!{*const T}
    {
        var result: #returntype
        result.reserve(source.count)
        for ref item in deref source
        {
            result.add(item)
        }

        let compare = unwrap .comparator
        result.sort(func|compare|(left, right) => compare(left, right))
        return result
    }

    // Returns the number of elements that fit without allocating.
    #[Inline]
    mtd const capacity()->u64 => .items.capacity

    // Reserves storage for at least `newCapacity` elements without changing the queue.
    //
    // Requests at or below the current capacity, including zero, do nothing.
    mtd reserve(newCapacity: u64)
        where ends .items.buffer
        where drops T
    {
        if newCapacity <= .capacity()
        {
            return
        }

        .items.reserve(newCapacity)
    }

    private mtd const compareItems(left, right: T)->s32
    {
        if .comparator
        {
            return (unwrap .comparator)(ref left, ref right)
        }

        Swag.assert(false, "priority queue has not been initialized with a comparator")
        return 0
    }

    // Adds `value` to the queue.
    //
    // The value is copied; pass it with `#move` to transfer it.
    mtd push(value: #fwd T)
        where .items.buffer keeps value
        where ends .items.buffer
        where drops T
    {
        Swag.assert(.comparator != null, "priority queue has not been initialized with a comparator")
        .items.add(#fwd value)
        .count += 1

        var child = .count - 1
        while child
        {
            let parent = (child - 1) / 2
            if .compareItems(.items[parent], .items[child]) <= 0
            {
                break
            }

            .items.swap(parent, child)
            child = parent
        }
    }

    // Returns the address of the highest-priority element and asserts if the queue is empty.
    //
    // Mutating it in a way that changes its priority violates the heap ordering.
    mtd peekPtr()->*T
    {
        Swag.assert(.count > 0, "priority queue is empty")
        return ref .items[0]
    }

    // Borrows the highest-priority element for reading without copying it.
    //
    // Asserts if the queue is empty. Mutation of the queue can invalidate the pointer.
    mtd const peekPtr()->*const T
    {
        Swag.assert(.count > 0, "priority queue is empty")
        return ref .items[0]
    }

    // Returns a copy of the highest-priority element and asserts if the queue is empty.
    mtd const peek()->T
    {
        Swag.assert(.count > 0, "priority queue is empty")
        let result: #returntype = .items[0]
        return result
    }

    // Removes and returns the highest-priority element and asserts if the queue is empty.
    mtd pop()->T
        where ends .items.buffer
        where drops T
    {
        Swag.assert(.count > 0, "priority queue is empty")
        .items.swap(0, .count - 1)
        var result: #returntype = .items.popBack()
        .count -= 1

        var parent = 0_u64
        for
        {
            let left = parent * 2 + 1
            if left >= .count
            {
                break
            }

            let right = left + 1
            var child = left
            if right < .count and .compareItems(.items[right], .items[left]) < 0
            {
                child = right
            }

            if .compareItems(.items[parent], .items[child]) <= 0
            {
                break
            }

            .items.swap(parent, child)
            parent = child
        }

        return result
    }

    // Removes all elements while retaining allocated storage and the selected comparator.
    mtd clear()
        where ends .items.buffer
        where drops T
    {
        .items.clear()
        .count = 0
    }

    // Removes all elements and releases allocated storage.
    mtd free()
        where ends .items.buffer
        where drops T
    {
        .items.free()
        .count = 0
    }
}
