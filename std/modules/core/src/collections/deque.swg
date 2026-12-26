#global export

using Swag

// A double-ended queue with amortized constant-time insertion and removal at both ends.
//
// The queue owns its elements. Growth or rebalancing can invalidate every pointer
// and iterator borrowed from it. Indexed access is constant time but is intended for inspection;
// use [[Deque.pushFront]], [[Deque.pushBack]], [[Deque.popFront]], and [[Deque.popBack]] for queue work.
struct Deque!{T}
{
    private
    {
        frontItems: Array!{T}     // Front segment in reverse logical order.
        backItems:  Array!{T}     // Back segment in logical order.
    }

    public readonly count: u64     // The number of elements in the queue.
}

impl Deque
{
    // Returns the number of elements in the queue.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Returns whether the queue contains no elements.
    #[Inline]
    mtd const isEmpty()->bool => .count == 0

    // Returns whether both queues hold equal elements in the same order.
    mtd const opEquals(other: Deque)->bool
    {
        if .count != other.count
        {
            return false
        }

        for index in .count where not Slice.equalValues(me[index], other[index])
        {
            return false
        }

        return true
    }

    // Returns the combined capacity of the two internal segments.
    #[Inline]
    mtd const capacity()->u64 => .frontItems.capacity + .backItems.capacity

    // Reserves combined storage for at least `newCapacity` elements.
    //
    // Existing elements are preserved. Requests at or below the current capacity, including
    // zero, do nothing. Additional storage is split between both ends.
    mtd reserve(newCapacity: u64)
        where ends .frontItems.buffer
        where ends .backItems.buffer
        where drops T
    {
        if newCapacity <= .capacity()
        {
            return
        }

        let frontCapacity = newCapacity / 2 + newCapacity % 2
        let backCapacity  = newCapacity - frontCapacity
        if frontCapacity > .frontItems.capacity
        {
            .frontItems.reserve(frontCapacity)
        }

        if backCapacity > .backItems.capacity
        {
            .backItems.reserve(backCapacity)
        }
    }

    // Returns the mutable address of the element at logical `index` from the front.
    mtd opIndexPtr(index: u64)->*T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        if index < .frontItems.count
        {
            return ref .frontItems[.frontItems.count - index - 1]
        }

        return ref .backItems[index - .frontItems.count]
    }

    // Returns the address of the element at logical `index` from the front.
    mtd const opIndexPtr(index: u64)->*const T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        if index < .frontItems.count
        {
            return ref .frontItems[.frontItems.count - index - 1]
        }

        return ref .backItems[index - .frontItems.count]
    }

    // Assigns a copy of `value` to the element at logical `index` from the front.
    mtd opIndexSet(index: u64, value: T)
        where Reflection.canCopy(T)
        where .frontItems.buffer keeps value
        where .backItems.buffer keeps value
        where drops T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        if index < .frontItems.count
        {
            .frontItems[.frontItems.count - index - 1] = value
        }
        else
        {
            .backItems[index - .frontItems.count] = value
        }
    }

    // Adds `value` at the front of the queue.
    //
    // The value is copied; pass it with `#move` to transfer it.
    mtd pushFront(value: #fwd T)
        where .frontItems.buffer keeps value
        where ends .frontItems.buffer
        where drops T
    {
        .frontItems.add(#fwd value)
        .count += 1
    }

    // Adds `value` at the back of the queue.
    //
    // The value is copied; pass it with `#move` to transfer it.
    mtd pushBack(value: #fwd T)
        where .backItems.buffer keeps value
        where ends .backItems.buffer
        where drops T
    {
        .backItems.add(#fwd value)
        .count += 1
    }

    // Refills an empty front segment with the logical front half of the back segment.
    private mtd ensureFrontSegment()
        where ends .frontItems
        where ends .backItems
        where .frontItems keeps .backItems.buffer
        where .backItems keeps .backItems.buffer
        where drops T
    {
        if .frontItems.count or not .backItems.count
        {
            return
        }

        let sourceCount = .backItems.count
        let frontCount  = (sourceCount + 1) / 2
        var newFront: Array!{T}
        var newBack:  Array!{T}
        newFront.reserve(frontCount)
        newBack.reserve(sourceCount - frontCount)

        for index in reversed(frontCount)
        {
            newFront.add(#move .backItems[index])
        }

        for index in frontCount until sourceCount
        {
            newBack.add(#move .backItems[index])
        }

        .frontItems = #move newFront
        .backItems  = #move newBack
    }

    // Refills an empty back segment with the logical back half of the front segment.
    private mtd ensureBackSegment()
        where ends .frontItems
        where ends .backItems
        where .frontItems keeps .frontItems.buffer
        where .backItems keeps .frontItems.buffer
        where drops T
    {
        if .backItems.count or not .frontItems.count
        {
            return
        }

        let sourceCount = .frontItems.count
        let backCount   = (sourceCount + 1) / 2
        let frontCount  = sourceCount - backCount
        var newFront: Array!{T}
        var newBack:  Array!{T}
        newFront.reserve(frontCount)
        newBack.reserve(backCount)

        for index in reversed(frontCount)
        {
            newFront.add(#move .frontItems[sourceCount - index - 1])
        }

        for index in frontCount until sourceCount
        {
            newBack.add(#move .frontItems[sourceCount - index - 1])
        }

        .frontItems = #move newFront
        .backItems  = #move newBack
    }

    // Returns the address of the front element and asserts if the queue is empty.
    //
    // This operation does not allocate, move elements, or invalidate existing borrows.
    mtd frontPtr()->*T
    {
        Swag.assert(.count > 0, "deque is empty")
        return .opIndexPtr(0)
    }

    // Borrows the front element for reading without copying it or changing the queue.
    //
    // Asserts if the queue is empty. Mutation of the queue can invalidate the pointer.
    mtd const frontPtr()->*const T
    {
        Swag.assert(.count > 0, "deque is empty")
        return .opIndexPtr(0)
    }

    // Returns a copy of the front element and asserts if the queue is empty.
    mtd const front()->T
    {
        Swag.assert(.count > 0, "deque is empty")
        let result: #returntype = deref .opIndexPtr(0)
        return result
    }

    // Returns the address of the back element and asserts if the queue is empty.
    //
    // This operation does not allocate, move elements, or invalidate existing borrows.
    mtd backPtr()->*T
    {
        Swag.assert(.count > 0, "deque is empty")
        return .opIndexPtr(.count - 1)
    }

    // Borrows the back element for reading without copying it or changing the queue.
    //
    // Asserts if the queue is empty. Mutation of the queue can invalidate the pointer.
    mtd const backPtr()->*const T
    {
        Swag.assert(.count > 0, "deque is empty")
        return .opIndexPtr(.count - 1)
    }

    // Returns a copy of the back element and asserts if the queue is empty.
    mtd const back()->T
    {
        Swag.assert(.count > 0, "deque is empty")
        let result: #returntype = deref .opIndexPtr(.count - 1)
        return result
    }

    // Removes and returns the front element and asserts if the queue is empty.
    mtd popFront()->T
        where ends .frontItems
        where ends .backItems
        where drops T
    {
        Swag.assert(.count > 0, "deque is empty")
        .ensureFrontSegment()
        .count -= 1
        return .frontItems.popBack()
    }

    // Removes and returns the back element and asserts if the queue is empty.
    mtd popBack()->T
        where ends .frontItems
        where ends .backItems
        where drops T
    {
        Swag.assert(.count > 0, "deque is empty")
        .ensureBackSegment()
        .count -= 1
        return .backItems.popBack()
    }

    // Removes all elements while retaining allocated storage at both ends.
    mtd clear()
        where ends .frontItems.buffer
        where ends .backItems.buffer
        where drops T
    {
        .frontItems.clear()
        .backItems.clear()
        .count = 0
    }

    // Removes all elements and releases allocated storage at both ends.
    mtd free()
        where ends .frontItems.buffer
        where ends .backItems.buffer
        where drops T
    {
        .frontItems.free()
        .backItems.free()
        .count = 0
    }

    // Iterates elements in logical order from front to back.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        scope(Up)
        for itemIndex in .count
        {
            var itemPtr: [*] T
            if itemIndex < .frontItems.count
            {
                itemPtr = .frontItems.storage() + .frontItems.count - itemIndex - 1
            }
            else
            {
                itemPtr = .backItems.storage() + itemIndex - .frontItems.count
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            item = cast(*T, itemPtr),
                            index = itemIndex,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            item = visitedValue(itemPtr),
                            index = itemIndex,
                            break = break to Up,
                            continue = break to Down)
                }
            }
        }
    }

    // Iterates elements in logical order from front to back through const borrows.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        scope(Up)
        for itemIndex in .count
        {
            var itemPtr: [*] const T
            if itemIndex < .frontItems.count
            {
                itemPtr = .frontItems.storage() + .frontItems.count - itemIndex - 1
            }
            else
            {
                itemPtr = .backItems.storage() + itemIndex - .frontItems.count
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            item = cast(*const T, itemPtr),
                            index = itemIndex,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            item = visitedValue(itemPtr),
                            index = itemIndex,
                            break = break to Up,
                            continue = break to Down)
                }
            }
        }
    }
}
