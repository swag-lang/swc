#global internal
#global namespace Cook

using Swag, Core

enum PublicationState: u32
{
    Pending
    Committed
    Failed
    Unqueued
}

private struct PublicationStorage
{
    allocator:  maybe IAllocator
    references: s64 = 1
    state:      AtomicValue!{u32}
}

// Shares the outcome of the local write without keeping the pack bytes or the loader ticket.
struct Publication
{
    private storage: maybe *PublicationStorage
}

impl Publication
{
    func create()->Publication
    {
        let allocator = Swag.getContext().allocator
        let storage   = Memory.new!{PublicationStorage}(allocator)
        storage.allocator = allocator
        var result: #returntype
        result.storage = storage
        return #move result
    }

    mtd opPostCopy()
    {
        if let storage = .storage
        {
            Atomic.add(ref storage.references, 1)
        }
    }

    mtd opDrop()
    {
        if let storage = .storage where Atomic.add(ref storage.references, -1) == 1
        {
            let allocator = storage.allocator
            Memory.delete(storage, allocator)
        }

        .storage = null
    }

    mtd const state()->PublicationState
    {
        if let storage = .storage
        {
            let state = storage.state.loadAcquire()
            if state == cast(u32, PublicationState.Pending)
            {
                return .Pending
            }

            return state == cast(u32, PublicationState.Committed) ? .Committed : .Failed
        }

        return .Unqueued
    }

    mtd const finish(committed: bool)
    {
        let storage = unwrap .storage
        storage.state.storeRelease(cast(u32, committed ? PublicationState.Committed : PublicationState.Failed))
    }
}

struct PackWrite
{
    name:        String
    bytes:       Array!{u8}
    publication: Publication
}

// In-flight writes are charged with queued writes. An oversized pack can run alone.
func canQueuePack(count: u64, bytes, size: u64)->bool
{
    const ByteLimit = 128 * 1024 * 1024_u64
    const PackLimit = 8_u64
    return count == 0 or (count < PackLimit and size <= ByteLimit and bytes <= ByteLimit - size)
}

#[Swag.NoCopy]
struct PackWrites
{
    mutex:    Mutex
    changed:  Condition
    jobs:     Deque!{PackWrite}
    work:     Work
    executor: Executor
    pending:  u64
    bytes:    u64
    closing:  bool
}

impl PackWrites
{
    mtd enqueue(cache: *Cache, name: String, bytes: #move Array!{u8})->Publication
    {
        if Swag.jit()
        {
            let publication = Publication.create()
            publication.finish(cache.put(name.toString(), bytes.toSlice()))
            return publication
        }

        .mutex.lock()
        defer .mutex.unlock()
        let size = bytes.capacity
        if not canQueuePack(.pending, .bytes, size)
        {
            return {}
        }

        let publication = Publication.create()
        .jobs.pushBack(PackWrite{name: name, bytes: #move bytes, publication: publication})
        .pending += 1
        .bytes   += size
        if not .executor.isStarted()
        {
            .executor.start("Prism Cache Writer", .Background)
            let writes = me
            .work.submit(func|writes, cache|() { writes.drain(cache) }, executor: ref .executor)
        }

        .changed.wakeAll()
        return publication
    }

    mtd wait()
    {
        .mutex.lock()
        defer .mutex.unlock()
        while .pending
        {
            .changed.wait(ref .mutex)
        }
    }

    mtd close()
    {
        .mutex.lock()
        .closing = true
        .changed.wakeAll()
        .mutex.unlock()
        .executor.close()
        .work.wait()
    }

    private mtd drain(cache: *Cache)
    {
        for
        {
            var job: PackWrite
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                while .jobs.isEmpty() and not .closing
                {
                    .changed.wait(ref .mutex)
                }

                if .jobs.isEmpty()
                {
                    return
                }

                job = .jobs.popFront()
            }

            let committed = cache.put(job.name.toString(), job.bytes.toSlice(), boundedShared: true)
            job.publication.finish(committed)
            let size = job.bytes.capacity
            job.bytes.free()
            .mutex.lock()
            .pending -= 1
            .bytes   -= size
            .changed.wakeAll()
            .mutex.unlock()
        }
    }
}
