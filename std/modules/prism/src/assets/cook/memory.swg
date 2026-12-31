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
    nextSample: u64
    available: u64 = Swag.U64.Max
}

private var processMemory: ProcessCookMemory

// Keep the runtime's reserve for foreground work. Below that reserve
// small jobs can still make progress on a quarter of the remaining room.
func hostCookBudget(sample: Swag.WorkPressure, used: u64)->u64
{
    if not sample.memoryValid
    {
        return Swag.U64.Max
    }

    func room(free, total: u64)->u64
    {
        let reserve = Math.max(total / 8, free / 4)
        return free - Math.min(reserve, free - free / 4)
    }

    let physical = room(sample.availableBytes, sample.physicalBytes)
    let commit = sample.commitBytes ? room(sample.availableCommitBytes, sample.commitBytes) : Swag.U64.Max
    return Math.min(physical, commit) + used / 2
}

// Sample only at admission, at most a few times a second. Leave part of the
// host's free memory to the renderer, the import and unrelated processes.
//
// The free memory already lacks what the active cooks have allocated, so their charges join it,
// or they would count twice and stop every other cook. Only half of them do: a cook may have
// been admitted without having allocated its whole estimate yet.
private func updateCookHeadroom()
{
    let now = monotonicMilliseconds()
    if now >= processMemory.nextSample
    {
        processMemory.available = hostCookBudget(Swag.workPressure(), processMemory.used)
        processMemory.nextSample = now + 250
    }
}

func cookHeadroom(configured: u64)->u64
{
    Sync.scopedLock(ref processMemory.mutex)
    updateCookHeadroom()
    return Math.min(configured, processMemory.available)
}

private func remainingCookMemory(limit: u64)->u64
{
    updateCookHeadroom()
    var room = Math.min(limit, processMemory.available)
    for active in processMemory.limits
    {
        room = Math.min(room, active)
    }
    return room - Math.min(room, processMemory.used)
}

// Snapshot for planning a retry. The decoder still claims its workspace
// under the same lock once the source has arrived.
func availableCookMemory(limit: u64)->u64
{
    Sync.scopedLock(ref processMemory.mutex)
    return remainingCookMemory(limit)
}

// The smallest budget of the participating cooks applies to their aggregate.
// This also covers a synchronous cook that only borrows a scene, without a cache.
func claimProcessCookMemory(bytes, limit: u64)->bool
{
    Sync.scopedLock(ref processMemory.mutex)
    if not bytes or bytes > remainingCookMemory(limit)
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

// Whether a cook of the process holds memory, whose release changes the version below.
func holdsProcessCookMemory()->bool
{
    Sync.scopedLock(ref processMemory.mutex)
    return processMemory.used != 0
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
    // Called by the sole owner when the workspace has been released and only
    // finished buffers will keep this charge through publication.
    mtd shrink(bytes: u64)
    {
        if not bytes or bytes >= .bytes
        {
            return
        }

        let released = .bytes - bytes
        .bytes = bytes
        .cache?.releaseCookMemory(released)
        if .processLimit
        {
            Sync.scopedLock(ref processMemory.mutex)
            processMemory.used -= released
            discard processMemory.revision.add(1)
            processMemory.changed.wakeAll()
        }
    }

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

