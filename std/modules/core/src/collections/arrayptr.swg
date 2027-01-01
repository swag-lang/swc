#global export

using Swag

// A growable array of pointers that owns the objects they point to.
//
// It extends [[Core.Array]] with the allocation and deletion of the pointed-to objects, which all
// come from the array's allocator. Dropping or clearing the array deletes every object it holds.
// Store each object only once and allocate it with this array's allocator. Inherited insertion
// methods such as [[Core.Array.add]] copy pointer values without checking either condition.
struct ArrayPtr!{T}
{
    #[Swag.Owns]
    public using base: Array!{maybe *T}     // Embedded base state.
}

impl ArrayPtr
{
    // Deletes every pointed-to object.
    mtd opDrop()
        where drops T
        where never writes
    {
        ArrayPtr.clear(me)
    }

    #static if Reflection.canCopy(T)
    {
        // Gives a copied array its own copy of every pointed-to object; null pointers stay null.
        //
        // An element that owns a release states no copy of its own, and nothing here can duplicate
        // what it owns: the array then states none either, and is handed over with '#move'.
        mtd opPostCopy()
        {
            if not .count
            {
                return
            }

            var buffer      = .storage()
            let allocator   = .allocator
            let count       = .count
            var failedIndex = U64.Max
            var copy: maybe *T
            let failed      = Swag.catchPanic(func|ref failedIndex, ref copy, allocator, ref buffer, count|()
            {
                for i in count
                {
                    failedIndex = i
                    let oldPtr = buffer[i]
                    if not oldPtr
                    {
                        buffer[i] = null
                        continue
                    }

                    copy              = Memory.new!{T}(allocator)
                    deref unwrap copy = deref unwrap oldPtr
                    buffer[i]         = copy
                    copy              = null
                }
            })
            if failed.raised
            {
                if copy
                {
                    if buffer[failedIndex] == copy
                    {
                        buffer[failedIndex] = null
                    }

                    Memory.delete(copy, allocator)
                }

                // The remaining slots still name the source objects, so remove those aliases
                // before clear deletes the copies made for the earlier slots.
                for remaining in failedIndex until .count
                {
                    buffer[remaining] = null
                }

                .clear()
                Swag.drop(ref .base)
                Swag.init(ref .base, 1)
                Swag.panic(failed.message(), #curlocation)
            }
        }
    }

    // Returns whether the array holds no pointers.
    mtd const isEmpty()->bool => .count == 0

    // Returns whether both arrays own equal objects in the same order.
    //
    // The objects are compared, not their addresses. A null pointer equals only another null pointer.
    mtd const opEquals(other: ArrayPtr)->bool
    {
        if .count != other.count
        {
            return false
        }

        let left  = .storage()
        let right = other.storage()
        for index in .count
        {
            let leftItem  = left[index]
            let rightItem = right[index]
            if not leftItem or not rightItem
            {
                if leftItem != rightItem
                {
                    return false
                }

                continue
            }

            if not Slice.equalValues(deref leftItem, deref rightItem)
            {
                return false
            }
        }

        return true
    }

    // Deletes every pointed-to object and leaves the array empty.
    //
    // The capacity is unchanged.
    mtd clear()
        where ends .buffer
        where drops T
    {
        for item in me
        {
            Memory.delete(item, .allocator)
        }

        .truncate(0)
    }

    // Removes every pointer without deleting the pointed-to objects.
    //
    // Use this when ownership of the objects has been transferred elsewhere, for example into a
    // free list or a pool. The capacity is unchanged.
    mtd detachAll()
        where ends .buffer
    {
        .truncate(0)
    }

    // Deletes the object `item` points to, without removing its pointer from the array.
    //
    // `item` must come from this array's allocator, typically through [[allocate]]. A null `item`
    // does nothing. Remove its entry before clearing or dropping the array, or it will be deleted
    // again. Use [[deleteAt]], [[deleteAtUnordered]], or [[deleteBack]] to delete and remove it together.
    mtd destroy(item: maybe *T)
        where ends item
        where drops T
    {
        Memory.delete(item, .allocator)
    }

    // Allocates a default-initialized object from the array's allocator, without adding it to the array.
    mtd allocate()->*T
        where result from nothing => Memory.new!{T}(.allocator)

    // Allocates a default-initialized object, appends its pointer, and returns it.
    mtd addNew()->*T
        where ends .buffer
    {
        .grow(.count + 1)
        let ptr = .allocate()
        .add(ptr)
        return ptr
    }

    // Allocates a default-initialized object, inserts its pointer at `index`, and returns it.
    mtd insertNew(index: u64)->*T
        where ends .buffer
    {
        Debug.safetyBoundCheck(index <= .count, "index out of range")
        .grow(.count + 1)
        let ptr = .allocate()
        .insertAt(index, ptr)
        return ptr
    }

    // Returns the first pointer, or null when the array is empty.
    mtd const first()->maybe *T
    {
        if .isEmpty()
        {
            return null
        }

        return .toSlice()[0]
    }

    // Returns the last pointer, or null when the array is empty.
    mtd const last()->maybe *T
    {
        if .isEmpty()
        {
            return null
        }

        return .toSlice()[.count - 1]
    }

    // Returns the index of the first pointer equal to `item`, or `Swag.U64.Max` when it is absent.
    //
    // Pointers are compared by address, not by the objects they point to.
    mtd const indexOf(item: maybe *T)->u64 => Slice.findLinear(.toSlice(), item)

    // Returns whether the array holds `item`, compared by address.
    mtd const contains(item: maybe *T)->bool => .indexOf(item) != Swag.U64.Max

    // Deletes the `num` objects starting at `index` and removes their pointers, preserving the order of the rest.
    //
    // Use [[Core.Array.removeAtOrdered]] to remove the pointers without deleting the objects.
    mtd deleteAt(index: u64, num: u64 = 1)
        where ends .buffer
        where drops T
    {
        // Check the range before deleting anything: a bad index must not free unrelated objects.
        Debug.safetyBoundCheck(isRangeInBounds(.count, index, num), "index out of range")
        let buffer = .storage()
        for i in num
        {
            Memory.delete(buffer[index + i], .allocator)
        }

        .removeAtOrdered(index, num)
    }

    // Deletes the object at `index` and moves the last pointer into its place.
    //
    // The order of the remaining pointers is not preserved. Use [[Core.Array.removeAt]] to remove
    // the pointer without deleting the object.
    mtd deleteAtUnordered(index: u64)
        where ends .buffer
        where drops T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        let buffer = .storage()
        Memory.delete(buffer[index], .allocator)
        .removeAt(index)
    }

    // Deletes the last object and removes its pointer.
    //
    // Does nothing when the array is empty. Use [[Core.Array.popBack]] or [[Core.Array.removeBack]]
    // to remove the pointer without deleting the object.
    mtd deleteBack()
        where ends .buffer
        where drops T
    {
        if .isEmpty()
        {
            return
        }

        let buffer = .storage()
        Memory.delete(buffer[.count - 1], .allocator)
        .removeBack()
    }
}
