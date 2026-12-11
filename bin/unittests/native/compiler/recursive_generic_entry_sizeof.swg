#global internal

struct RecursiveAssocPayload!{T}
{
    first:  maybe *T
    second: maybe *T
    count:  u64
}

struct RecursiveAssocEntry!{K, V}
{
    hash:  u32
    key:   K
    value: V
}

struct RecursiveAssocTable!{K, V}
{
    table:    maybe [*] RecursiveAssocEntry
    count:    u64
    capacity: u64
    deleted:  u64
}

func recursiveHash(key: u32)->u32
{
    return (key * #wrap 2654435761_u32) | 2_u32
}

impl RecursiveAssocTable
{
    #[Swag.NoInline]
    mtd entrySize()->u64
    {
        return #sizeof(RecursiveAssocEntry!{K, V})
    }

    #[Swag.NoInline]
    mtd entryAlign()->u64
    {
        return #alignof(RecursiveAssocEntry!{K, V})
    }

    #[Swag.NoInline]
    mtd makeEntry(key: K, value: V)->RecursiveAssocEntry!{K, V}
    {
        return {hash: 7, key: key, value: value}
    }

    mtd opPostCopy()
    {
        if .table == null
        {
            return
        }

        let oldTable    = .table
        let oldCapacity = .capacity
        let newTable    = cast([*] RecursiveAssocEntry!{K, V}, unwrap test-alloc(oldCapacity * #sizeof(RecursiveAssocEntry!{K, V})))
        .table = newTable

        for i in oldCapacity
        {
            newTable[i].hash = oldTable[i].hash
            if oldTable[i].hash < 2
            {
                continue
            }

            newTable[i].key   = #nodrop oldTable[i].key
            newTable[i].value = oldTable[i].value
        }
    }

    mtd opDrop()
    {
        if .table
        {
            testFree(.table)
        }
        .table    = null
        .count    = 0
        .capacity = 0
        .deleted  = 0
    }

    mtd grow()
    {
        if .capacity != 0 and .capacity - (.count + .deleted) > .capacity / 4
        {
            return
        }

        .reserve(.capacity * 2)
    }

    mtd reserve(newCapacity: u64)
    {
        let reqCapacity = newCapacity > 8 ? newCapacity : 8
        if reqCapacity <= .capacity
        {
            return
        }

        let oldTable    = .table
        let oldCapacity = .capacity

        let newTable = cast([*] RecursiveAssocEntry!{K, V}, unwrap test-alloc(reqCapacity * #sizeof(RecursiveAssocEntry!{K, V})))
        .table    = newTable
        .count    = 0
        .deleted  = 0
        .capacity = reqCapacity

        for i in reqCapacity
        {
            newTable[i].hash = 0
        }

        if oldTable == null
        {
            return
        }

        for i in oldCapacity
        {
            if oldTable[i].hash < 2
            {
                continue
            }

            .emplaceInternal(oldTable[i].hash, ref oldTable[i].key, ref oldTable[i].value)
        }

        testFree(oldTable)
    }

    #[Discardable]
    mtd emplaceInternal(hashVal: u32, key: *K, value: *V)->maybe *RecursiveAssocEntry!{K, V}
    {
        .grow()

        let table = unwrap .table
        var index = hashVal % .capacity
        while table[index].hash >= 2
        {
            if table[index].hash == hashVal and table[index].key == deref key
            {
                table[index].value = deref value
                return .table + index
            }

            index = (index + 1) % .capacity
        }

        table[index].hash  = hashVal
        table[index].key   = deref key
        table[index].value = deref value
        .count += 1
        return .table + index
    }

    #[Discardable]
    mtd add(key: K, value: V)->maybe *RecursiveAssocEntry!{K, V}
    {
        let hashVal = recursiveHash(cast(u32, key))
        return .emplaceInternal(hashVal, ref key, ref value)
    }

    mtd contains(key: K)->bool
    {
        return .tryFind(key) != null
    }

    mtd tryFind(key: K)->maybe *RecursiveAssocEntry!{K, V}
    {
        if .table == null
        {
            return null
        }

        let hashVal = recursiveHash(cast(u32, key))
        var index   = hashVal % .capacity
        while .table[index].hash
        {
            if .table[index].hash == hashVal and .table[index].key == key
            {
                return .table + index
            }
            index = (index + 1) % .capacity
        }

        return null
    }
}

struct RecursiveAssocNode
{
    edges:    RecursiveAssocTable!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}
    group:    u32
    terminal: bool
}

#assert(#sizeof(RecursiveAssocPayload!{RecursiveAssocNode}) == 24)
#assert(#alignof(RecursiveAssocPayload!{RecursiveAssocNode}) == 8)
#assert(#sizeof(RecursiveAssocEntry!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}) == 32)
#assert(#alignof(RecursiveAssocEntry!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}) == 8)
#assert(#sizeof(RecursiveAssocTable!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}) == 32)
#assert(#alignof(RecursiveAssocTable!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}) == 8)
#assert(#sizeof(RecursiveAssocNode) == 40)
#assert(#alignof(RecursiveAssocNode) == 8)

#test
{
    var assocTable: RecursiveAssocTable!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}
    var payload:    RecursiveAssocPayload!{RecursiveAssocNode}
    let assocEntry = assocTable.makeEntry(10, payload)

    Swag.require(assocTable.entrySize() == 32)
    Swag.require(assocTable.entryAlign() == 8)
    Swag.require(#typeof(assocEntry) == RecursiveAssocEntry!{u32, RecursiveAssocPayload!{RecursiveAssocNode}})
    Swag.require(assocEntry.hash == 7)
    Swag.require(assocEntry.key == 10)
    Swag.require(assocEntry.value.count == 0)
    Swag.require(assocEntry.value.first == null)
    Swag.require(assocEntry.value.second == null)
}

#test
{
    var nodeA, nodeB: RecursiveAssocNode
    var assocMap:     RecursiveAssocTable!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}
    let valueA:       RecursiveAssocPayload!{RecursiveAssocNode} = {first: ref nodeA, second: null, count: 1}
    let valueB:       RecursiveAssocPayload!{RecursiveAssocNode} = {first: null, second: ref nodeB, count: 1}

    assocMap.add(10, valueA)
    assocMap.add(20, valueB)

    Swag.require(assocMap.count == 2)
    Swag.require(assocMap.capacity >= 8)
    Swag.require(assocMap.contains(10))
    Swag.require(assocMap.contains(20))

    let foundA = unwrap assocMap.tryFind(10)
    let foundB = unwrap assocMap.tryFind(20)
    Swag.require(foundA.value.count == 1)
    Swag.require(foundB.value.count == 1)
    Swag.require(foundA.value.first == ref nodeA)
    Swag.require(foundA.value.second == null)
    Swag.require(foundB.value.first == null)
    Swag.require(foundB.value.second == ref nodeB)
}

#test
{
    var nodeA, nodeB: RecursiveAssocNode
    var assocMap:     RecursiveAssocTable!{u32, RecursiveAssocPayload!{RecursiveAssocNode}}
    let valueA:       RecursiveAssocPayload!{RecursiveAssocNode} = {first: ref nodeA, second: null, count: 1}
    let valueB:       RecursiveAssocPayload!{RecursiveAssocNode} = {first: null, second: ref nodeB, count: 1}
    assocMap.add(10, valueA)
    assocMap.add(20, valueB)

    var assocCopy = assocMap
    Swag.require(assocCopy.count == 2)
    Swag.require(assocCopy.contains(10))
    Swag.require(assocCopy.contains(20))

    let copyA = unwrap assocCopy.tryFind(10)
    let copyB = unwrap assocCopy.tryFind(20)
    Swag.require(copyA.value.count == 1)
    Swag.require(copyB.value.count == 1)
    Swag.require(copyA.value.first == ref nodeA)
    Swag.require(copyA.value.second == null)
    Swag.require(copyB.value.first == null)
    Swag.require(copyB.value.second == ref nodeB)
}
