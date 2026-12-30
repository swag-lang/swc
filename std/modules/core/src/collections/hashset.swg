#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// A key stored in a [[Core.HashSet]].
struct HashSetEntry!{K}
{
    hash: u32

    public
    {
        readonly key: K     // The key itself.
    }
}

// An open-addressing hash set of unique keys.
//
// Lookups, insertions, and removals take expected constant time. Insertion can rehash the set to
// reclaim deleted slots or to grow it. Rehashing moves every key and invalidates every entry
// pointer borrowed from the set.
// Keys are compared with `==` after their hashes match, so equal keys must produce the same
// [[Core.Hash.hash32]]. Do not mutate data that affects hashing or equality while a key is stored.
struct HashSet!{K}
{
    // Special hash values to indicate the state of a slot in the table.
    const HASH_FREE    = 0_u32
    const HASH_DELETED = 1_u32
    const HASH_FIRST   = 2_u32

    internal allocator: maybe IAllocator

    // Sizes are reported, never set: the set grows itself when it needs to.

    public readonly
    {
        count:    u64     // The number of valid elements currently in the set.
        capacity: u64     // The total number of slots in the hash table.
    }

    // Open-addressing state. The layout is an implementation choice: reaching into it from
    // outside would tie callers to the probing scheme and the load factor.

    private
    {
        #[Swag.Owns]
        table:   maybe [*] HashSetEntry     // Contiguous memory block for the slots.
        deleted: u64     // The number of slots marked as deleted.
    }
}

// Iterates a borrowed hash set by descending storage slot, exposing keys only through const access.
#[Swag.Opaque]
struct ReversedHashSet!{K}
{
    #[Swag.View]
    source: *const HashSet!{K}
}

impl ReversedHashSet
{
    // Visits borrowed set elements in descending storage-slot order.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key))
    {
        let table  = .source.slots()
        var remain = .source.count
        scope(Up)
        for offset in .source.capacity
        {
            let tableIndex = .source.capacity - offset - 1
            if table[tableIndex].hash < HashSet!{K}.HASH_FIRST
            {
                continue
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = visitedValue(ref table[tableIndex].key),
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

impl HashSet
{
    private func normalizeCapacity(newCapacity: u64)->u64
    {
        let target      = Math.max(newCapacity, 32_u64)
        let maxCapacity = Swag.U64.Max / #sizeof(HashSetEntry!{K})
        if target > maxCapacity
        {
            Swag.panic("HashSet capacity exceeds addressable memory", #curlocation)
        }

        var result = 32_u64
        while result < target
        {
            if result > maxCapacity / 2
            {
                Swag.panic("HashSet capacity exceeds addressable memory", #curlocation)
            }

            result *= 2
        }

        return result
    }

    // Returns every slot, free and deleted ones included.
    #[Inline]
    private mtd slots()->[..] HashSetEntry
        where result from .table
        where never writes
    {
        #[Swag.Trusted("Only this type writes the two fields: 'reserve', 'free' and the copy set them together")]
        {
            return Swag.makeSlice(.table, .capacity)
        }
    }

    #[Inline]
    private mtd const slots()->[..] const HashSetEntry
        where result from .table
        where never writes
    {
        #[Swag.Trusted("Only this type writes the two fields: 'reserve', 'free' and the copy set them together")]
        {
            return Swag.makeSlice(cast(maybe [*] const HashSetEntry!{K}, .table), .capacity)
        }
    }

    // Returns a new block of `count` free slots.
    private func newSlots(count: u64, allocator: maybe IAllocator)->[..] HashSetEntry
        where result from nothing
    {
        let size  = count * #sizeof(HashSetEntry!{K})
        let block = Memory.alloc(size, allocator, #alignof(HashSetEntry!{K}))

        // Every slot starts free, which is a zero hash.
        #[Swag.Trusted("The block has the size of these slots, and each one gets its value here")]
        {
            #static if Reflection.hasDynamicStorage(HashSetEntry!{K})
            {
                Swag.init(cast([*] HashSetEntry!{K}, block), count)
            }
            else
            {
                Memory.clear(block, size)
            }

            return Swag.makeSlice(cast([*] HashSetEntry!{K}, block), count)
        }
    }

    // Drops every key and releases the slots, whose address stays in the set.
    private mtd releaseSlots()
        where ends .table
        where drops K
        where never writes
    {
        // Deleted slots still hold their key until they are reused.
        #static if Reflection.hasDrop(#typeof(K))
        {
            for ref slot in .slots()
            {
                if slot.hash >= HashSet.HASH_DELETED
                {
                    #[Swag.Trusted("The state of the slot says that it has a key, and its table is released before anybody reads it again")]
                    {
                        Swag.drop(ref slot.key)
                    }
                }
            }
        }

        Memory.free(.table, .capacity * #sizeof(HashSetEntry!{K}), .allocator)
    }

    // Returns the number of elements in the set.
    #[Inline]
    mtd const opCount()->u64 => .count

    // Returns whether the set contains no elements.
    #[Inline]
    mtd const isEmpty()->bool => .count == 0

    // Returns whether both sets hold the same keys, whatever their order.
    mtd const opEquals(other: HashSet)->bool
    {
        if .count != other.count
        {
            return false
        }

        for ref key in me where not other.contains(deref key)
        {
            return false
        }

        return true
    }

    // Drops every key and releases the slots.
    mtd opDrop()
        where ends .table
        where drops K
        where never writes
    {
        if .table
        {
            .releaseSlots()
        }
    }

    // Replaces the content with copies of the keys in `slice`, ignoring duplicates.
    mtd opSet(slice: [..] const K)
        when Reflection.canCopy(K)
        where me keeps slice
        where ends .table
        where drops K
    {
        if not slice.count
        {
            .clear()
            return
        }

        var replacement: HashSet!{K}
        replacement.allocator = .allocator
        for v in slice
        {
            replacement.add(v)
        }

        Core.swap(me, ref replacement)
    }

    #static if Reflection.canCopy(K)
    {
        // Gives a copied set its own slots holding copies of the keys.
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

            let oldTable = .slots()
            let newTable = newSlots(.capacity, .allocator)
            #static if Reflection.hasPostCopy(K)
            {
                for ref slot, i in oldTable
                {
                    if slot.hash < HashSet.HASH_DELETED
                    {
                        continue
                    }

                    newTable[i].hash = slot.hash
                    newTable[i].key  = #nodrop slot.key
                }
            }
            else
            {
                Slice.copyElements(newTable, oldTable)
            }

            .table = newTable.buffer
        }
    }

    // Visits every key in storage-slot order, binding it to `key`.
    //
    // The order is unspecified and changes when the set rehashes. Visiting by address binds a
    // constant pointer so a key cannot be changed without updating its hash position.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(key))
    {
        if not .count
        {
            return
        }

        let table  = .slots()
        var remain = .count
        scope(Up)
        for tableIndex in .capacity
        {
            if table[tableIndex].hash < HashSet.HASH_FIRST
            {
                continue
            }

            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt,
                            key = cast(*const K, ref table[tableIndex].key),
                            break = break to Up,
                            continue = break to Down)
                }
                else
                {
                    #inject(stmt,
                            key = visitedValue(ref table[tableIndex].key),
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

    // Returns an immutable zero-allocation view that scans occupied slots in reverse order.
    mtd const reversed()->ReversedHashSet!{K} => {source: me}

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

        return hashVal < HashSet.HASH_FIRST ? HashSet.HASH_FIRST : hashVal
    }

    // Drops every key, releases the slots, and leaves the set empty.
    mtd free()
        where ends .table
        where drops K
    {
        if not .table
        {
            return
        }

        .releaseSlots()
        .table = null
        .count, .capacity, .deleted = 0
    }

    // Returns whether inserting a new key requires rehashing.
    //
    // Linear probing degrades sharply past half full: a failed lookup averages 2.5 probes at a
    // 50% load factor, but 8.5 probes at 75%.
    #[Inline]
    private mtd const rehashesOnInsert()->bool => .count + .deleted >= .capacity / 2

    // Reclaims deleted slots when they account for at least half the occupied slots.
    private mtd prepareInsert()
    {
        if .rehashesOnInsert()
        {
            if .deleted and .deleted >= .count
            {
                .rehash(.capacity)
            }
            else
            {
                .rehash(normalizeCapacity(.capacity * 2))
            }
        }
    }

    // Grows the set to at least `newCapacity` slots, rehashing every key.
    //
    // The slot count is rounded up to a power of two of at least 32. Requests at or below the
    // current capacity do nothing. A request that cannot fit in an addressable allocation panics.
    mtd reserve(newCapacity: u64)
        where ends .table
        where drops K
    {
        if newCapacity > .capacity
        {
            .rehash(normalizeCapacity(newCapacity))
        }
    }

    private mtd rehash(newCapacity: u64)
        where ends .table
        where drops K
    {
        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }

        let oldTable = .slots()
        let newTable = newSlots(newCapacity, .allocator)

        // Relocate the live keys into the new slots and drop the deleted ones.
        for ref slot in oldTable
        {
            if slot.hash >= HashSet.HASH_FIRST
            {
                relocateKey(newTable, slot.hash, ref slot.key)
            }
            else if slot.hash == HashSet.HASH_DELETED
            {
                #[Swag.Trusted("The state of the slot says that it has a key, and its table is released before anybody reads it again")]
                {
                    Swag.drop(ref slot.key)
                }
            }
        }

        Memory.free(oldTable.buffer, oldTable.count * #sizeof(HashSetEntry!{K}), .allocator)
        .table    = newTable.buffer
        .capacity = newTable.count
        .deleted  = 0
    }

    // Returns the slot of `key`, or the slot where it would be inserted, probing linearly from `idx`.
    //
    // A deleted slot met on the way is reused when the key is absent.
    //
    // Both loops test the cached hash first: an occupied slot that does not match is by far
    // the most frequent outcome, and it must cost a single compare. A set that has never seen
    // a removal takes the shorter loop, which has no deleted slot to remember.
    private mtd getNewIndex(key: *const K, idx: u64, hashVal: u64)->u64
    {
        let mask  = .capacity - 1
        var index = idx
        let table = .slots()

        if not .deleted
        {
            for
            {
                let entryHash = table[index].hash
                if entryHash == hashVal
                {
                    if table[index].key == deref key
                    {
                        return index
                    }
                }
                else if entryHash == HashSet.HASH_FREE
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
                if table[index].key == deref key
                {
                    return index
                }
            }
            else if entryHash < HashSet.HASH_FIRST
            {
                if entryHash == HashSet.HASH_FREE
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

    // Adds `key` unless it is already present, and returns its entry.
    //
    // The key is copied; pass it with `#move` to move it instead.
    #[Discardable]
    mtd add(key: #fwd K)->*HashSetEntry
        where result from .table
        where .table keeps key
        where ends .table
        where drops K
    {
        let index = .insert(#fwd key)
        return ref .slots()[index]
    }

    // Adds `key` unless it is already present, and returns the index of its slot.
    private mtd insert(key: #fwd K)->u64
        where .table keeps key
        where ends .table
        where drops K
    {
        if not .table
        {
            .prepareInsert()
            return .insert(#fwd key)
        }

        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & (.capacity - 1)

        index = .getNewIndex(ref key, index, hashVal)
        scope
        {
            let table = .slots()
            if table[index].hash >= HashSet.HASH_FIRST
            {
                return index
            }
        }

        // Rehashing invalidates a struct `key` stored in the set, so take it out first.
        if .rehashesOnInsert()
        {
            #static if Reflection.isStruct(K)
            {
                var staged: K = #fwd key
                .prepareInsert()
                return .insert(#move staged)
            }
            else
            {
                .prepareInsert()
                return .insert(#fwd key)
            }
        }

        let table = .slots()
        if table[index].hash == HashSet.HASH_FREE
        {
            table[index].key = #nodrop #fwd key
        }
        else
        {
            if table[index].hash == HashSet.HASH_DELETED
            {
                .deleted -= 1
            }

            table[index].key = #fwd key
        }

        table[index].hash = hashVal
        .count += 1
        return index
    }

    // Relocates `key` into the first free slot of `table` that its hash leads to.
    //
    // The table has a free slot, no deleted one, and does not have this key.
    private func relocateKey(table: [..] HashSetEntry, hashVal: u32, key: *K)
    {
        let mask  = table.count - 1
        var index = cast(u64, hashVal) & mask
        while table[index].hash != HashSet.HASH_FREE
        {
            index = (index + 1) & mask
        }

        #[Swag.Trusted("The table of 'key' is released without ending its keys, which the new table owns")]
        {
            table[index].key = #relocate deref key
        }

        table[index].hash = hashVal
    }

    // Adds `key` when it is absent or removes it when present, and returns whether it is now present.
    //
    // The key is copied when inserted; pass it with `#move` to move it instead.
    #[Discardable]
    mtd toggle(key: #fwd K)->bool
        where .table keeps key
        where ends .table
        where drops K
    {
        if not .table
        {
            .prepareInsert()
            return .toggle(#fwd key)
        }

        let hashVal      = hashKey(key)
        let mask         = .capacity - 1
        var firstDeleted = Swag.U64.Max
        var index        = cast(u64, hashVal) & mask
        scope
        {
            let table = .slots()
            for
            {
                let entryHash = table[index].hash
                if entryHash == HashSet.HASH_FREE
                {
                    break
                }

                if entryHash == HashSet.HASH_DELETED and firstDeleted == Swag.U64.Max
                {
                    firstDeleted = index
                }
                else if entryHash == hashVal and table[index].key == key
                {
                    table[index].hash = HashSet.HASH_DELETED
                    .count   -= 1
                    .deleted += 1
                    return false
                }

                index = (index + 1) & mask
            }
        }

        // Rehashing invalidates a struct `key` stored in the set, so take it out first.
        if .rehashesOnInsert()
        {
            #static if Reflection.isStruct(K)
            {
                var staged: K = #fwd key
                .prepareInsert()
                return .toggle(#move staged)
            }
            else
            {
                .prepareInsert()
                return .toggle(#fwd key)
            }
        }

        let table       = .slots()
        let targetIndex = firstDeleted != Swag.U64.Max ? firstDeleted : index
        if table[targetIndex].hash == HashSet.HASH_FREE
        {
            table[targetIndex].key = #nodrop #fwd key
        }
        else
        {
            .deleted -= 1
            table[targetIndex].key = #fwd key
        }

        table[targetIndex].hash = hashVal
        .count += 1
        return true
    }

    // Returns the index of the slot holding `key`, or `U64.Max` when it is absent.
    #[Inline]
    private mtd const findSlot(key: K)->u64
    {
        let table = .slots()
        if not table.count
        {
            return Swag.U64.Max
        }

        let mask    = .capacity - 1
        let hashVal = hashKey(key)
        var index   = cast(u64, hashVal) & mask

        // As in 'getNewIndex', the cached hash is read once and the match tested first.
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
            else if entryHash == HashSet.HASH_FREE
            {
                return Swag.U64.Max
            }

            index = (index + 1) & mask
        }
    }

    // Removes `key`; does nothing when it is absent.
    //
    // The slot is only marked as deleted: its key is dropped when the slot is reused, when the set
    // rehashes, or when it is cleared or freed.
    mtd remove(key: K)
    {
        let index = .findSlot(key)
        if index == Swag.U64.Max
        {
            return
        }

        .slots()[index].hash = HashSet.HASH_DELETED
        .count   -= 1
        .deleted += 1
    }

    // Returns whether the set contains `key`.
    mtd const contains(key: K)->bool => .findSlot(key) != Swag.U64.Max

    // Drops every key and leaves the set empty, keeping its slots for reuse.
    mtd clear()
        where ends .table
        where drops K
    {
        // Free every slot, dropping what live and deleted slots still hold.
        if .count or .deleted
        {
            let table = .slots()
            for i in .capacity
            {
                let hashVal = table[i].hash
                if hashVal >= HashSet.HASH_DELETED
                {
                    #[Swag.Trusted("The state of the slot says that it has a key, and becomes free before anybody reads it again")]
                    {
                        Swag.drop(ref table[i].key)
                    }
                }

                if hashVal == HashSet.HASH_DELETED
                {
                    .deleted -= 1
                }
                else if hashVal >= HashSet.HASH_FIRST
                {
                    .count -= 1
                }

                table[i].hash = HashSet.HASH_FREE

                // The remaining slots are already free once no live or deleted slot is left.
                if not .count and not .deleted
                {
                    break
                }
            }
        }
    }
}
