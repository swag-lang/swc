#global export

using Swag

// A key-value pair stored in a [[Core.HashTable]].
struct HashTableEntry!{K, V}
{
    hash: u32

    public
    {
        readonly key: K     // The key.
        value:        V     // The value associated with the key.
    }
}

// An open-addressing hash table that maps unique keys to values.
//
// Lookups, insertions, and removals take expected constant time. The table grows by rehashing,
// which moves every entry and invalidates every entry and value pointer borrowed from it.
// Keys are compared with `==` after their hashes match, so equal keys must produce the same
// [[Core.Hash.hash32]]. Do not mutate data that affects hashing or equality while a key is stored.
struct HashTable!{K, V}
{
    // Special hash values to indicate the state of a slot in the table.
    const HASH_FREE    = 0_u32
    const HASH_DELETED = 1_u32
    const HASH_FIRST   = 2_u32

    internal allocator: maybe IAllocator

    // Sizes are reported, never set: the table grows itself when it needs to.

    public readonly
    {
        count:    u64     // The number of valid key-value pairs currently in the table.
        capacity: u64     // The total number of slots, always a power of two.
    }

    // Open-addressing state. The layout is an implementation choice: reaching into it from
    // outside would tie callers to the probing scheme and the load factor.

    private
    {
        table:         maybe [*] HashTableEntry     // Contiguous memory block for the slots.
        deleted:       u64     // The number of slots marked as deleted.
        growThreshold: u64     // Used slot count that triggers a resize, derived from 'capacity'.
    }
}

// Iterates a mutable hash table by descending storage slot, exposing keys only through const access.
#[Swag.Opaque]
struct ReversedHashTable!{K, V}
{
    source: *HashTable!{K, V}
}

impl ReversedHashTable
{
    // Visits borrowed key-value pairs in descending storage-slot order.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key, value))
    {
        let table  = .source.tablePtr()
        var remain = .source.count
        scope(Up)
        for offset in .source.capacity
        {
            let tableIndex = .source.capacity - offset - 1
            if table[tableIndex].hash < 2_u32
            {
                continue
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            remain -= 1
            if not remain
            {
                break
            }
        }
    }
}

// Iterates a const borrowed hash table by descending storage slot.
#[Swag.Opaque]
struct ConstReversedHashTable!{K, V}
{
    source: *const HashTable!{K, V}
}

impl ConstReversedHashTable
{
    // Visits borrowed key-value pairs in descending storage-slot order.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key, value))
    {
        let table  = .source.constTablePtr()
        var remain = .source.count
        scope(Up)
        for offset in .source.capacity
        {
            let tableIndex = .source.capacity - offset - 1
            if table[tableIndex].hash < 2_u32
            {
                continue
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            remain -= 1
            if not remain
            {
                break
            }
        }
    }
}

impl HashTable
{
    private func normalizeCapacity(newCapacity: u64)->u64
    {
        let target      = Math.max(newCapacity, 32_u64)
        let maxCapacity = Swag.U64.Max / #sizeof(HashTableEntry!{K, V})
        if target > maxCapacity
        {
            Swag.panic("HashTable capacity exceeds addressable memory", #curlocation)
        }

        var result = 32_u64
        while result < target
        {
            if result > maxCapacity / 2
            {
                Swag.panic("HashTable capacity exceeds addressable memory", #curlocation)
            }

            result *= 2
        }

        return result
    }

    #[Inline]
    private mtd const tablePtr()->[*] HashTableEntry => .table orelse cast([*] HashTableEntry!{K, V}, 1_u64)

    #[Inline]
    private mtd const constTablePtr()->[*] const HashTableEntry
    {
        let table = .table orelse cast([*] HashTableEntry!{K, V}, 1_u64)
        return cast([*] const HashTableEntry!{K, V}, table)
    }

    // Returns the number of key-value pairs in the table.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Returns whether the table contains no key-value pairs.
    #[Inline]
    mtd const isEmpty()->bool => .count == 0

    // Drops every entry and releases the slots.
    mtd opDrop()
    {
        .free()
    }

    // Replaces the content with copies of the pairs in `slice`.
    //
    // A later pair replaces the value of an earlier pair with the same key. Every pair is copied
    // in, so this only exists when both halves can be copied.
    mtd opSet(slice: [..] const { k: K, v: V })
        where Reflection.canCopy(#typeof(K)) and Reflection.canCopy(#typeof(V))
    {
        if not slice.count
        {
            .clear()
            return
        }

        var replacement: HashTable!{K, V}
        replacement.allocator = .allocator
        for v in slice
        {
            replacement.add(v.k, v.v)
        }

        Core.swap(me, ref replacement)
    }

    #static if Reflection.canCopy(K) and Reflection.canCopy(V)
    {
        // Gives a copied table its own slots holding copies of the entries.
        //
        // A key or a value that owns a release states no copy of its own, and nothing here can
        // duplicate what it owns: the table then states none either, and is handed over with '#move'.
        mtd opPostCopy()
        {
            if not .table
            {
                return
            }

            if not .allocator
            {
                .allocator = Swag.getContext().allocator
            }

            let storageBytes = .capacity * #sizeof(HashTableEntry!{K, V})
            let oldTable     = .tablePtr()
            let newTable     = cast([*] HashTableEntry!{K, V},
                                    Memory.alloc(storageBytes, .allocator, #alignof(HashTableEntry!{K, V})))
            #static if Reflection.hasDynamicStorage(HashTableEntry!{K, V})
            {
                Swag.init(newTable, .capacity)
            }
            else
            {
                Memory.clear(newTable, storageBytes)
            }

            #static if Reflection.hasPostCopy(K) or Reflection.hasPostCopy(V)
            {
                for i in .capacity
                {
                    let hashVal = oldTable[i].hash
                    if hashVal < HashTable.HASH_DELETED
                    {
                        continue
                    }

                    newTable[i].hash  = hashVal
                    newTable[i].key   = #nodrop oldTable[i].key
                    newTable[i].value = #nodrop oldTable[i].value
                }
            }
            else
            {
                Memory.copy(newTable, oldTable, storageBytes)
            }

            .table = newTable
        }
    }

    // Returns the address of the value mapped to `key` and asserts if the key is absent.
    mtd const opIndexPtr(key: K)->*const V => ref .find(key).value

    // Returns the mutable address of the value mapped to `key` and asserts if the key is absent.
    //
    // See [[Core.HashTable.opIndexSet]] for insertion or update.
    mtd opIndexPtr(key: K)->*V => ref .find(key).value

    // Maps `key` to a copy of `val`, replacing the value of an existing key.
    //
    // The key and value are copied, so this only exists when both can be copied.
    mtd opIndexSet(key: K, val: V)
        where Reflection.canCopy(#typeof(K)) and Reflection.canCopy(#typeof(V))
    {
        .add(key, val)
    }

    // Visits every entry in storage-slot order, binding `key` and `value`.
    //
    // The order is unspecified and changes when the table grows. Visiting by address binds the
    // key through a constant pointer and the value through a mutable pointer.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(key, value))
    {
        if not .count
        {
            return
        }

        let table  = .tablePtr()
        var remain = .count
        scope(Up)
        for tableIndex in .capacity
        {
            if table[tableIndex].hash < HashTable.HASH_FIRST
            {
                continue
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            remain -= 1
            if not remain
            {
                break
            }
        }
    }

    // Visits entries in storage-slot order through const borrows.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key, value))
    {
        if not .count
        {
            return
        }

        let table  = .constTablePtr()
        var remain = .count
        scope(Up)
        for tableIndex in .capacity
        {
            if table[tableIndex].hash < HashTable.HASH_FIRST
            {
                continue
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K) and Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(K)
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
                else if Reflection.isStruct(V)
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = cast(*const V, ref table[tableIndex].value),
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = table[tableIndex].key,
                            value = table[tableIndex].value,
                            break = break to Up,
                            continue = break to Down)
                }
            }

            remain -= 1
            if not remain
            {
                break
            }
        }
    }

    // Returns a zero-allocation view that scans occupied slots in reverse order.
    //
    // The view preserves whether this table is mutable or const.
    mtd reversed()->ReversedHashTable!{K, V} => {source: me}
    mtd const reversed()->ConstReversedHashTable!{K, V} => {source: me}

    // Returns the hash of `key`, lifted above the reserved free and deleted slot markers.
    //
    // Only the two reserved values are lifted, never a whole bit: forcing a bit on
    // would make every starting probe index share it, so half of the slots could
    // only ever be reached by probing.
    #[Inline]
    private func hashKey(key: K)->u32
    {
        #static if Reflection.isInteger(K)
        {
            let hashVal = Hash.hashInteger32(key)
        }
        else
        {
            let hashVal = Hash.hash32(key)
        }

        return hashVal < HashTable.HASH_FIRST ? HashTable.HASH_FIRST : hashVal
    }

    // Drops every entry, releases the slots, and leaves the table empty.
    mtd free()
    {
        if not .table
        {
            return
        }

        let table = .tablePtr()

        // Deleted slots still hold their key and value until they are reused.
        #static if Reflection.hasDrop(#typeof(K)) or Reflection.hasDrop(#typeof(V))
        {
            for i in .capacity where table[i].hash >= HashTable.HASH_DELETED
            {
                Swag.drop(ref table[i].key)
                Swag.drop(ref table[i].value)
            }
        }

        Memory.free(table, .capacity * #sizeof(HashTableEntry!{K, V}), .allocator)
        .table = null
        .count, .capacity, .deleted, .growThreshold = 0
    }

    // Returns whether the next insertion grows, and so rehashes, the table.
    //
    // Every insertion path asks, so it is a single compare against a threshold computed once per
    // resize. An empty table has a zero threshold and always grows.
    #[Inline]
    private mtd const growsOnInsert()->bool => .count + .deleted >= .growThreshold

    // Doubles the capacity when the used slots, deleted ones included, reach half of it.
    #[Inline]
    private mtd grow()
    {
        if .growsOnInsert()
        {
            .reserve(.capacity * 2)
        }
    }

    // Grows the table to at least `newCapacity` slots, rehashing every entry.
    //
    // The slot count is rounded up to a power of two of at least 32. Requests at or below the
    // current capacity do nothing. A request that cannot fit in an addressable allocation panics.
    mtd reserve(newCapacity: u64)
    {
        let reqCapacity = normalizeCapacity(newCapacity)
        if reqCapacity <= .capacity
        {
            return
        }

        let oldTable         = .table
        let newCapacityBytes = reqCapacity * #sizeof(HashTableEntry!{K, V})

        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }

        .table = cast([*] HashTableEntry!{K, V},
                      Memory.alloc(newCapacityBytes, .allocator, #alignof(HashTableEntry!{K, V})))
        .count, .deleted = 0
        let table = .tablePtr()

        // Every slot starts free, which is a zero hash.
        #static if Reflection.hasDynamicStorage(HashTableEntry!{K, V})
        {
            Swag.init(table, reqCapacity)
        }
        else
        {
            Memory.clear(table, newCapacityBytes)
        }

        // Relocate the live entries into the new slots and drop the deleted ones.
        let oldCapacity = .capacity
        .capacity      = reqCapacity
        .growThreshold = reqCapacity / 2
        let oldTablePtr = oldTable orelse cast([*] HashTableEntry!{K, V}, 1_u64)
        for i in oldCapacity
        {
            let h = oldTablePtr[i].hash
            if h >= HashTable.HASH_FIRST
            {
                .emplaceInternal(h, ref oldTablePtr[i].key, ref oldTablePtr[i].value)
            }
            else if h == HashTable.HASH_DELETED
            {
                Swag.drop(ref oldTablePtr[i].key)
                Swag.drop(ref oldTablePtr[i].value)
            }
        }

        Memory.free(oldTable, oldCapacity * #sizeof(HashTableEntry!{K, V}), .allocator)
    }

    // Returns the slot of `key`, or the slot where it would be inserted, probing linearly from `idx`.
    //
    // A deleted slot met on the way is reused when the key is absent.
    //
    // Both loops test the cached hash first: an occupied slot that does not match is by far
    // the most frequent outcome, and it must cost a single compare. A table that has never
    // seen a removal takes the shorter loop, which has no deleted slot to remember.
    private mtd getNewIndex(key: K, idx: u64, hashVal: u64)->u64
    {
        let mask  = .capacity - 1
        var index = idx
        let table = .tablePtr()

        if not .deleted
        {
            for
            {
                let entryHash = table[index].hash
                if entryHash == hashVal
                {
                    if table[index].key == key
                    {
                        return index
                    }
                }
                else if entryHash == HashTable.HASH_FREE
                {
                    return index
                }

                index = (index + 1) & mask
            }
        }

        var firstDeleted = Swag.U64.Max
        for
        {
            let entryHash = table[index].hash
            if entryHash == hashVal
            {
                if table[index].key == key
                {
                    return index
                }
            }
            else if entryHash < HashTable.HASH_FIRST
            {
                if entryHash == HashTable.HASH_FREE
                {
                    return firstDeleted != Swag.U64.Max ? firstDeleted : index
                }

                if firstDeleted == Swag.U64.Max
                {
                    firstDeleted = index
                }
            }

            index = (index + 1) & mask
        }
    }

    // Maps `key` to `value` and returns the entry.
    //
    // The key is always copied; the value is copied unless passed with `#move`. When `key` is
    // already present, its value is replaced only if `updateValue` is true.
    // Use [[Core.HashTable.addBorrowed]] when either input is borrowed from this table.
    #[Discardable]
    mtd add(key: K, value: #fwd V, updateValue = true)->*HashTableEntry
        where Reflection.canCopy(#typeof(K))
    {
        if not .table
        {
            .grow()
            return .add(key, #fwd value, updateValue)
        }

        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & (.capacity - 1)

        index = .getNewIndex(key, index, hashVal)
        scope
        {
            let table = .tablePtr()
            if table[index].hash >= HashTable.HASH_FIRST
            {
                if updateValue
                {
                    table[index].value = #fwd value
                }

                return table + index
            }
        }

        // Growing rehashes the table a struct `key` or `value` may live in, so take them out first.
        // Any other key or value arrives by value and cannot alias the table.
        if .growsOnInsert()
        {
            #static if Reflection.isStruct(K) or Reflection.isStruct(V)
            {
                let stagedKey = key
                #static if Reflection.isStruct(V)
                {
                    var stagedValue: V = #fwd value
                    .grow()
                    return .add(stagedKey, #move stagedValue, updateValue)
                }
                else
                {
                    .grow()
                    return .add(stagedKey, #fwd value, updateValue)
                }
            }
            else
            {
                .grow()
                return .add(key, #fwd value, updateValue)
            }
        }

        let table = .tablePtr()
        if table[index].hash == HashTable.HASH_FREE
        {
            table[index].key   = #nodrop key
            table[index].value = #nodrop #fwd value
        }
        else
        {
            if table[index].hash == HashTable.HASH_DELETED
            {
                .deleted -= 1
            }

            table[index].key   = key
            table[index].value = #fwd value
        }

        table[index].hash = hashVal
        .count += 1
        return table + index
    }

    // Maps a borrowed key to a copy of a borrowed value and returns the entry.
    //
    // Both inputs may point into this table. They are saved before growth invalidates them;
    // neither pointer is retained. Updating an entry from its own value leaves it unchanged.
    #[Discardable]
    mtd addBorrowed(key: *const K, value: *const V, updateValue = true)->*HashTableEntry
        where Reflection.canCopy(K) and Reflection.canCopy(V)
    {
        if .table
        {
            let existing = .tryFind(deref key)
            if existing
            {
                if updateValue and ref existing.value != value
                {
                    existing.value = deref value
                }

                return existing
            }
        }

        if .growsOnInsert()
        {
            let stagedKey   = deref key
            var stagedValue = deref value
            .grow()
            #static if Reflection.isStruct(V)
            {
                return .add(stagedKey, #move stagedValue, updateValue)
            }
            else
            {
                return .add(stagedKey, stagedValue, updateValue)
            }
        }

        return .add(deref key, deref value, updateValue)
    }

    // Relocates `key` and `value` into the table under a precomputed hash.
    //
    // Rehashing relocates every entry rather than copying it, so a value that owns a release
    // travels here untouched. The key is still compared by value through getNewIndex.
    #[Discardable]
    private mtd emplaceInternal(hashVal: u32, key: *K, value: *V)->*HashTableEntry
        where Reflection.canCopy(#typeof(K))
    {
        .grow()

        var index = cast(u64, hashVal) & (.capacity - 1)
        let table = .tablePtr()

        index = .getNewIndex(deref key, index, hashVal)
        if table[index].hash >= HashTable.HASH_FIRST
        {
            Swag.drop(ref table[index].value)
            table[index].value = #relocate deref value
            return table + index
        }

        if table[index].hash == HashTable.HASH_FREE
        {
            table[index].key   = #relocate deref key
            table[index].value = #relocate deref value
        }
        else
        {
            if table[index].hash == HashTable.HASH_DELETED
            {
                .deleted -= 1
            }

            Swag.drop(ref table[index].key)
            Swag.drop(ref table[index].value)
            table[index].key   = #relocate deref key
            table[index].value = #relocate deref value
        }

        table[index].hash = hashVal
        .count += 1
        return table + index
    }

    // Removes the entry for `key`; does nothing when the key is absent.
    //
    // The slot is only marked as deleted: its key and value are dropped when the slot is reused,
    // when the table grows, or when it is cleared or freed.
    mtd remove(key: K)
    {
        let table = .table
        if not table
        {
            return
        }

        let mask    = .capacity - 1
        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & mask

        while table[index].hash
        {
            if table[index].hash == hashVal and table[index].key == key
            {
                table[index].hash = HashTable.HASH_DELETED
                .count   -= 1
                .deleted += 1
                return
            }

            index = (index + 1) & mask
        }
    }

    // Returns whether the table contains `key`.
    mtd const contains(key: K)->bool
    {
        let table = .table
        if not table
        {
            return false
        }

        let mask    = .capacity - 1
        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & mask

        while table[index].hash
        {
            if table[index].hash == hashVal and table[index].key == key
            {
                return true
            }

            index = (index + 1) & mask
        }

        return false
    }

    // Returns the entry for `key`, or null when the key is absent.
    mtd tryFind(key: K)->maybe *HashTableEntry
    {
        // Read the slots and the capacity before hashing, which would otherwise make both reload
        // after the call.
        let table = .table
        if not table
        {
            return null
        }

        let mask    = .capacity - 1
        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & mask

        // Read each slot hash once, and test the match before the end of chain: a lookup walks
        // occupied slots, so that is the compare worth putting first.
        for
        {
            let entryHash = table[index].hash
            if entryHash == hashVal
            {
                if table[index].key == key
                {
                    return table + index
                }
            }
            else if entryHash == HashTable.HASH_FREE
            {
                return null
            }

            index = (index + 1) & mask
        }
    }

    // Returns the entry for `key`, or null when the key is absent.
    mtd const tryFind(key: K)->maybe *const HashTableEntry
    {
        let table = .table
        if not table
        {
            return null
        }

        let mask    = .capacity - 1
        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & mask

        while table[index].hash
        {
            if table[index].hash == hashVal and table[index].key == key
            {
                return table + index
            }

            index = (index + 1) & mask
        }

        return null
    }

    // Returns the entry for `key` and asserts if the key is absent.
    //
    // Use [[Core.HashTable.tryFind]] when the key can be absent.
    mtd find(key: K)->*HashTableEntry
    {
        let result = .tryFind(key)
        Swag.assert(result != null, "key not found")
        return unwrap result
    }

    // Returns the entry for `key` and asserts if the key is absent.
    //
    // Use [[Core.HashTable.tryFind]] when the key can be absent.
    mtd const find(key: K)->*const HashTableEntry
    {
        let result = .tryFind(key)
        Swag.assert(result != null, "key not found")
        return unwrap result
    }

    // Returns a copy of the value mapped to `key`, or `defaultValue` when the key is absent.
    mtd const getOrDefault(key: K, defaultValue: V)->V
    {
        let it = .tryFind(key)
        if not it
        {
            return defaultValue
        }

        return it.value
    }

    // Returns the entry for `key`, adding one with a default-initialized value when the key is absent.
    //
    // The key is hashed and probed once, whether it is found or inserted, instead of
    // paying a full lookup and then a full insert on every miss. Use [[Core.HashTable.findOrAddBorrowed]]
    // when the key is borrowed from this table.
    mtd findOrAdd(key: K)->*HashTableEntry
        where Reflection.canCopy(#typeof(K))
    {
        if not .table
        {
            .grow()
        }

        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & (.capacity - 1)

        index = .getNewIndex(key, index, hashVal)
        scope
        {
            let table = .tablePtr()
            if table[index].hash >= HashTable.HASH_FIRST
            {
                return table + index
            }
        }

        // Growing rehashes the table a struct `key` may live in, so take it out first.
        if .growsOnInsert()
        {
            #static if Reflection.isStruct(K)
            {
                let stagedKey = key
                .grow()
                return .findOrAdd(stagedKey)
            }
            else
            {
                .grow()
                return .findOrAdd(key)
            }
        }

        let table = .tablePtr()
        var val: V
        if table[index].hash == HashTable.HASH_FREE
        {
            table[index].key   = #nodrop key
            table[index].value = #nodrop val
        }
        else
        {
            .deleted           -= 1
            table[index].key   = key
            table[index].value = val
        }

        table[index].hash = hashVal
        .count += 1
        return table + index
    }

    // Finds or inserts a borrowed key, which may point into this table.
    //
    // The key is saved before growth invalidates it. The pointer is not retained.
    mtd findOrAddBorrowed(key: *const K)->*HashTableEntry
        where Reflection.canCopy(K)
    {
        return .findOrAdd(deref key)
    }

    // Drops every entry and leaves the table empty, keeping its slots for reuse.
    mtd clear()
    {
        // Free every slot, dropping what live and deleted slots still hold.
        if .count or .deleted
        {
            let table = .tablePtr()
            for i in .capacity
            {
                let hashVal = table[i].hash

                if hashVal >= HashTable.HASH_DELETED
                {
                    Swag.drop(ref table[i].key)
                    Swag.drop(ref table[i].value)
                }

                if hashVal == HashTable.HASH_DELETED
                {
                    .deleted -= 1
                }
                else if hashVal >= HashTable.HASH_FIRST
                {
                    .count -= 1
                }

                table[i].hash = HashTable.HASH_FREE

                // The remaining slots are already free once no live or deleted slot is left.
                if not .count and not .deleted
                {
                    break
                }
            }
        }
    }
}

impl StrConv.IConvert for HashTable
{
    mtd const impl convert(buf: *ConcatBuffer, convFmt: StrConv.ConvertFormat, strFormat: maybe string)
    {
        buf.addBytes("[")
        var first = true
        for k, v in me
        {
            if not first
            {
                buf.addBytes(", ")
            }

            first = false

            buf.addBytes("key = ")
            StrConv.convert!{K}(buf, k, convFmt, strFormat)
            buf.addBytes(" value = ")
            StrConv.convert!{V}(buf, v, convFmt, strFormat)
        }

        buf.addBytes("]")
    }
}
