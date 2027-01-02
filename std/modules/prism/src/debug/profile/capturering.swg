#global internal

using Core

// Measures of one kind held by a performance capture, the newest first to stay.
//
// The ring has a budget in bytes. When it is full, each new measure takes the place of the oldest ones, so the
// capture always covers the moments before it stops. Measures are held in blocks that never move: adding one
// costs the measured thread no copy of the ones before it, and the oldest leave one whole block at a time.
struct CaptureRing!{T}
{
    blocks:       Deque!{CaptureBlock!{T}}
    count:        u64     // Measures held.
    bytes:        u64     // Bytes of the measures held.
    budget:       u64 = MinBudget     // Bytes the ring may hold; it always keeps its newest block.
    overwritten:  u64     // Measures that newer ones replaced.
    completeFrom: u64     // End of the newest measure replaced, or zero while every measure is held.
}

struct CaptureBlock!{T}
{
    items:  Array!{T}
    bytes:  u64
    newest: u64     // Latest end among the items.
}

impl CaptureRing
{
    // Holds the measures of a short capture. A capture of a view gets its budget from the free memory.
    private const MinBudget = 16_u64 * 1024 * 1024

    // Few enough that a full ring forgets a short time at once, and enough to make adding cheap.
    private const BlockItems = 64_u64

    mtd const opCount()->u64 => .count

    mtd const isEmpty()->bool => .count == 0

    // Adds a measure that ended at `end` and takes `bytes` bytes, with the storage it owns.
    mtd add(value: #fwd T, bytes, end: u64)
        where .blocks keeps value
        where ends .blocks
        where drops T
    {
        if .blocks.isEmpty() or .blocks.backPtr().items.count == BlockItems
        {
            .dropOldest(bytes)
            var block: CaptureBlock!{T}
            block.items.reserve(BlockItems)
            .blocks.pushBack(#move block)
        }

        let block = .blocks.backPtr()
        block.items.add(#fwd value)
        block.bytes  += bytes
        block.newest = Math.max(block.newest, end)
        .bytes += bytes
        .count += 1
    }

    // Frees the oldest blocks until `bytes` more bytes fit the budget.
    private mtd dropOldest(bytes: u64)
        where ends .blocks
        where drops T
    {
        while not .blocks.isEmpty() and .bytes + bytes > .budget
        {
            let oldest = .blocks.popFront()
            .bytes        -= oldest.bytes
            .count        -= oldest.items.count
            .overwritten  += oldest.items.count
            .completeFrom = Math.max(.completeFrom, oldest.newest)
        }
    }

    // Returns the measure at `index`, from the oldest one held. Every block but the last is full.
    mtd opIndexPtr(index: u64)->*T
    {
        Debug.safetyBoundCheck(index < .count, "index out of range")
        return ref .blocks[index / BlockItems].items[index % BlockItems]
    }

    // Visits the measures held, from the oldest.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        scope(Up)
        for itemIndex in .count
        {
            let itemPtr = .opIndexPtr(itemIndex)
            scope(Down)
            {
                #static if ptr
                {
                    #inject(stmt, item = itemPtr, index = itemIndex, break = break to Up, continue = break to Down)
                }
                else
                {
                    #inject(stmt, item = cast(*const T, itemPtr), index = itemIndex, break = break to Up, continue = break to Down)
                }
            }
        }
    }
}
