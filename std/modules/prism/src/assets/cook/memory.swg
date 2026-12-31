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
    idle:     u64     // Share of `used` that holds the sources of cooks that wait for a workspace.
    limits:   Array!{u64}
    nextSample: u64
    available: u64 = Swag.U64.Max
    solo:      u64 = Swag.U64.Max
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

// Returns the memory of a cook that runs alone. Without it, a mesh or an image that never fits
// beside the reserve would keep its coarse fallback for as long as the program runs.
func soloCookBudget(sample: Swag.WorkPressure)->u64
{
    if not sample.memoryValid
    {
        return Swag.U64.Max
    }

    let free = sample.commitBytes ? Math.min(sample.availableBytes, sample.availableCommitBytes) : sample.availableBytes
    return free - free / 4
}

// Sample only at admission, at most a few times a second. Leave part of the
// host's free memory to the renderer, the import and unrelated processes.
//
// The free memory already lacks what the active cooks have allocated, so their charges join it,
// or they would count twice and stop every other cook. Only half of them do: a cook may have
// been admitted without having allocated its whole estimate yet. A source that waits for its
// workspace is allocated for sure.
private func updateCookHeadroom()
{
    let now = monotonicMilliseconds()
    if now >= processMemory.nextSample
    {
        let sample = Swag.workPressure()
        processMemory.available = hostCookBudget(sample, processMemory.used + processMemory.idle)
        processMemory.solo      = soloCookBudget(sample)
        processMemory.nextSample = now + 250
    }
}

// Returns what the host leaves to the cooks of the process, those that hold memory included.
private func hostCookRoom()->u64
{
    updateCookHeadroom()
    if processMemory.used != processMemory.idle
    {
        return processMemory.available
    }

    let solo = Cook.addWorkingBytes(processMemory.solo, processMemory.idle, 1)
    return Math.max(processMemory.available, solo)
}

func cookHeadroom(configured: u64)->u64
{
    Sync.scopedLock(ref processMemory.mutex)
    return Math.min(configured, hostCookRoom())
}

private func remainingCookMemory(limit: u64)->u64
{
    var room = Math.min(limit, hostCookRoom())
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

// Whether a running cook of the process holds memory, whose release changes the version below.
func holdsProcessCookMemory()->bool
{
    Sync.scopedLock(ref processMemory.mutex)
    return processMemory.used != processMemory.idle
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
    idle:         bool     // The charge holds the source of a cook that waits for its workspace.
}

impl MemoryCharge
{
    // Marks the charge as the source of a cook that waits, or of one that runs.
    mtd setIdle(idle: bool)
    {
        if .idle == idle or not .processLimit
        {
            return
        }

        Sync.scopedLock(ref processMemory.mutex)
        .idle = idle
        processMemory.idle = idle ? processMemory.idle + .bytes : processMemory.idle - .bytes
    }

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

    // Takes over the bytes of `other`, a charge of the same cache, which keeps none.
    mtd absorb(other: *MemoryCharge)
    {
        Swag.assert(.cache == other.cache and .processLimit == other.processLimit)
        other.setIdle(false)
        .bytes += other.bytes
        other.bytes = 0
    }

    mtd opDrop()
    {
        .setIdle(false)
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

