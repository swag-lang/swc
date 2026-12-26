#global export

using Swag

internal func isRangeInBounds(count, index, length: u64)->bool => index <= count and length <= count - index

// A growable, contiguous array of elements of type `T`.
//
// The array owns its elements and its buffer, which grows as elements are added and is released
// when the array is dropped. Growth can move the elements and invalidates every pointer and slice
// borrowed from the array.
//
// An array is a header over a memory block, and that header is part of its contract: the
// serializers, the reflection helpers and the formatters build one over storage they already
// own. Writing 'count' is also how a caller truncates without dropping the elements, which
// 'clear' and 'resize' deliberately do not do. So these fields stay writable, unlike the state
// of a type that maintains an invariant across its fields.
struct Array!{T}
{
    public
    {
        allocator: maybe IAllocator     // The allocator used for memory operations.
        #[Swag.Owns]
        buffer:   maybe [*] T     // Pointer to the contiguous memory block holding the elements.
        count:    u64             // The number of valid elements currently in the array.
        capacity: u64             // The total number of elements that can be stored in the allocated buffer.
    }
}

impl Array
{
    // Returns the number of elements in the array.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Returns a constant pointer to the first element, or null when no buffer is allocated.
    #[Inline]
    mtd opData()->maybe *const T => .buffer

    // Drops every element and releases the buffer.
    //
    // Many arrays end without one, and only the others are worth a call.
    #[Inline]
    mtd opDrop()
        where ends .buffer
        where drops T
        where never writes
    {
        if .buffer
        {
            .releaseStorage()
        }
    }

    // Returns whether both arrays hold equal elements in the same order.
    //
    // Each element compares as its own type does; the capacity and the allocator do not count.
    mtd const opEquals(other: Array)->bool => Slice.equals(.toSlice(), other.toSlice())

    #static if Reflection.canCopy(T)
    {
        // Gives a copied array its own buffer holding copies of the elements.
        //
        // An element that owns a release states no copy of its own, and nothing here can duplicate
        // what it owns: the array then states none either, and is handed over with '#move'.
        mtd opPostCopy()
            where ends .buffer
        {
            if not .buffer
            {
                return
            }

            if not .count
            {
                .buffer   = null
                .capacity = 0
                return
            }

            let copied = .toSlice()
            .buffer   = null
            .capacity = 0
            #[Swag.Trusted("The elements belong to the array that was copied, and this one has no buffer yet that 'realloc' could end")]
            {
                .realloc(copied.count)
                copyElements(.slots(), copied)
            }
        }
    }

    // Converts the array to a mutable slice over its elements.
    #[Inline]
    mtd opCast()->[..] T => .toSlice()

    // Converts the array to an immutable slice over its elements.
    #[Inline]
    mtd const opCast()->[..] const T => .toSlice()

    // Returns a mutable slice over the elements from `lower` to `upper`, both included.
    //
    // The slice borrows the array storage. Reallocation invalidates it.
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
        where result from .buffer
        where never writes
    {
        Debug.safetyBoundCheck(cast(u64, index) < .count, "index out of range")
        return ref .toSlice()[index]
    }

    // Returns the mutable address of the element at `index`.
    #[Inline]
    mtd opIndexPtr(index: u64)->*T
        where result from .buffer
        where never writes
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        return ref .toSlice()[index]
    }

    // Assigns a copy of `value` to the element at `index`.
    #[Inline]
    mtd opIndexSet(index: u64, value: T)
        where Reflection.canCopy(T)
        where .buffer keeps value
        where drops T
    {
        Debug.safetyBoundCheck(cast(u64, index) < .count, "index out of range")
        .toSlice()[index] = value
    }

    // Replaces the content of the array with copies of the elements of `arr`.
    //
    // `arr` can borrow from this array.
    mtd opSet(arr: [..] const T)
        where Reflection.canCopy(T)
        where .buffer keeps arr
        where ends .buffer
    {
        // Preserve an aliased source before clearing the destination.
        if .holds(arr)
        {
            var copy: Array!{T}
            copy.add(arr)
            .opSet(copy.toSlice())
            return
        }

        // Grow before clearing so an allocation failure leaves the old elements intact.
        .grow(arr.count)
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

        let elements = .toSlice()
        for visitIdx in elements.count
        {
            let element = ref elements[visitIdx]
            #static if ptr
            {
                #inject(stmt, item = cast(*T, element), index = visitIdx)
            }
            else if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = deref element, index = visitIdx)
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

        let elements = .toSlice()
        for visitIdx in elements.count
        {
            let element = ref elements[visitIdx]
            #static if ptr
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, element), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = deref element, index = visitIdx)
            }
        }
    }

    // Returns a zero-allocation view that traverses the elements from last to first.
    mtd reversed()->ReversedSlice!{T} => reverseSlice(.toSlice())

    // Returns an immutable zero-allocation view that traverses the elements from last to first.
    mtd const reversed()->ConstReversedSlice!{T} => reverseSlice(.toSlice())

    // Returns a zero-allocation view over adjacent elements.
    mtd const pairs()->Pairs!{T} => pairsView(.toSlice())

    // Returns the mutable address of the element at `x`.
    #[Inline]
    mtd ptr1(x: u64)->*T
    {
        Debug.safetyBoundCheck(x < .count, "index out of range")
        return ref .toSlice()[x]
    }

    // Returns the mutable address of the element at column `x` and row `y` of a grid `w` elements wide.
    //
    // The array is read as a row-major grid, so the element index is `x + y * w`.
    #[Inline]
    mtd ptr2(x, y, w: u64)->*T
    {
        // Inside the check, so a build without bound checks never runs the division.
        Debug.safetyBoundCheck(x < w and x < .count and y <= (.count - x - 1) / w, "index out of range")
        return ref .toSlice()[x + y * w]
    }

    // Selects the allocator of the storage, for an array that has no buffer yet.
    //
    // With null, the first allocation takes the allocator of the current context.
    #[Swag.Inline]
    mtd setAllocator(allocator: maybe IAllocator)
        where .allocator keeps allocator
    {
        Swag.assert(.buffer == null, "the array already has a buffer")
        me.allocator = allocator
    }

    // Makes an array that takes over a block of `allocator` with room for `capacity` elements, whose `count` first ones are elements.
    #[Swag.Trusted("The caller gives the whole block and what it holds, and keeps nothing of it")]
    internal func fromStorage(allocator: IAllocator, buffer: [*] T, count, capacity: u64)->Array!{T}
        where result from allocator
        where ends buffer
    {
        return {allocator: allocator, buffer: buffer, count: count, capacity: capacity}
    }

    // Replaces the storage of an array that is seen as bytes, because the type of its elements is only known at run time.
    //
    // `buffer` is a block of `allocator` with room for `capacity` elements, and holds the elements of the array already.
    internal mtd setRuntimeStorage(allocator: maybe IAllocator, buffer: maybe [*] T, capacity: u64)
        where T == u8
        where .allocator keeps allocator
        where .buffer keeps buffer
        where ends .buffer
    {
        me.allocator = allocator
        me.buffer    = buffer
        me.capacity  = capacity
    }

    // Returns all the places of the buffer: the elements, and after them the ones that hold no value.
    #[Inline]
    private mtd slots()->[..] T
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The buffer always has 'capacity' places: only 'realloc' and 'opPostCopy' set both, together")]
        {
            return Swag.makeSlice(.buffer, .capacity)
        }
    }

    // Returns the size in bytes of `capacity` elements.
    private func byteCount(capacity: u64)->u64
    {
        if capacity > Swag.U64.Max / #sizeof(T)
        {
            Swag.panic("Array capacity exceeds addressable memory", #curlocation)
        }

        return capacity * #sizeof(T)
    }

    // Gives the array the allocator of the context when it has none.
    private mtd ensureAllocator()
    {
        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }
    }

    // Copies the elements of `source` to as many places that hold no value.
    private func copyElements(target: [..] T, source: [..] const T)
        where Reflection.canCopy(T)
        where target keeps source
    {
        #static if Reflection.hasPostCopy(T) or Reflection.hasDynamicStorage(T)
        {
            initSlots(target)
            for ref place, index in target
            {
                deref place = #nodrop source[index]
            }
        }
        else
        {
            Swag.assert(target.count == source.count)
            #[Swag.Trusted("The two slices have the same count, and a copy of the bytes of 'T' is a copy of its value")]
            {
                Memory.copy(target.buffer, source.buffer, #sizeof(T) * target.count)
            }
        }
    }

    // Gives a value to places that hold none, where an assignment needs one.
    #[Inline]
    private func initSlots(slots: [..] T)
    {
        #static if Reflection.hasDrop(T) or
                   Reflection.hasPostCopy(T) or
                   Reflection.hasPostMove(T) or
                   Reflection.hasDynamicStorage(T)
        {
            if slots.count
            {
                Swag.init(slots.buffer, slots.count)
            }
        }
    }

    // Gives a value to a place that holds none, where an assignment needs one.
    #[Inline]
    private func initSlot(slot: *T)
    {
        #static if Reflection.hasDrop(T) or
                   Reflection.hasPostCopy(T) or
                   Reflection.hasPostMove(T) or
                   Reflection.hasDynamicStorage(T)
        {
            Swag.init(slot)
        }
    }

    // Reallocates the buffer to `newCapacity` elements, relocating the existing ones.
    private mtd realloc(newCapacity: u64)
        where ends .buffer
    {
        let newSize = byteCount(newCapacity)
        .ensureAllocator()
        if newCapacity == 0
        {
            Memory.free(.buffer, .capacity * #sizeof(T), .allocator)
            .buffer   = null
            .capacity = 0
            return
        }

        let isMoving = .buffer != null
        let address  = cast(u64, .buffer)
        .buffer   = cast([*] T, Memory.realloc(.buffer, newSize, .capacity * #sizeof(T), .allocator, #alignof(T)))
        .capacity = newCapacity

        // Elements that moved to a new block must be told so through 'opPostMove'.
        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            if isMoving and cast(u64, .buffer) != address
            {
                Swag.postMove(.buffer, .count)
            }
        }
    }

    // Drops every element, releases the buffer, and leaves the array empty.
    mtd free()
        where ends .buffer
        where drops T
    {
        if .buffer
        {
            .releaseStorage()
            .buffer = null
            .count, .capacity = 0
        }
    }

    // Drops every element and releases the buffer, whose address stays in the array.
    private mtd releaseStorage()
        where ends .buffer
        where drops T
        where never writes
    {
        #static if Reflection.hasDrop(T)
        {
            Swag.drop(.buffer, .count)
        }

        Memory.free(.buffer, .capacity * #sizeof(T), .allocator)
    }

    // Creates a byte array holding `size` zero bytes.
    func createBuffer(size: u64)->Array!{u8}
    {
        var result: #returntype
        result.resize(size)
        return result
    }

    // Returns whether the array contains no elements.
    #[Inline]
    mtd const isEmpty() => .count == 0

    // Returns a mutable slice containing all elements of the array.
    mtd toSlice()->[..] T
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The 'count' first places of the buffer hold the elements")]
        {
            return Swag.makeSlice(.buffer, .count)
        }
    }

    // Returns an immutable slice containing all elements of the array.
    mtd const toSlice()->[..] const T
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The 'count' first places of the buffer hold the elements")]
        {
            return Swag.makeSlice(.buffer, .count)
        }
    }

    // Returns the contiguous storage as a pointer the caller walks itself.
    //
    // An array with no allocated buffer returns a non-null sentinel aligned for the element
    // type. That address must not be dereferenced. An empty array may still own reserved storage;
    // check 'isEmpty' before walking, or use 'toSlice' when the walk should carry its own bounds.
    //
    // The pointer is mutable whatever the receiver, exactly like reading the field was: a
    // container that hands out its storage hands out the storage itself.
    #[Inline]
    mtd const storage()->[*] T
        where never writes => .buffer orelse cast([*] T, cast(u64, #alignof(T)))

    // Ensures the capacity can hold at least `newCount` elements, at least doubling it when it grows.
    //
    // The element count is unchanged. A caller that adds a known number of elements several times over
    // keeps the amortized cost of [[Array.add]] this way. See also [[reserve]].
    #[Swag.Inline]
    mtd grow(newCount: u64)
        where ends .buffer
        where drops T
    {
        if newCount > .capacity
        {
            .reserve(Math.max(.capacity * 2, newCount))
        }
    }

    // Sets the capacity to at least `newCapacity`, keeping the elements already stored.
    //
    // Asking for a capacity of zero is the one exception: it releases the buffer and empties the
    // array, which is what 'free' does. A request that cannot fit in an addressable allocation panics.
    mtd reserve(newCapacity: u64)
        where ends .buffer
        where drops T
    {
        if not newCapacity
        {
            .free()
            .buffer = null
            .count, .capacity = 0
            return
        }

        if newCapacity <= .capacity
        {
            return
        }

        .realloc(newCapacity)
    }

    // Grows the array to at least `newCount` elements, default-initializing the new ones.
    //
    // An array that already holds `newCount` elements or more is unchanged.
    mtd growResize(newCount: u64)
    {
        if newCount <= .count
        {
            return
        }

        .grow(newCount)
        .resize(newCount)
    }

    // Sets the number of elements to `newCount`.
    //
    // New elements are default-initialized, and elements past `newCount` are dropped.
    mtd resize(newCount: u64)
        where ends .buffer
        where drops T
    {
        if newCount == .count
        {
            return
        }

        if newCount > .count
        {
            .grow(newCount)
            Swag.init(.slots()[.count until newCount].buffer, newCount - .count)
            .count = newCount
        }
        else
        {
            let removed = .toSlice()[newCount to]
            .count = newCount
            Swag.drop(removed.buffer, removed.count)
        }
    }

    // Sets the number of elements to `newCount`, without giving a value to the new ones.
    //
    // `T` is a number, or a struct or an array of numbers, so that any bytes are a valid value until the caller writes the
    // elements: a boolean, a rune or an enumeration has bytes that are none of its values, and needs [[Core.Array.resize]]. The first elements
    // stay as they are, and a growth follows [[Core.Array.grow]]: reserve before to choose the capacity. A place that was
    // written through [[Core.Array.storage]] below the capacity keeps what was written there.
    #[Swag.Inline]
    mtd resizeUninitialized(newCount: u64)
        where Slice.isRecordValue(T)
        where ends .buffer
    {
        .grow(newCount)
        .count = newCount
    }

    // Drops the elements past `newCount`, which cannot be more than the number of elements, and keeps the buffer.
    #[Swag.Inline]
    mtd truncate(newCount: u64)
        where ends .buffer
        where drops T
    {
        Debug.safetyBoundCheck(newCount <= .count, "index out of range")
        #static if Reflection.hasDrop(T)
        {
            let removed = .toSlice()[newCount to]
            Swag.drop(removed.buffer, removed.count)
        }

        .count = newCount
    }

    // Drops every element and leaves the array empty, keeping its buffer for reuse.
    mtd clear()
        where ends .buffer
        where drops T
    {
        #static if Reflection.hasDrop(T)
        {
            for ref value in .toSlice()
            {
                Swag.drop(value)
            }
        }

        .count = 0
    }

    // Assigns a copy of `value` to every element.
    mtd fill(value: T)
        where .buffer keeps value
        where drops T
    {
        for ref place in .toSlice()
        {
            deref place = value
        }
    }

    // Appends `value` unless the array already contains an equal element.
    //
    // The containment check is a linear search. The value is copied; pass it with `#move` to move
    // it instead. Use [[Core.Array.addOnceBorrowed]] for an element of this array.
    mtd addOnce(value: #fwd T)
        where .buffer keeps value
        where ends .buffer
    {
        if .contains(value)
        {
            return
        }

        .add(#fwd value)
    }

    // Borrows an element for the containment check and copies it only when absent.
    mtd addOnceBorrowed(value: *const T)
        where Reflection.canCopy(T)
        where .buffer keeps value
        where ends .buffer
    {
        if .contains(deref value)
        {
            return
        }

        .addBorrowed(value)
    }

    // Appends `value` to the end of the array.
    //
    // The value is copied; pass it with `#move` to move it instead. Use [[Core.Array.addBorrowed]]
    // to borrow an element of this array.
    mtd add(value: #fwd T)
        where .buffer keeps value
        where ends .buffer
        where drops T
    {
        // Growing releases the storage `value` may live in, so take it out first.
        if .count == .capacity
        {
            var staged: T = #fwd value
            deref .appendSlot() = #relocate staged
            .count += 1
            return
        }

        let places = .slots()
        initSlot(ref places[.count])
        places[.count] = #nodrop #fwd value
        .count         += 1
    }

    // Copies a borrowed value, which may be an element of this array.
    //
    // The source is saved before any growth invalidates it. The pointer is not retained.
    mtd addBorrowed(value: *const T)
        where Reflection.canCopy(T)
        where .buffer keeps value
        where ends .buffer
    {
        if .count == .capacity
        {
            var staged = deref value
            deref .appendSlot() = #relocate staged
            .count += 1
            return
        }

        let places = .slots()
        initSlot(ref places[.count])
        places[.count] = #nodrop deref value
        .count         += 1
    }

    // Returns the place after the last element, once there is room for it.
    private mtd appendSlot()->*T
        where result from .buffer
        where ends .buffer
    {
        .grow(.count + 1)
        let place = ref .slots()[.count]
        initSlot(place)
        return place
    }

    // Appends `num` uninitialized elements and returns the address of the first one.
    //
    // The caller must initialize every new element before the array reads, copies, or drops it.
    mtd emplaceAddress(num: u32 = 1)->[*] T
        where ends .buffer
        where drops T
    {
        if not num
        {
            return .storage()
        }

        .grow(.count + num)
        .count += num
        return .toSlice()[.count - num to].buffer
    }

    // Appends `num` uninitialized elements and returns them.
    //
    // `T` is a number, or a struct or an array of numbers, so that any bytes are a valid value until the caller writes the elements.
    // A later change of the array can move them. Use [[Core.Array.emplaceInitAddress]] for other types.
    mtd emplaceSlice(num: u64)->[..] T
        where Slice.isRecordValue(T)
        where result from .buffer
        where ends .buffer
    {
        let first = .count
        .grow(first + num)
        .count += num
        return .toSlice()[first until]
    }

    // Appends `num` default-initialized elements and returns the address of the first one.
    mtd emplaceInitAddress(num: u32 = 1)->[*] T
        where ends .buffer
        where drops T
    {
        if not num
        {
            return .storage()
        }

        .grow(.count + num)
        .count += num
        let added = .toSlice()[.count - num to].buffer
        Swag.init(added, num)
        return added
    }

    // Appends `num` elements, each one made by `make` from its index in the array.
    //
    // The room is made once, before the first call.
    #[Swag.Inline]
    mtd addEach(num: u64, make: func||(u64)->T)
        where ends .buffer
        where drops T
    {
        .grow(.count + num)
        for num
        {
            .add(make(.count))
        }
    }

    // Inserts `value` at `index`, shifting the following elements to the right.
    //
    // The value is copied; pass it with `#move` to move it instead. Use [[Core.Array.insertBorrowedAt]]
    // to borrow an element of this array.
    mtd insertAt(index: u64, value: #fwd T)
        where .buffer keeps value
        where ends .buffer
        where drops T
    {
        Debug.safetyBoundCheck(index <= .count, "index out of range")
        if index == .count
        {
            return .add(#fwd value)
        }

        // Growing and shifting both rewrite the storage `value` may live in, so take it out first.
        var staged: T = #fwd value
        .openGap(index, 1)[0] = #relocate staged
    }

    // Inserts a copy of a borrowed value, which may be an element of this array.
    //
    // The source is saved before growth or shifting invalidates it. The pointer is not retained.
    mtd insertBorrowedAt(index: u64, value: *const T)
        where Reflection.canCopy(T)
        where .buffer keeps value
        where ends .buffer
    {
        Debug.safetyBoundCheck(index <= .count, "index out of range")
        if index == .count
        {
            return .addBorrowed(value)
        }

        var staged = deref value
        .openGap(index, 1)[0] = #relocate staged
    }

    // Shifts the elements from `index` to the right and returns the `num` slots opened before them.
    private mtd openGap(index, num: u64)->[..] T
        where result from .buffer
        where ends .buffer
    {
        let oldCount = .count
        .grow(oldCount + num)
        initSlots(.slots()[oldCount until oldCount + num])
        .count += num
        let values = .toSlice()

        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            for from in reversed(oldCount - index)
            {
                values[index + num + from] = #relocate values[index + from]
            }
        }
        else
        {
            moveBytes(values, index + num, index, oldCount - index)
        }

        return values[index until index + num]
    }

    // Moves the bytes of `num` elements of `values` from the index `from` to the index `to`. The values follow their bytes.
    private func moveBytes(values: [..] T, target, source, num: u64)
    {
        let into = values[target until target + num]
        let from = values[source until source + num]
        #[Swag.Trusted("The two parts have the same count, and a value of 'T' has nothing to do when it moves")]
        {
            Memory.copyOverlapping(into.buffer, from.buffer, #sizeof(T) * num)
        }
    }

    // Returns whether `values` borrows from this array, whose storage any insertion can rewrite.
    private mtd const holds(values: maybe [..] const T)->bool
    {
        if not .buffer or not values.count
        {
            return false
        }

        let address = cast(u64, values!.buffer)
        let start   = cast(u64, .buffer)
        return address >= start and address < start + .count * #sizeof(T)
    }

    // Inserts copies of the elements of `values` at `index`, shifting the following elements to the right.
    //
    // `values` can borrow from this array.
    mtd insertAt(index: u64, values: [..] const T)
        where Reflection.canCopy(T)
        where .buffer keeps values
        where ends .buffer
    {
        let sourceCount = values.count
        if not sourceCount
        {
            return
        }

        if .holds(values)
        {
            var copy: Array!{T}
            copy.add(values)
            return .insertAt(index, copy.toSlice())
        }

        Debug.safetyBoundCheck(index <= .count, "index out of range")
        copyElements(.openGap(index, sourceCount), values)
    }

    // Moves the elements of `values` to `index`, shifting the following elements to the right.
    mtd emplaceAt(index: u64, values: [..] T)
        where Reflection.canCopy(T)
        where .buffer keeps values
        where ends .buffer
        where ends values
    {
        let sourceCount = values.count
        if not sourceCount
        {
            return
        }

        if .holds(values)
        {
            var copy: Array!{T}
            copy.add(values)
            return .emplaceAt(index, copy.toSlice())
        }

        Debug.safetyBoundCheck(index <= .count, "index out of range")
        let destination = .openGap(index, sourceCount)

        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            for idx in sourceCount
            {
                destination[idx] = #nodrop #move values[idx]
            }
        }
        else
        {
            #[Swag.Trusted("The gap has this count of places, and a value of 'T' has nothing to do when it moves")]
            {
                Memory.copy(destination.buffer, values.buffer, #sizeof(T) * sourceCount)
            }

            // A bitwise move leaves the source holding the same resources: reset it so that its
            // own drop releases nothing.
            #static if Reflection.hasDrop(T)
            {
                Swag.init(values.buffer, sourceCount)
            }
        }
    }

    // Appends copies of the elements of `values` to the end of the array.
    //
    // `values` can be null or borrow from this array.
    mtd add(values: maybe [..] const T)
        where Reflection.canCopy(T)
        where .buffer keeps values
        where ends .buffer
        where drops T
    {
        let sourceCount = values.count
        if not sourceCount
        {
            return
        }

        if .holds(values)
        {
            var copy: Array!{T}
            copy.add(values)
            return .add(copy.toSlice())
        }

        let oldCount = .count
        .grow(oldCount + sourceCount)
        copyElements(.slots()[oldCount until oldCount + sourceCount], unwrap values)
        .count += sourceCount
    }

    // Appends the integer `value` to a byte array in little-endian byte order.
    #[Swag.Inline]
    mtd addLittleEndian!{V}(value: V)
        where T == u8
        where ends .buffer
    {
        Math.writeLittleEndian!{V}(.emplaceAddress(#sizeof(V)), value)
    }

    // Appends the integer `value` to a byte array in big-endian byte order.
    #[Swag.Inline]
    mtd addBigEndian!{V}(value: V)
        where T == u8
    {
        Math.writeBigEndian!{V}(.emplaceAddress(#sizeof(V)), value)
    }

    // Swaps the elements at `idx0` and `idx1`.
    mtd swap(idx0, idx1: u64)
        where drops T
    {
        if idx0 == idx1
        {
            return
        }

        Debug.safetyBoundCheck(idx0 < .count, "index out of range")
        Debug.safetyBoundCheck(idx1 < .count, "index out of range")
        swap(ref .toSlice()[idx0], ref .toSlice()[idx1])
    }

    // Removes `num` elements starting at `index`, shifting the following elements to the left.
    //
    // The order of the remaining elements is preserved.
    #[Inline]
    mtd remove(index, num: u64)
        where ends .buffer
    {
        .removeAtOrdered(index, num)
    }

    // Removes the first element equal to `value` by moving the last element into its place.
    //
    // The order of the remaining elements is not preserved. Does nothing when `value` is absent.
    mtd remove!{V}(value: V)
        where ends .buffer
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
        where ends .buffer
        where drops T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        let values = .toSlice()
        .count -= 1
        Swag.drop(ref values[index])
        if index != .count
        {
            values[index] = #relocate values[.count]
        }
    }

    // Removes `numValues` elements starting at `index`, shifting the following elements to the left.
    //
    // This is slower than [[Core.Array.removeAt]], but preserves the order of the remaining elements.
    mtd removeAtOrdered(index: u64, numValues: u64 = 1)
        where ends .buffer
        where drops T
    {
        if not numValues
        {
            return
        }

        Debug.safetyBoundCheck(isRangeInBounds(.count, index, numValues), "index out of range")
        let values = .toSlice()
        .count -= numValues

        #static if Reflection.hasDrop(T)
        {
            Swag.drop(values[index until index + numValues].buffer, numValues)
        }

        if index >= .count
        {
            return
        }

        #static if Reflection.hasPostMove(T) or Reflection.hasDynamicStorage(T)
        {
            for idx in index until .count
            {
                values[idx] = #relocate values[idx + numValues]
            }
        }
        else
        {
            moveBytes(values, index, index + numValues, .count - index)
        }
    }

    // Removes the first element equal to `value`, preserving the order of the remaining elements.
    //
    // Does nothing when `value` is absent.
    mtd removeOrdered!{V}(value: V)
        where ends .buffer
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
        where drops T
    {
        Slice.sort(.toSlice())
    }

    // Sorts the elements in descending order.
    //
    // The sort is not stable.
    mtd sortReverse()
        where Reflection.canCompare(T)
        where drops T
    {
        Slice.sort(.toSlice(), descending: true)
    }

    // Sorts the elements in the order defined by `compare`.
    //
    // `compare` returns a negative value when its first argument must come first. The sort is not stable.
    mtd sort(compare: func||(T, T)->s32)
        where drops T
    {
        Slice.sort(.toSlice(), compare)
    }

    // Returns a copy of the first element.
    //
    // Asserts if the array is empty.
    mtd const front()->T
    {
        Swag.assert(.count > 0, "array is empty")
        let result: #returntype = .toSlice()[0]
        return result
    }

    // Returns the address of the first element.
    //
    // Asserts if the array is empty.
    mtd frontPtr()->*T
    {
        Swag.assert(.count > 0, "array is empty")
        return ref .toSlice()[0]
    }

    // Borrows the first element for reading without copying it.
    //
    // Asserts if the array is empty. Growth can invalidate the pointer. Inserting, removing, or
    // reordering elements can change which element occupies the first slot.
    mtd const frontPtr()->*const T
    {
        Swag.assert(.count > 0, "array is empty")
        return .opIndexPtr(0)
    }

    // Returns a copy of the last element.
    //
    // Asserts if the array is empty.
    mtd const back()->T
    {
        Swag.assert(.count > 0, "array is empty")
        let result: #returntype = .toSlice()[.count - 1]
        return result
    }

    // Returns the address of the last element.
    //
    // Asserts if the array is empty.
    mtd backPtr()->*T
    {
        Swag.assert(.count > 0, "array is empty")
        return ref .toSlice()[.count - 1]
    }

    // Borrows the last element for reading without copying it.
    //
    // Asserts if the array is empty. Growth can invalidate the pointer. Inserting, removing, or
    // reordering elements can change which element occupies the last slot.
    mtd const backPtr()->*const T
    {
        Swag.assert(.count > 0, "array is empty")
        return .opIndexPtr(.count - 1)
    }

    // Removes the last element and returns it.
    //
    // Asserts if the array is empty.
    mtd popBack()->T
        where result from nothing
        where ends .buffer
    {
        Swag.assert(.count > 0, "array is empty")
        var result: #returntype
        result = #relocate .toSlice()[.count - 1]
        .count -= 1
        return result
    }

    // Drops and removes the last element.
    //
    // Asserts if the array is empty.
    mtd removeBack()
        where ends .buffer
        where drops T
    {
        Swag.assert(.count > 0, "array is empty")
        let last = ref .toSlice()[.count - 1]
        .count -= 1
        Swag.drop(last)
    }
}

impl StrConv.IConvert for Array
{
    mtd const impl convert(buf: *ConcatBuffer, convFmt: StrConv.ConvertFormat, strFormat: maybe string)
        where ends buf.firstBucket
    {
        buf.addBytes("[")
        for ref value, i in .toSlice()
        {
            if i
            {
                buf.addBytes(", ")
            }

            StrConv.convert!{T}(buf, deref value, convFmt, strFormat)
        }

        buf.addBytes("]")
    }
}
