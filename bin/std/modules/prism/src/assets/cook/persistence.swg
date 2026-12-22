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

// Assembly, queued packs and the write in flight share one budget. An oversized pack runs alone.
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
    next:     u64     // FIFO admission prevents small packs from starving a large one.
    turn:     u64
    closing:  bool
}

impl PackWrites
{
    private mtd reserve(size: u64, context: maybe *Streaming.DecodeContext)->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        if .closing or (context and context.isCancelled())
        {
            return false
        }

        let ticket = .next
        .next += 1
        while ticket != .turn or not canQueuePack(.pending, .bytes, size)
        {
            .changed.wait(ref .mutex)
        }

        .turn += 1
        .changed.wakeAll()
        if context and context.isCancelled()
        {
            return false
        }

        .pending += 1
        .bytes   += size
        return true
    }

    private mtd release(size: u64)
    {
        .pending -= 1
        .bytes   -= size
        .changed.wakeAll()
    }

    mtd enqueue(cache: *Cache, name: String, writer: *Streaming.Pack.Writer, context: maybe *Streaming.DecodeContext)->Publication
    {
        if Swag.jit()
        {
            let bytes = writer.finish()
            if context and context.isCancelled()
            {
                return {}
            }

            let publication = Publication.create()
            publication.finish(cache.put(name.toString(), bytes.toSlice()))
            return publication
        }

        let writes = me
        var bytes  = writer.finishReserved(func|writes, context|(size: u64)->bool => writes.reserve(size, context))
        if bytes.isEmpty()
        {
            return {}
        }

        .mutex.lock()
        defer .mutex.unlock()
        if context and context.isCancelled()
        {
            let size = bytes.capacity
            bytes.free()
            .release(size)
            return {}
        }

        let publication = Publication.create()
        .jobs.pushBack(PackWrite{name: name, bytes: #move bytes, publication: publication})
        if not .executor.isStarted()
        {
            .executor.start("Prism Cache Writer", .Background)
            .work.submit(func|writes, cache|() { writes.drain(cache) }, executor: ref .executor)
        }

        .changed.wakeAll()
        return publication
    }

    mtd wait()
    {
        .mutex.lock()
        defer .mutex.unlock()
        .waitIdle()
    }

    private mtd waitIdle()
    {
        while .pending or .turn != .next
        {
            .changed.wait(ref .mutex)
        }
    }

    mtd close()
    {
        .mutex.lock()
        .waitIdle()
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

            // A paged mesh can reopen its local pack even if a shared tier is busy.
            job.publication.finish(cache.putLocal(job.name.toString(), job.bytes.toSlice()))
            cache.putShared(job.name.toString(), job.bytes.toSlice(), true)
            let size = job.bytes.capacity
            job.bytes.free()
            .mutex.lock()
            .release(size)
            .mutex.unlock()
        }
    }
}
