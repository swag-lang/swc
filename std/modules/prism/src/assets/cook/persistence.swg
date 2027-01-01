#global internal
#global namespace Cook

using Swag, Core

enum PublicationState: u32
{
    Pending
    Committed
    Failed
    CacheFull
    Unqueued
}

// Shares the outcome of the local write without keeping the pack bytes or the loader ticket.
struct Publication
{
    outcome: Shared!{AtomicValue!{u32}}
    key:     Key
}

impl Publication
{
    func create()->Publication => {Shared!{AtomicValue!{u32}}.create({})}

    mtd const state()->PublicationState
    {
        if let outcome = .outcome.get()
        {
            let state = outcome.loadAcquire()
            if state == cast(u32, PublicationState.Pending)
            {
                return .Pending
            }

            if state == cast(u32, PublicationState.Committed)
            {
                return .Committed
            }
            return state == cast(u32, PublicationState.CacheFull) ? .CacheFull : .Failed
        }

        return .Unqueued
    }

    mtd const finish(committed: bool) => .complete(committed ? .Committed : .Failed)

    mtd const complete(state: PublicationState)
    {
        let outcome = unwrap .outcome.getMutable()
        outcome.storeRelease(cast(u32, state))
    }
}

struct SharedPackPayload
{
    bytes:  Array!{u8}
    memory: Shared!{MemoryCharge}
}

struct PackWrite
{
    name:        String
    bytes:       Array!{u8}
    publication: Publication
    cookMemory:  Shared!{MemoryCharge}
}

// A pack of this size is written from its layout on the thread that cooked it, unless a shared tier
// needs it whole. It saves a second copy of its content on any machine.
const DirectPackBytes = 64 * 1024 * 1024_u64

// Bytes of the packs that wait for the disk.
func packQueueBytes()->u64 => hostTransferBudget(128 * 1024 * 1024)

// Assembly, queued packs and the write in flight share one budget. An oversized pack runs alone.
func canQueuePack(count: u64, bytes, size, limit: u64)->bool
    => count == 0 or (size <= limit and bytes <= limit - size)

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
    private mtd reserve(size, limit: u64, context: maybe *Streaming.DecodeContext)->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        if .closing or (context and context.isCancelled())
        {
            return false
        }

        let ticket = .next
        .next += 1
        while ticket != .turn or not canQueuePack(.pending, .bytes, size, limit)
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
        where .work keeps cache
        where ends .jobs
    {
        if Swag.jit()
        {
            let bytes = writer.finish()
            if context and context.isCancelled()
            {
                return {}
            }

            let publication = Publication.create()
            publication.complete(cache.putLocal(name.toString(), bytes.toSlice()))
            cache.putShared(name.toString(), bytes.toSlice())
            return publication
        }

        let writes = me
        let limit  = cache.localPackLimit()
        var pack   = writer.prepare()
        if limit != 0 and pack.size > limit
        {
            if context and context.isCancelled()
            {
                return {}
            }

            cache.noteWriteFailure(.CacheFull)
            let publication = Publication.create()
            publication.complete(.CacheFull)
            return publication
        }

        if pack.size >= DirectPackBytes and not cache.writesShared()
        {
            if context and context.isCancelled()
            {
                return {}
            }

            let publication = Publication.create()
            publication.complete(cache.putLocalPack(name.toString(), ref pack))
            return publication
        }

        if not writes.reserve(pack.size, cache.packQueueLimit ? cache.packQueueLimit : packQueueBytes(), context)
        {
            return {}
        }

        var bytes = pack.toBytes()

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
        var cookMemory: Shared!{MemoryCharge}
        if context
        {
            cookMemory = context.cookMemory
            context.packBytes += bytes.capacity
        }
        .jobs.pushBack(PackWrite{name: name, bytes: #move bytes, publication: publication, cookMemory: cookMemory})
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
            let committed = cache.putLocal(job.name.toString(), job.bytes.toSlice())
            job.publication.complete(committed)
            let size = job.bytes.capacity
            if job.cookMemory.hasValue()
            {
                let upload = Shared!{SharedPackPayload}.create({bytes: #move job.bytes, memory: job.cookMemory})
                cache.putShared(job.name.toString(), upload, true)
            }
            else
            {
                cache.putShared(job.name.toString(), job.bytes.toSlice(), true)
                job.bytes.free()
            }
            job.cookMemory = {}
            .mutex.lock()
            .release(size)
            .mutex.unlock()
        }
    }
}
