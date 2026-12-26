#global internal
#global namespace Cook

using Swag, Core, Core.Math

const DefaultMemoryBudget = 4 * 1024 * 1024 * 1024_u64

// A synchronous asset preparation could not claim its estimated workspace.
// A later request can retry when a temporary reservation has ended.
public struct MemoryBudgetError
{
    public using base: Swag.BaseError
}

// Accumulate an estimate without wrapping on imported counts or dimensions.
func addWorkingBytes(bytes, count, stride: u64)->u64
{
    return stride and count > (Swag.U64.Max - bytes) / stride ? Swag.U64.Max : bytes + count * stride
}

private struct ProcessCookMemory
{
    mutex:    Mutex
    changed:  Condition
    revision: AtomicValue!{u64}
    used:     u64
    limits:   Array!{u64}
}

private var processMemory: ProcessCookMemory

// The smallest budget of the participating cooks applies to their aggregate.
// This also covers a synchronous cook that only borrows a scene, without a cache.
func claimProcessCookMemory(bytes, limit: u64)->bool
{
    Sync.scopedLock(ref processMemory.mutex)
    var room = limit
    for active in processMemory.limits
    {
        room = Math.min(room, active)
    }
    if not bytes or bytes > room - Math.min(room, processMemory.used)
    {
        return false
    }
    processMemory.limits.add(limit)
    processMemory.used += bytes
    return true
}

func reserveProcessCookMemory(bytes, limit: u64)->Shared!{MemoryCharge}
{
    if not claimProcessCookMemory(bytes, limit)
    {
        return {}
    }
    return Shared!{MemoryCharge}.create({bytes: bytes, processLimit: limit})
}

func processCookMemoryVersion()->u64 => processMemory.revision.load()

func waitProcessCookMemoryChange(revision: u64)
{
    Sync.scopedLock(ref processMemory.mutex)
    while processMemory.revision.load() == revision
    {
        processMemory.changed.wait(ref processMemory.mutex)
    }
}

// Shared by source requests, the cooked delivery and the queued pack. The
// cache, when present, outlives its own writes and the loader that borrows it.
#[Swag.NoCopy]
struct MemoryCharge
{
    cache:        maybe *Cache
    bytes:        u64
    processLimit: u64
}

impl MemoryCharge
{
    mtd opDrop()
    {
        if let cache = .cache
        {
            cache.releaseCookMemory(.bytes)
        }
        if .processLimit
        {
            Sync.scopedLock(ref processMemory.mutex)
            for limit, index in processMemory.limits where limit == .processLimit
            {
                processMemory.limits.removeAt(index)
                processMemory.used -= .bytes
                discard processMemory.revision.add(1)
                processMemory.changed.wakeAll()
                return
            }
        }
    }
}
