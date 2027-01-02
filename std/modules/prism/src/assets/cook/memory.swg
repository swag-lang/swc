#global internal
#global namespace Cook

using Swag, Core, Core.Math

const DefaultMemoryBudget = Swag.U64.Max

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

// The work that a charge serves. Meshes and textures wait for the same memory, and share it evenly while both do.
enum MemoryUse: u8
{
    Other
    Meshes
    Textures
}

private const MemoryUses = cast(u64, MemoryUse.Textures) + 1

// How long a refused request counts as waiting. A waiting asset asks again well within it.
private const MemoryWaitMs = 1000_u64

private struct ProcessCookMemory
{
    mutex:    Mutex
    changed:  Condition
    revision: AtomicValue!{u64}
    used:     u64
    idle:     u64     // Share of `used` that no running cook holds: the sources of waiting cooks, and finished deliveries.
    limits:   Array!{u64}
    usedBy:   [MemoryUses] u64     // Share of `used` of each kind of work.
    waitedAt: [MemoryUses] u64     // When each kind was last refused memory, in milliseconds; zero for never.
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
// workspace is allocated for sure, and so is a finished delivery.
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

// Returns the bytes that transfers between the disk, the host and the device may hold at once: a part of the
// free memory, so that a large machine keeps more reads in flight, and `least` at least, so that any machine advances.
func hostTransferBudget(least: u64)->u64
{
    Sync.scopedLock(ref processMemory.mutex)
    updateCookHeadroom()
    return processMemory.available == Swag.U64.Max ? least : Math.max(least, processMemory.available / 8)
}

func cookHeadroom(configured: u64)->u64
{
    Sync.scopedLock(ref processMemory.mutex)
    return Math.min(configured, hostCookRoom())
}

private func remainingCookMemory(limit: u64, use = MemoryUse.Other)->u64
{
    var total = Math.min(limit, hostCookRoom())
    for active in processMemory.limits
    {
        total = Math.min(total, active)
    }

    var room = total - Math.min(total, processMemory.used)
    if use != .Other
    {
        // Without a share of its own, the kind that asks most often takes each byte that the others wait for.
        let other    = use == .Meshes ? MemoryUse.Textures : MemoryUse.Meshes
        let waitedAt = processMemory.waitedAt[cast(u64, other)]
        let half     = total / 2
        if waitedAt and monotonicMilliseconds() - waitedAt < MemoryWaitMs and processMemory.usedBy[cast(u64, other)] < half
        {
            room = Math.min(room, half - Math.min(half, processMemory.usedBy[cast(u64, use)]))
        }
    }

    return room
}

// Snapshot for planning a retry. The decoder still claims its workspace
// under the same lock once the source has arrived.
func availableCookMemory(limit: u64, use = MemoryUse.Other)->u64
{
    Sync.scopedLock(ref processMemory.mutex)
    return remainingCookMemory(limit, use)
}

// Records that work of kind `use` waits for memory.
func waitForCookMemory(use: MemoryUse)
{
    Sync.scopedLock(ref processMemory.mutex)
    processMemory.waitedAt[cast(u64, use)] = monotonicMilliseconds()
}

// The smallest budget of the participating cooks applies to their aggregate.
// This also covers a synchronous cook that only borrows a scene, without a cache.
func claimProcessCookMemory(bytes, limit: u64, use = MemoryUse.Other)->bool
{
    Sync.scopedLock(ref processMemory.mutex)
    if not bytes or bytes > remainingCookMemory(limit, use)
    {
        if bytes
        {
            processMemory.waitedAt[cast(u64, use)] = monotonicMilliseconds()
        }

        return false
    }
    processMemory.limits.add(limit)
    processMemory.used += bytes
    processMemory.usedBy[cast(u64, use)] += bytes
    return true
}

func reserveProcessCookMemory(bytes, limit: u64, use = MemoryUse.Other)->Shared!{MemoryCharge}
{
    if not claimProcessCookMemory(bytes, limit, use)
    {
        return {}
    }
    return Shared!{MemoryCharge}.create({bytes: bytes, processLimit: limit, use: use})
}

// Whether a running cook of the process holds memory, whose release changes the version below.
//
// A finished delivery does not count: it can wait for device memory for as long as the program runs,
// and the cooks that would wait for it would then never start.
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
    use:          MemoryUse
    idle:         bool     // The charge holds the source of a cook that waits for its workspace, or a finished delivery.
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

    // Called by the cook when it has released its workspace: only the finished buffers, `bytes` of
    // them, keep this charge through publication.
    mtd finish(bytes: u64)
    {
        .setIdle(true)
        let released = .bytes - Math.min(Math.max(bytes, 1), .bytes)
        .bytes -= released
        .cache?.releaseCookMemory(released)
        if .processLimit
        {
            Sync.scopedLock(ref processMemory.mutex)
            processMemory.used -= released
            processMemory.idle -= released
            processMemory.usedBy[cast(u64, .use)] -= released
            discard processMemory.revision.add(1)
            processMemory.changed.wakeAll()
        }
    }

    // Takes over the bytes of `other`, a charge of the same cache, which keeps none.
    mtd absorb(other: *MemoryCharge)
    {
        Swag.assert(.cache == other.cache and .processLimit == other.processLimit and .use == other.use)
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
                processMemory.usedBy[cast(u64, .use)] -= .bytes
                discard processMemory.revision.add(1)
                processMemory.changed.wakeAll()
                return
            }
        }
    }
}

