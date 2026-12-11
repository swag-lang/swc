#global private

// Real-life example: a generic hash table with open addressing and injected
// hash/equality callbacks so the storage stays reusable across key types.

const DefaultCapacity = 8_u64
const SlotEmpty       = 0_u8
const SlotUsed        = 1_u8

struct HashEntry!{K, V}
{
    key:   K
    value: V
}

struct HashTable!{K, V}
{
    entries:  maybe [*] HashEntry!{K, V}
    states:   maybe [*] u8
    count:    u64
    capacity: u64
    hashFn:   func(K)->u64
    eqFn:     func(K, K)->bool
}

func allocateStorage!{K, V}(table: *HashTable!{K, V}, capacity: u64)
{
    table.entries  = cast(maybe [*] HashEntry!{K, V}, test-alloc(capacity * #sizeof(HashEntry!{K, V})))
    table.states   = cast(maybe [*] u8, test-alloc(capacity * #sizeof(u8)))
    table.capacity = capacity
    table.count    = 0

    let states = unwrap table.states
    for i in capacity
    {
        states[i] = SlotEmpty
    }
}

func create!{K, V}(hashFn: func(K)->u64, eqFn: func(K, K)->bool)->HashTable!{K, V}
{
    var result: HashTable!{K, V} = {entries: null, states: null, count: 0, capacity: 0, hashFn: hashFn, eqFn: eqFn}
    allocateStorage!{K, V}(ref result, DefaultCapacity)
    return result
}

func destroy!{K, V}(table: *HashTable!{K, V})
{
    if table.entries
    {
        testFree(table.entries)
    }
    if table.states
    {
        testFree(table.states)
    }

    table.entries  = null
    table.states   = null
    table.count    = 0
    table.capacity = 0
}

func insertAssumeSpace!{K, V}(table: *HashTable!{K, V}, key: K, value: V)
{
    let start   = table.hashFn(key) % table.capacity
    var idx     = start
    let states  = unwrap table.states
    let entries = unwrap table.entries

    while true
    {
        if states[idx] == SlotEmpty
        {
            states[idx]        = SlotUsed
            entries[idx].key   = key
            entries[idx].value = value
            table.count        += 1
            return
        }

        if table.eqFn(entries[idx].key, key)
        {
            entries[idx].value = value
            return
        }

        idx = (idx + 1) % table.capacity
        Swag.assert(idx != start)
    }
}

func rehash!{K, V}(table: *HashTable!{K, V}, newCapacity: u64)
{
    let oldEntries  = table.entries
    let oldStates   = table.states
    let oldCapacity = table.capacity

    allocateStorage!{K, V}(table, newCapacity)

    let entries = unwrap oldEntries
    let states  = unwrap oldStates
    for i in oldCapacity
    {
        if states[i] == SlotUsed
        {
            insertAssumeSpace!{K, V}(table, entries[i].key, entries[i].value)
        }
    }

    if oldEntries
    {
        testFree(oldEntries)
    }
    if oldStates
    {
        testFree(oldStates)
    }
}

func ensureOneMoreSlot!{K, V}(table: *HashTable!{K, V})
{
    if (table.count + 1) * 10 >= table.capacity * 7
    {
        rehash!{K, V}(table, table.capacity * 2)
    }
}

func put!{K, V}(table: *HashTable!{K, V}, key: K, value: V)
{
    ensureOneMoreSlot!{K, V}(table)
    insertAssumeSpace!{K, V}(table, key, value)
}

func tryGet!{K, V}(table: *HashTable!{K, V}, key: K)->maybe *V
{
    if table.count == 0
    {
        return null
    }

    let start   = table.hashFn(key) % table.capacity
    var idx     = start
    let states  = unwrap table.states
    let entries = unwrap table.entries

    while true
    {
        if states[idx] == SlotEmpty
        {
            return null
        }

        if table.eqFn(entries[idx].key, key)
        {
            return ref table.entries![idx].value
        }

        idx = (idx + 1) % table.capacity
        if idx == start
        {
            return null
        }
    }
}

func contains!{K, V}(table: *HashTable!{K, V}, key: K)->bool
{
    return tryGet!{K, V}(table, key) != null
}

func getOr!{K, V}(table: *HashTable!{K, V}, key: K, fallback: V)->V
{
    let ptr = tryGet!{K, V}(table, key)
    if ptr == null
    {
        return fallback
    }
    return deref ptr
}

func hashU64(value: u64)->u64
{
    return value * #wrap 11400714819323198485_u64
}

func eqU64(a: u64, b: u64)->bool => a == b
func eqS32(a: s32, b: s32)->bool => a == b
func eqString(a: string, b: string)->bool => a == b

func hashS32(value: s32)->u64
{
    return hashU64(cast(u64, cast(u32, value)))
}

func hashString(text: string)->u64
{
    let bytes = cast([..] const u8, text)
    var hash  = 1469598103934665603_u64

    for byte in bytes
    {
        hash ^= cast(u64, byte)
        hash = hash * #wrap 1099511628211_u64
    }

    return hash
}

func hashAlwaysCollide(_: s32)->u64
{
    return 1_u64
}

struct InventoryRow
{
    sku:      string
    quantity: s32
}

// ---------------------------------------------------------------------------
// Test: string -> s32, update existing key, pointer-based read/write
// ---------------------------------------------------------------------------

#test
{
    var table = create!{string, s32}(ref hashString, ref eqString)
    defer destroy!{string, s32}(ref table)

    put!{string, s32}(ref table, "apples", 12)
    put!{string, s32}(ref table, "bananas", 7)
    put!{string, s32}(ref table, "apples", 20)

    Swag.require(table.count == 2)
    Swag.require(contains!{string, s32}(ref table, "apples"))
    Swag.require(contains!{string, s32}(ref table, "bananas"))
    Swag.require(not contains!{string, s32}(ref table, "pears"))
    Swag.require(getOr!{string, s32}(ref table, "apples", -1) == 20)
    Swag.require(getOr!{string, s32}(ref table, "pears", -1) == -1)

    let ptr = unwrap tryGet!{string, s32}(ref table, "bananas")
    deref ptr += 5
    Swag.require(getOr!{string, s32}(ref table, "bananas", -1) == 12)
}

// ---------------------------------------------------------------------------
// Test: s32 -> string with deliberate collisions
// ---------------------------------------------------------------------------

#test
{
    var table = create!{s32, string}(ref hashAlwaysCollide, ref eqS32)
    defer destroy!{s32, string}(ref table)

    put!{s32, string}(ref table, 10, "ten")
    put!{s32, string}(ref table, 20, "twenty")
    put!{s32, string}(ref table, 30, "thirty")
    put!{s32, string}(ref table, 40, "forty")

    Swag.require(table.count == 4)
    Swag.require(getOr!{s32, string}(ref table, 10, "missing") == "ten")
    Swag.require(getOr!{s32, string}(ref table, 20, "missing") == "twenty")
    Swag.require(getOr!{s32, string}(ref table, 30, "missing") == "thirty")
    Swag.require(getOr!{s32, string}(ref table, 40, "missing") == "forty")
    Swag.require(getOr!{s32, string}(ref table, 99, "missing") == "missing")
}

// ---------------------------------------------------------------------------
// Test: u64 -> u64, grow and rehash many values
// ---------------------------------------------------------------------------

#test
{
    var table = create!{u64, u64}(ref hashU64, ref eqU64)
    defer destroy!{u64, u64}(ref table)

    for i in 100_u64
    {
        put!{u64, u64}(ref table, i, i * i + 3)
    }

    Swag.require(table.count == 100)
    Swag.require(table.capacity >= 128)
    Swag.require(getOr!{u64, u64}(ref table, 0, 0) == 3)
    Swag.require(getOr!{u64, u64}(ref table, 10, 0) == 103)
    Swag.require(getOr!{u64, u64}(ref table, 99, 0) == 9804)
    Swag.require(getOr!{u64, u64}(ref table, 1_000, 55) == 55)
}

// ---------------------------------------------------------------------------
// Test: string -> struct, generic value payload
// ---------------------------------------------------------------------------

#test
{
    var table = create!{string, InventoryRow}(ref hashString, ref eqString)
    defer destroy!{string, InventoryRow}(ref table)

    put!{string, InventoryRow}(ref table, "hammer", {sku: "HM-01", quantity: 8})
    put!{string, InventoryRow}(ref table, "screwdriver", {sku: "SD-02", quantity: 14})

    let hammer = getOr!{string, InventoryRow}(ref table, "hammer", {sku: "missing", quantity: -1})
    let drill  = getOr!{string, InventoryRow}(ref table, "drill", {sku: "missing", quantity: -1})

    Swag.require(hammer.sku == "HM-01")
    Swag.require(hammer.quantity == 8)
    Swag.require(drill.sku == "missing")
    Swag.require(drill.quantity == -1)
}
