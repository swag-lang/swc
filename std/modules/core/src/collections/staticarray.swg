#global export

using Swag

// An array of at most `N` elements stored inline, with a capacity fixed at compile time.
//
// It offers the interface of [[Core.Array]] without ever allocating. Adding past the capacity
// asserts.
struct StaticArray!{T, N: u64}
{
    public
    {
        buffer: [N] T     // The inline storage that holds the elements.
        count:  u64       // The number of valid elements currently in the array.
    }
}

impl StaticArray
{
    // Returns the number of elements in the array.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Drops the initialized elements without traversing unused capacity.
    // The places are a field, which is dropped after this call: 'clear' resets them, so that no element is dropped twice.
    mtd opDrop()
        where drops T
        where never writes
    {
        .clear()
    }

    // Returns whether both arrays hold equal elements in the same order. Unused storage does not count.
    mtd const opEquals(other: StaticArray)->bool => Slice.equals(.toSlice(), other.toSlice())

    // Returns a constant pointer to the first element.
    #[Inline]
    mtd opData()->*const T => ref .slots()[0]

    // Converts the array to a mutable slice over its elements.
    #[Inline]
    mtd opCast()->[..] T => .toSlice()

    // Converts the array to an immutable slice over its elements.
    #[Inline]
    mtd const opCast()->[..] const T => .toSlice()

    // Returns a mutable slice over the elements from `lower` to `upper`, both included.
    //
    // The slice borrows storage from this array.
    #[Inline]
    mtd opSlice(lower, upper: u64)->[..] T
    {
        Debug.safetyBoundCheck(lower <= upper, "lower bound greater than upper bound")
        Debug.safetyBoundCheck(lower < .count, "lower bound out of range")
        Debug.safetyBoundCheck(upper < .count, "upper bound out of range")
        return .toSlice()[lower to upper]
    }

    // Returns a read-only slice over the same inclusive range.
    #[Inline]
    mtd const opSlice(lower, upper: u64)->[..] const T
    {
        Debug.safetyBoundCheck(lower <= upper, "lower bound greater than upper bound")
        Debug.safetyBoundCheck(lower < .count, "lower bound out of range")
        Debug.safetyBoundCheck(upper < .count, "upper bound out of range")
        return .toSlice()[lower to upper]
    }

    // Returns the address of the element at `index`.
    #[Inline]
    mtd const opIndexPtr(index: u64)->*const T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        return ref .slots()[index]
    }

    // Returns the mutable address of the element at `index`.
    #[Inline]
    mtd opIndexPtr(index: u64)->*T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        return ref .slots()[index]
    }

    // Assigns a copy of `value` to the element at `index`.
    #[Inline]
    mtd opIndexSet(index: u64, value: T)
        where Reflection.canCopy(T)
        where me keeps value
        where ends me
        where drops T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        .slots()[index] = value
    }

    // Replaces the content of the array with copies of the elements of `arr`.
    //
    // `arr` can borrow from this array. Asserts if it holds more than `N` elements.
    mtd opSet(arr: [..] const T)
        where Reflection.canCopy(T)
        where me keeps arr
        where ends me
        where drops T
        where me keeps me
    {
        Swag.assert(arr.count <= N, "slice is too big")

        // Preserve an aliased source before clearing the destination.
        if .holds(arr)
        {
            var copy: Array!{T}
            copy.add(arr)
            .opSet(copy.toSlice())
            return
        }

        .clear()
        .add(arr)
    }

    // Visits every element in order, binding `item` to the element and `index` to its position.
    //
    // Visiting by address binds `item` to a mutable pointer. Otherwise a struct element is bound
    // through a constant pointer and any other element by value.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        if not .count
        {
            return
        }

        let buffer = cast([*] T, ref .slots()[0])

        for visitIdx in .count
        {
            let element = buffer + visitIdx
            #static if ptr
            {
                #inject(stmt, item = cast(*T, element), index = visitIdx)
            }
            else if Reflection.isStruct(T)
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = element[0], index = visitIdx)
            }
        }
    }

    // Visits every element in order through const borrows.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        if not .count
        {
            return
        }

        let buffer = cast([*] const T, ref .slots()[0])

        for visitIdx in .count
        {
            let element = buffer + visitIdx
            #static if ptr
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else if Reflection.isStruct(T)
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = element[0], index = visitIdx)
            }
        }
    }

    // Returns a zero-allocation view that traverses the elements from last to first.
    mtd reversed()->ReversedSlice!{T} => reverseSlice(.toSlice())

    // Returns an immutable zero-allocation view that traverses the elements from last to first.
    mtd const reversed()->ConstReversedSlice!{T} => reverseSlice(.toSlice())

    // Returns a zero-allocation view over adjacent elements.
    mtd const pairs()->Pairs!{T} => pairsView(.toSlice())

    // Drops every element and leaves the array empty.
    //
    // The storage is inline, so this is the same as [[clear]].
    mtd free()
        where ends me
        where drops T
    {
        .clear()
    }

    // Returns whether the array contains no elements.
    #[Inline]
    mtd const isEmpty() => .count == 0

    // Returns all the places of the storage: the elements, and after them the ones that hold none.
    #[Inline]
    private mtd slots()->[..] T
        where result from me
        where never writes => .buffer

    #[Inline]
    private mtd const slots()->[..] const T
        where result from me
        where never writes => .buffer

    // Returns a mutable slice over the elements.
    #[Inline]
    mtd toSlice()->[..] T
        where result from me => .slots()[until .count]

    // Returns an immutable slice over the elements.
    #[Inline]
    mtd const toSlice()->[..] const T
        where result from me => .slots()[until .count]

    // Sets the number of elements to `newCount`.
    //
    // New elements are default-initialized, and elements past `newCount` are dropped. Asserts if
    // `newCount` exceeds `N`.
    mtd resize(newCount: u64)
        where ends me
        where drops T
    {
        if newCount == .count
        {
            return
        }

        Swag.assert(newCount <= N, "size is too big")
        if newCount > .count
        {
            let added = .slots()[.count until newCount]
            Swag.init(added.buffer, added.count)
        }
        else
        {
            let removed = .slots()[newCount until .count]
            Swag.drop(removed.buffer, removed.count)
            Swag.init(removed.buffer, removed.count)
        }

        .count = newCount
    }

    // Drops every element and leaves the array empty.
    mtd clear()
        where ends me
        where drops T
    {
        #static if Reflection.hasDrop(T)
        {
            let removed = .toSlice()
            for ref value in removed
            {
                Swag.drop(value)
            }

            Swag.init(removed.buffer, removed.count)
        }

        .count = 0
    }

    // Appends `value` unless the array already contains an equal element.
    //
    // Asserts if the array is full. The value is copied; pass it with `#move` to move it instead.
    mtd addOnce(value: #fwd T)
        where me keeps value
        where ends me
        where drops T
    {
        if .contains(value)
        {
            return
        }

        Swag.assert(.count != N, "the array is full")
        .slots()[.count] = #nodrop #fwd value
        .count += 1
    }

    // Appends `value` to the end of the array.
    //
    // Asserts if the array is full. The value is copied; pass it with `#move` to move it instead.
    mtd add(value: #fwd T)
        where me keeps value
        where ends me
        where drops T
    {
        Swag.assert(.count != N, "the array is full")
        .slots()[.count] = #nodrop #fwd value
        .count += 1
    }

    // Appends `num` uninitialized elements and returns the address of the first one.
    //
    // The caller must initialize every new element before the array reads, copies, or drops it.
    // Asserts if the array does not have enough capacity.
    mtd emplaceAddress(num: u32 = 1)->[*] T
    {
        Swag.assert(.count + num <= N, "the array is full")
        .count += num
        return .slots()[.count - num until .count].buffer
    }

    // Appends `num` default-initialized elements and returns the address of the first one.
    //
    // Asserts if the array does not have enough capacity.
    mtd emplaceInitAddress(num: u32 = 1)->[*] T
    {
        Swag.assert(.count + num <= N, "the array is full")
        .count += num
        let added = .slots()[.count - num until .count]
        Swag.init(added.buffer, added.count)
        return added.buffer
    }

    // Inserts `value` at `index`, shifting the following elements to the right.
    //
    // Asserts if the array is full. The value is copied; pass it with `#move` to move it instead.
    // Use [[Core.StaticArray.insertBorrowedAt]] for an element of this array.
    mtd insertAt(index: u64, value: #fwd T)
        where me keeps value
        where ends me
        where drops T
    {
        Swag.assert(index <= .count, "index out of range")
        if index == .count
        {
            return .add(#fwd value)
        }

        Swag.assert(.count != N, "the array is full")

        // Shifting rewrites the storage `value` may live in, so take it out first.
        var staged: T = #fwd value
        .openGap(index, 1)[0] = #relocate staged
    }

    // Inserts a copy of a borrowed value, which may be an element of this array.
    //
    // The source is saved before shifting invalidates it. The pointer is not retained.
    // Asserts if the index exceeds the count or the array is full.
    mtd insertBorrowedAt(index: u64, value: *const T)
        where Reflection.canCopy(T)
        where me keeps value
        where ends me
        where drops T
    {
        Swag.assert(index <= .count, "index out of range")
        Swag.assert(.count != N, "the array is full")
        if index == .count
        {
            return .add(deref value)
        }

        var staged = deref value
        .openGap(index, 1)[0] = #relocate staged
    }

    // Shifts the elements from `index` to the right and returns the `num` slots opened before them.
    private mtd openGap(index, num: u64)->[..] T
        where result from me
        where ends me
        where drops T
    {
        let shiftCount = .count - index
        .count += num
        let values = .toSlice()

        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            for offset in reversed(shiftCount)
            {
                values[index + num + offset] = #relocate values[index + offset]
            }
        }
        else
        {
            Slice.moveBytes(values, index + num, index, shiftCount)
        }

        return values[index until index + num]
    }

    // Returns whether `values` borrows from this array, whose storage any insertion can rewrite.
    private mtd const holds(values: maybe [..] const T)->bool
    {
        if not values.count
        {
            return false
        }

        let address = cast(u64, values!.buffer)
        let start   = cast(u64, ref .buffer)
        return address >= start and address < start + .count * #sizeof(T)
    }

    // Default-initializes the `num` slots left behind past the last element.
    //
    // The storage is inline and outlives its elements, so a vacated slot must hold a value that is
    // safe to assign over.
    #[Inline]
    private mtd resetVacatedSlots(num: u64)
        where ends me
    {
        #static if not Reflection.isPod(T)
        {
            let vacated = .slots()[.count until .count + num]
            Swag.init(vacated.buffer, vacated.count)
        }
    }

    // Inserts copies of the elements of `values` at `index`, shifting the following elements to the right.
    //
    // `values` can borrow from this array. Asserts if the array does not have enough capacity.
    mtd insertAt(index: u64, values: maybe [..] const T)
        where Reflection.canCopy(T)
        where me keeps values
        where ends me
        where drops T
    {
        let sliceCount = values.count
        if not sliceCount
        {
            return
        }

        if .holds(values)
        {
            var copy: Array!{T}
            copy.add(values)
            return .insertAt(index, copy.toSlice())
        }

        Swag.assert(index <= .count, "index out of range")
        Swag.assert(.count + sliceCount <= N, "the array is full")
        let destination = .openGap(index, sliceCount)

        #static if Reflection.hasPostCopy(T) or Reflection.hasDynamicStorage(T)
        {
            let vals = unwrap values
            for idx in sliceCount
            {
                destination[idx] = #nodrop vals[idx]
            }
        }
        else
        {
            Slice.copyElements(destination, unwrap values)
        }
    }

    // Moves the elements of `values` to `index`, shifting the following elements to the right.
    //
    // Asserts if the array does not have enough capacity.
    mtd emplaceAt(index: u64, values: [..] T)
        where Reflection.canCopy(T)
        where me keeps values
        where ends me
        where drops T
        where ends values
    {
        let sliceCount = values.count
        if not sliceCount
        {
            return
        }

        if .holds(values)
        {
            var copy: Array!{T}
            copy.add(values)
            return .emplaceAt(index, copy.toSlice())
        }

        Swag.assert(index <= .count, "index out of range")
        Swag.assert(.count + sliceCount <= N, "the array is full")
        let destination = .openGap(index, sliceCount)

        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            for idx in sliceCount
            {
                destination[idx] = #nodrop #move values[idx]
            }
        }
        else
        {
            #[Swag.Trusted("The two slices have the same count, and the source is reset below: each value has one owner")]
            {
                Memory.copy(destination.buffer, values.buffer, #sizeof(T) * sliceCount)
            }

            // A bitwise move leaves the source holding the same resources: reset it so that its
            // own drop releases nothing.
            #static if Reflection.hasDrop(T)
            {
                Swag.init(values.buffer, sliceCount)
            }
        }
    }

    // Appends copies of the elements of `values` to the end of the array.
    //
    // `values` can be null or borrow from this array. Asserts if the array does not have enough capacity.
    mtd add(values: maybe [..] const T)
        where Reflection.canCopy(T)
        where me keeps values
        where ends me
        where drops T
    {
        let sliceCount = values.count
        if not sliceCount
        {
            return
        }

        if .holds(values)
        {
            var copy: Array!{T}
            copy.add(values)
            return .add(copy.toSlice())
        }

        Swag.assert(.count + sliceCount <= N, "the array is full")
        let oldCount = .count
        .count += sliceCount

        let added = .slots()[oldCount until .count]
        #static if Reflection.hasPostCopy(T) or Reflection.hasDynamicStorage(T)
        {
            let vals = unwrap values
            for ref place, index in added
            {
                deref place = #nodrop vals[index]
            }
        }
        else
        {
            Slice.copyElements(added, unwrap values)
        }
    }

    // Removes `num` elements starting at `index`, shifting the following elements to the left.
    //
    // The order of the remaining elements is preserved.
    #[Inline]
    mtd remove(index, num: u64)
        where ends me
        where drops T
    {
        .removeAtOrdered(index, num)
    }

    // Removes the first element equal to `value` by moving the last element into its place.
    //
    // The order of the remaining elements is not preserved. Does nothing when `value` is absent.
    mtd remove!{V}(value: V)
        where me keeps me
        where ends me
        where drops T
    {
        let idx = Slice.findLinear(.toSlice(), value)
        if idx == Swag.U64.Max
        {
            return
        }

        .removeAt(idx)
    }

    // Removes the element at `index` by moving the last element into its place.
    //
    // This takes constant time, but does not preserve the order of the remaining elements.
    mtd removeAt(index: u64)
        where me keeps me
        where ends me
        where drops T
    {
        Swag.assert(index < .count, "index out of range")
        .count -= 1
        if index == .count
        {
            Swag.drop(ref .slots()[.count])
        }
        else
        {
            Swag.drop(ref .slots()[index])
            .slots()[index] = #relocate .slots()[.count]
        }

        .resetVacatedSlots(1)
    }

    // Removes `numValues` elements starting at `index`, shifting the following elements to the left.
    //
    // This is slower than [[Core.StaticArray.removeAt]], but preserves the order of the remaining elements.
    mtd removeAtOrdered(index: u64, numValues: u64 = 1)
        where ends me
        where drops T
    {
        if not numValues
        {
            return
        }

        Swag.assert(isRangeInBounds(.count, index, numValues), "index out of range")
        .count -= numValues

        #static if Reflection.hasDrop(T)
        {
            let removed = .slots()[index until index + numValues]
            Swag.drop(removed.buffer, removed.count)
        }

        if index >= .count
        {
            .resetVacatedSlots(numValues)

            return
        }

        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            for idx in index until .count
            {
                .slots()[idx] = #relocate .slots()[idx + numValues]
            }
        }
        else
        {
            Slice.moveBytes(.slots(), index, index + numValues, .count - index)
        }

        .resetVacatedSlots(numValues)
    }

    // Removes the first element equal to `value`, preserving the order of the remaining elements.
    //
    // Does nothing when `value` is absent.
    mtd removeOrdered!{V}(value: V)
        where ends me
        where drops T
    {
        let idx = Slice.findLinear(.toSlice(), value)
        if idx == Swag.U64.Max
        {
            return
        }

        .removeAtOrdered(idx)
    }

    // Returns whether the array contains an element equal to `value`.
    mtd const contains!{V}(value: V)->bool => Slice.findLinear(.toSlice(), value) != Swag.U64.Max

    // Sorts the elements in ascending order.
    //
    // The sort is not stable. See [[Core.Slice.sort]].
    mtd sort()
        where Reflection.canCompare(T)
    {
        Slice.sort(.toSlice())
    }

    // Sorts the elements in descending order.
    //
    // The sort is not stable.
    mtd sortReverse()
        where Reflection.canCompare(T)
    {
        Slice.sort(.toSlice(), descending: true)
    }

    // Sorts the elements in the order defined by `compare`.
    //
    // `compare` returns a negative value when its first argument must come first. The sort is not stable.
    mtd sort(compare: func||(T, T)->s32)
    {
        Slice.sort(.toSlice(), compare)
    }

    // Returns a copy of the first element.
    //
    // Asserts if the array is empty.
    mtd const front()->T
    {
        Swag.assert(.count > 0, "array is empty")
        let result: #returntype = .slots()[0]
        return result
    }

    // Returns the address of the first element.
    //
    // Asserts if the array is empty.
    mtd frontPtr()->*T
    {
        Swag.assert(.count > 0, "array is empty")
        return ref .slots()[0]
    }

    // Borrows the first element for reading without copying it.
    //
    // Asserts if the array is empty. Inserting, removing, or reordering elements can change which
    // element occupies the first slot.
    mtd const frontPtr()->*const T
    {
        Swag.assert(.count > 0, "array is empty")
        return ref .slots()[0]
    }

    // Returns a copy of the last element.
    //
    // Asserts if the array is empty.
    mtd const back()->T
    {
        Swag.assert(.count > 0, "array is empty")
        let result: #returntype = .slots()[.count - 1]
        return result
    }

    // Returns the address of the last element.
    //
    // Asserts if the array is empty.
    mtd backPtr()->*T
    {
        Swag.assert(.count > 0, "array is empty")
        return ref .slots()[.count - 1]
    }

    // Borrows the last element for reading without copying it.
    //
    // Asserts if the array is empty. Inserting, removing, or reordering elements can change which
    // element occupies the last slot.
    mtd const backPtr()->*const T
    {
        Swag.assert(.count > 0, "array is empty")
        return ref .slots()[.count - 1]
    }

    // Removes the last element and returns it.
    //
    // Asserts if the array is empty.
    mtd popBack()->T
        where ends me
        where drops T
    {
        Swag.assert(.count > 0, "array is empty")
        var result: #returntype
        .count -= 1
        result = #relocate .slots()[.count]
        .resetVacatedSlots(1)
        return result
    }

    // Drops and removes the last element.
    //
    // Asserts if the array is empty.
    mtd removeBack()
        where ends me
        where drops T
    {
        Swag.assert(.count > 0, "array is empty")
        .count -= 1
        Swag.drop(ref .slots()[.count])
        .resetVacatedSlots(1)
    }
}
