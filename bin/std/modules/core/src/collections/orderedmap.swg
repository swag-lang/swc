#global export

using Swag

// Stores one key-value pair in an [[OrderedMap]].
struct OrderedMapEntry!{K, V}
{
    public
    {
        readonly key: K     // The key that determines the entry's position.
        value:        V     // The value associated with the key.
    }
}

// Maps unique keys to values while keeping entries in ascending key order.
//
// Lookup and range boundaries use binary search. Insertion and removal can move entries and
// therefore invalidate every pointer, slice, and iterator borrowed from the map.
// Call [[OrderedMap.initialize]] before the first operation to select the ordering explicitly.
struct OrderedMap!{K, V}
{
    private
    {
        entries:    Array!{OrderedMapEntry!{K, V}}
        comparator: maybe *void
    }

    public readonly count: u64     // The number of key-value pairs in the map.
}

// Iterates a mutable ordered map from its greatest key to its least key, exposing keys only through const access.
#[Swag.Opaque]
struct ReversedOrderedMap!{K, V}
{
    source: *OrderedMap!{K, V}
}

impl ReversedOrderedMap
{
    // Iterates entries from the greatest key to the least key.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key, value, index: u64))
    {
        scope(Up)
        for offset in .source.count
        {
            let entryIndex = .source.count - offset - 1
            let entry      = .source.entries.storage() + entryIndex
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = cast(*V, ref entry.value),
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = cast(*const V, ref entry.value),
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = entry.value,
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = entry.key,
                            value = cast(*const V, ref entry.value),
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = entry.key,
                            value = entry.value,
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
            }
        }
    }
}

// Iterates a const borrowed ordered map from its greatest key to its least key.
#[Swag.Opaque]
struct ConstReversedOrderedMap!{K, V}
{
    source: *const OrderedMap!{K, V}
}

impl ConstReversedOrderedMap
{
    // Iterates entries from the greatest key to the least key.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key, value, index: u64))
    {
        scope(Up)
        for offset in .source.count
        {
            let entryIndex = .source.count - offset - 1
            let entry      = .source.entries.storage() + entryIndex
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = cast(*const V, ref entry.value),
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = cast(*const V, ref entry.value),
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = entry.value,
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = entry.key,
                            value = cast(*const V, ref entry.value),
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = entry.key,
                            value = entry.value,
                            index = offset,
                            break = break to Up,
                            continue = break to Down)
                }
            }
        }
    }
}

impl OrderedMap
{
    // Creates an empty map that uses `comparator` to order keys.
    func create(comparator: func(*const K, *const K)->s32)->OrderedMap
    {
        var result: #returntype
        result.initialize(comparator)
        return result
    }

    // Selects the comparator used by subsequent operations.
    //
    // The map must be empty so that no key was positioned by another ordering.
    mtd initialize(comparator: func(*const K, *const K)->s32)
    {
        Swag.assert(comparator != null)
        Swag.assert(.isEmpty(), "ordered map is not empty")
        .comparator = cast(*void, comparator)
    }

    // Returns the number of entries in the map.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Returns whether the map contains no entries.
    #[Inline]
    mtd const isEmpty()->bool => .count == 0

    // Returns the number of entries that fit without allocating.
    #[Inline]
    mtd const capacity()->u64 => .entries.capacity

    // Reserves storage for at least `newCapacity` entries without changing the map.
    //
    // Requests at or below the current capacity, including zero, do nothing.
    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity()
        {
            return
        }

        .entries.reserve(newCapacity)
    }

    private mtd const compareKeys(left, right: K)->s32
    {
        if .comparator
        {
            return cast(func(*const K, *const K)->s32, unwrap .comparator)(ref left, ref right)
        }

        Swag.assert(false, "ordered map has not been initialized with a comparator")
        return 0
    }

    // Returns the first index whose key is not less than `key`.
    mtd const lowerBound(key: K)->u64
    {
        var first  = 0_u64
        var length = .count
        while length
        {
            let half = length / 2
            let mid  = first + half
            if .compareKeys(.entries[mid].key, key) < 0
            {
                first  = mid + 1
                length -= half + 1
            }
            else
            {
                length = half
            }
        }

        return first
    }

    // Returns the first index whose key is greater than `key`.
    mtd const upperBound(key: K)->u64
    {
        var first  = 0_u64
        var length = .count
        while length
        {
            let half = length / 2
            let mid  = first + half
            if .compareKeys(key, .entries[mid].key) >= 0
            {
                first  = mid + 1
                length -= half + 1
            }
            else
            {
                length = half
            }
        }

        return first
    }

    // Returns the sorted entries with keys in the half-open interval `[lower, upper)`.
    //
    // The returned slice borrows the map and is invalidated by any insertion or removal.
    mtd const range(lower, upper: K)->[..] const OrderedMapEntry!{K, V}
    {
        let first = .lowerBound(lower)
        let last  = .lowerBound(upper)
        if last <= first
        {
            return Swag.makeSlice(.entries.storage(), 0)
        }

        return Swag.makeSlice(.entries.storage() + first, last - first)
    }

    // Returns whether the map contains `key`.
    mtd const contains(key: K)->bool => .tryFind(key) != null

    // Returns the entry for `key`, or `null` when the key is absent.
    //
    // The returned pointer is invalidated by insertion or removal.
    mtd tryFind(key: K)->maybe *OrderedMapEntry
    {
        let index = .lowerBound(key)
        if index == .count or .compareKeys(.entries[index].key, key) != 0
        {
            return null
        }

        return .entries.storage() + index
    }

    // Returns the entry for `key`, or `null` when the key is absent.
    //
    // The returned pointer is invalidated by insertion or removal.
    mtd const tryFind(key: K)->maybe *const OrderedMapEntry
    {
        let index = .lowerBound(key)
        if index == .count or .compareKeys(.entries[index].key, key) != 0
        {
            return null
        }

        return .entries.storage() + index
    }

    // Returns the entry for `key` and asserts if the key is absent.
    mtd find(key: K)->*OrderedMapEntry
    {
        let result = .tryFind(key)
        Swag.assert(result != null, "key not found")
        return unwrap result
    }

    // Returns the entry for `key` and asserts if the key is absent.
    mtd const find(key: K)->*const OrderedMapEntry
    {
        let result = .tryFind(key)
        Swag.assert(result != null, "key not found")
        return unwrap result
    }

    // Returns the mutable address of the value for `key` and asserts if the key is absent.
    mtd opIndexPtr(key: K)->*V => ref .find(key).value

    // Returns the address of the value for `key` and asserts if the key is absent.
    mtd const opIndexPtr(key: K)->*const V => ref .find(key).value

    // Adds a key-value pair in sorted position, replacing the value of an existing key, and returns the entry.
    //
    // If the comparator considers `key` equal to an existing key, the entry's [[OrderedMapEntry.key]]
    // stays unchanged and only its [[OrderedMapEntry.value]] is replaced.
    //
    // The key and value are copied; pass either with `#move` to transfer it.
    #[Discardable]
    mtd add(key: #fwd K, value: #fwd V)->*OrderedMapEntry
    {
        let index = .lowerBound(key)
        if index < .count and .compareKeys(.entries[index].key, key) == 0
        {
            .entries[index].value = #fwd value
            return .entries.storage() + index
        }

        .entries.insertAt(index, OrderedMapEntry!{K, V}{key: #fwd key, value: #fwd value})
        .count += 1
        return .entries.storage() + index
    }

    // Assigns `value` to `key`, inserting the key when necessary.
    mtd opIndexSet(key: K, value: V)
    {
        discard .add(key, value)
    }

    // Removes `key` and returns whether an entry was present.
    mtd remove(key: K)->bool
    {
        let index = .lowerBound(key)
        if index == .count or .compareKeys(.entries[index].key, key) != 0
        {
            return false
        }

        .entries.removeAtOrdered(index)
        .count -= 1
        return true
    }

    // Removes all entries while retaining allocated capacity and the selected comparator.
    mtd clear()
    {
        .entries.clear()
        .count = 0
    }

    // Removes all entries and releases allocated storage.
    mtd free()
    {
        .entries.free()
        .count = 0
    }

    // Iterates entries from the least key to the greatest key.
    //
    // Visiting by address binds the key through a constant pointer and the value through a mutable pointer.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(key, value, index: u64))
    {
        scope(Up)
        for entryIndex in .count
        {
            let entry = ref .entries[entryIndex]
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = cast(*V, ref entry.value),
                            index = entryIndex,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = cast(*const V, ref entry.value),
                            index = entryIndex,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref entry.key),
                            value = entry.value,
                            index = entryIndex,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = entry.key,
                            value = cast(*const V, ref entry.value),
                            index = entryIndex,
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = entry.key,
                            value = entry.value,
                            index = entryIndex,
                            break = break to Up,
                            continue = break to Down)
                }
            }
        }
    }

    // Returns a zero-allocation view that traverses entries in descending key order.
    //
    // The view preserves whether this map is mutable or const.
    mtd reversed()->ReversedOrderedMap!{K, V} => {source: me}
    mtd const reversed()->ConstReversedOrderedMap!{K, V} => {source: me}
}
