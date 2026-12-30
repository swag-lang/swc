#global public
#global namespace Streaming.Pack

using Swag, Core, Prism.Streaming

// Serves the resources of one pack as an [[Prism.Streaming.ISource]], reading its chunks through
// another source.
//
// The resource of a read is the name of a resource of the pack, its range counts bytes of that
// resource once decompressed, and its codec is `None`. Each batch becomes one batch of reads of
// the inner source, one read per range of consecutive chunks, into page-aligned staging memory.
// Reads in a batch that need the same stored span share its staging read. Pack sources share up to 8 MiB of free staging blocks. Standard packs align chunks to [[Prism.Streaming.Pack.Alignment]]
// for sources that can read them past the page cache (see [[Prism.Streaming.FileSourceOptions.direct]]).
// Compact local packs store consecutive chunks for buffered reads. Whole uncompressed chunks that are contiguous in
// the file can be read straight into caller-owned memory and checked there. Otherwise, the stored
// chunks are copied to the read (`Read.stored` and `Read.chunks`) and its loader checks
// each chunk against its hash and decompresses it on a decode worker: the thread that completes
// the I/O only copies bytes. A read fails when its resource or range is not in the pack, a chunk
// is damaged, or its codec is one the CPU does not decompress (the codecs a platform storage
// stack decompresses in hardware).
//
// A source is opened in place, must not move once it has been given a read, and must outlive its
// reads, including requests queued by a loader.
#[Swag.NoCopy]
struct Source
{
    index:           Index
    borrowedIndex:   maybe *const Index
    path:            String
    inner:           maybe ISource
    queue:           CompletionQueue
    pendingReads:    AtomicValue!{u32}     // Requests held by loaders until their submission returns.
    inFlight:        AtomicValue!{u32}     // Reads given to the inner source and not yet completed.
    localCook:       bool     // Upload-ready local packs can use borrowed device-mapped destinations.
    directLocalRead: bool     // Upload-ready ranges can be read in place without a caller-owned buffer.
    transientFile:   bool     // File handles to evictable detail must close after each read.
    packLease:       Cook.PackLease
    leasing:         bool    // A compacting local cache requires a lease before handing out ranges.

    private callbackReady: AtomicFlag
}

private const SourceStagingLimit = 8 * 1024 * 1024_u64
private var g_SourceStaging: StagingArena
private var g_SourceStagingMutex: Mutex

private func takeSourceStaging(size: u64)->StagingBlock
{
    g_SourceStagingMutex.lock()
    defer g_SourceStagingMutex.unlock()
    Memory.useProcessAllocator()
    return g_SourceStaging.take(size)
}

private func giveSourceStaging(block: StagingBlock)
{
    g_SourceStagingMutex.lock()
    defer g_SourceStagingMutex.unlock()
    Memory.useProcessAllocator()
    g_SourceStaging.give(block)
    g_SourceStaging.trim(SourceStagingLimit)
}

// Temporary bytes beside the read's destination, before and after the storage callback.
internal struct ReadStaging
{
    reading:  u64
    decoding: u64
}

// One read of a [[Prism.Streaming.Pack.Source]] and the read of its chunks.
#[Swag.NoDoc,
  Swag.NoCopy]
struct SourceRead
{
    stored:      Read
    outer:       maybe *Read
    shared:      Array!{*Read}            // All recipients, including outer, when a span is shared.
    completions: maybe *CompletionQueue
    firstChunk:  u32
    lastChunk:   u32
    block:       StagingBlock
    inPlace:     bool
}

impl Source
{
    // Serves the pack whose index is `index`, stored in resource `path` of `inner`.
    //
    // `inner` must outlive the source. Open a source before it is given a read.
    mtd open(index: Index, path: string, inner: ISource)
        where .inner keeps inner
    {
        .open(index, path, inner, localCook: false)
    }

    internal mtd open(index: Index, path: string, inner: ISource, localCook: bool, directLocalRead = true)
        where .inner keeps inner
    {
        .index           = index
        .borrowedIndex   = null
        .path            = String.from(path)
        .inner           = inner
        let compact      = Cook.isCompactPack(path)
        .localCook       = localCook and not compact
        .packLease       = {}
        .directLocalRead = localCook and directLocalRead
        .leasing        = (localCook or compact) and Cook.hasPackLeases(path)
        if .leasing
        {
            .packLease = catch Cook.PackLease.pin(path) orelse Cook.PackLease{}
        }
    }

    // Serves a stationary index whose owner outlives this source and all of its reads.
    internal mtd openBorrowed(index: *const Index, path: string, inner: ISource)
        where .borrowedIndex keeps index
        where .inner keeps inner
    {
        .index           = {}
        .borrowedIndex   = index
        .path            = String.from(path)
        .inner           = inner
        .localCook       = false
        .packLease       = {}
        .directLocalRead = false
        .leasing = false
    }

    // Waits for queued reads, submitted reads and their completion callbacks.
    mtd opDrop()
    {
        let source = me
        helpUntil(func|source|()->bool => source.isIdle())
    }

    // Reports whether the pack has no queued requests, submitted reads or running callbacks.
    mtd isIdle()->bool => .pendingReads.load() == 0 and .inFlight.load() == 0 and .queue.active.load() == 0

    internal mtd holdPendingRead()
    {
        discard .pendingReads.add(1)
    }

    internal mtd releasePendingReads(count: u32)
    {
        discard .pendingReads.sub(count)
    }

    internal mtd const readStaging(read: *const Read)->ReadStaging
    {
        let index    = .packIndex()
        let resource = index.find(read.resource)
        if resource == NoResource or not fitsResource(read, index.resources[resource].size)
        {
            return {}
        }

        let entry = index.resources[resource]
        let end   = read.offset + read.size
        let first = index.chunkAt(entry, read.offset)
        let last  = index.chunkAt(entry, end - 1)
        if .readsInPlace(read, first, last)
        {
            return {}
        }

        let span = storedSpan(index, first, last)
        let head = index.chunks[first]
        let tail = index.chunks[last]
        var scratch = 0_u64
        if read.offset != index.chunkStarts[first] and Index.codecOf(head.codec) == .Zstd
        {
            scratch = head.outputSize
        }

        if end != index.chunkStarts[last] + tail.outputSize and Index.codecOf(tail.codec) == .Zstd
        {
            scratch = Math.max(scratch, tail.outputSize)
        }

        // Completion copies the stored span before giving back the aligned source block.
        // On the decode worker, a partial compressed chunk can need a whole output chunk.
        let storage  = StagingArena.capacityFor(span.size)
        let decoding = Cook.addWorkingBytes(span.size, scratch, 1)
        return {Cook.addWorkingBytes(span.size, Math.max(storage, scratch), 1), decoding}
    }

    // Returns the index of the pack.
    mtd const packIndex()->*const Index => .borrowedIndex orelse ref .index

    // Reads resource `name` whole, waiting for it.
    //
    // For callers that need a small resource now, such as a cache; a streaming owner reads through
    // a [[Prism.Streaming.Loader]] instead.
    mtd readResource(name: string)->Array!{u8} fail
    {
        let index = .packIndex()
        let found = index.find(name)
        if found == NoResource
        {
            fail Errors.InvalidFormatError{"the pack has no such resource"}
        }

        var result: #returntype
        result.resize(index.resourceSize(found))
        try .readInto(name, result.toSlice())
        return result
    }

    internal mtd readInto(name: string, destination: [..] u8) fail
    {
        var read = Read{resource: String.from(name), size: destination.count, outputSize: destination.count, destination}
        var completions: CompletionQueue
        let reads:       [1] *Read = [ref read]
        let source:      ISource   = me
        source.submit(reads, ref completions)
        let queue = ref completions
        helpUntil(func|queue|()->bool
        {
            queue.mutex.lock()
            defer queue.mutex.unlock()
            return queue.reads.count != 0
        })
        helpUntil(func|queue|()->bool => queue.active.load() == 0)

        if read.failed
        {
            fail Errors.InvalidFormatError{"the pack resource could not be read"}
        }

        try read.unpackChunks()
    }
}

impl ISource for Source
{
    mtd impl decompresses(_: Codec)->bool => false

    mtd impl submit(reads: [..] const (*Read), completions: *CompletionQueue)
    {
        .prepareCallback()
        let index = .packIndex()
        var failed: Array!{*Read}
        var batch:  Array!{*Read}
        var staged: HashTable!{u64, *SourceRead}
        for read in reads
        {
            if .leasing and not .packLease.slot
            {
                read.setFailed("the cache pack is changing storage representation")
                failed.add(read)
                continue
            }
            let resource = index.find(read.resource)
            if resource == NoResource
            {
                read.setFailed("the pack has no such resource")
                failed.add(read)
                continue
            }

            let entry = index.resources[resource]
            if not fitsResource(read, entry.size) or read.size > read.destination.count
            {
                read.setFailed("the range is outside the pack resource")
                failed.add(read)
                continue
            }

            // The chunks that hold the range, read as one span of the file.
            let first = index.chunkAt(entry, read.offset)
            let last  = index.chunkAt(entry, read.offset + read.size - 1)

            let inPlace = .readsInPlace(read, first, last)
            let key     = (cast(u64, first) << 32) | last
            if let existing = staged.tryFind(key) where not inPlace
            {
                let job = existing.value
                if job.shared.isEmpty()
                {
                    job.shared.add(unwrap job.outer)
                }

                job.shared.add(read)
                continue
            }

            let span = storedSpan(index, first, last)
            let job  = Memory.new!{SourceRead}()
            job.outer       = read
            job.completions = completions
            job.firstChunk  = first
            job.lastChunk   = last
            job.inPlace     = inPlace
            if not inPlace
            {
                job.block = takeSourceStaging(span.size)
                if reads.count > 1
                {
                    staged.add(key, job)
                }
            }

            with let stored = ref job.stored
            {
                .resource       = String.from(me.path)
                .offset         = span.offset
                .size           = span.size
                .outputSize     = span.size
                .destination    = job.inPlace ? read.destination : job.block.bytes(job.block.capacity)
                .owner          = cast(*void, job)
                stored.transientFile  = me.transientFile
                .profileCapture = read.profileCapture
                .profileAsset   = read.profileAsset
                .profileType    = read.profileType
            }

            batch.add(ref job.stored)
        }

        completions.push(failed.toSlice())
        if batch.count
        {
            discard .inFlight.add(cast(u32, batch.count))
            .inner!.submit(batch.toSlice(), ref .queue)
        }
    }
}

private impl Source
{
    // The source is stationary once submit reaches it. Publish the callback before giving
    // any read to the inner source, since that source can complete reads inside submit.
    mtd prepareCallback()
    {
        if .callbackReady.isRaised()
        {
            return
        }

        .queue.mutex.lock()
        defer .queue.mutex.unlock()
        if not .callbackReady.isRaised()
        {
            let source = me
            .queue.notify = func|source|() { source.complete() }
            discard .callbackReady.raise()
        }
    }

    func fitsResource(read: *const Read, size: u64)->bool
        => read.codec == .None and read.size != 0 and read.offset <= size and read.size <= size - read.offset

    func storedSpan(index: *const Index, first, last: u32)->struct {offset, size: u64}
    {
        let start = index.chunks[first].fileOffset
        let end   = index.chunks[last].fileOffset + index.chunks[last].storedSize
        return {start, end - start}
    }

    mtd const readsInPlace(read: *const Read, first, last: u32)->bool
        => (read.borrowedDestination or .directLocalRead) and .storesContiguously(read, first, last)

    // A read fits directly in the destination when it covers whole raw chunks with no file padding.
    mtd const storesContiguously(read: *const Read, first, last: u32)->bool
    {
        let pack = .packIndex()
        let end  = pack.chunks[last]
        if read.offset != pack.chunkStarts[first] or read.offset + read.size != pack.chunkStarts[last] + end.outputSize
        {
            return false
        }

        var offset = pack.chunks[first].fileOffset
        for index in first to last
        {
            let chunk = pack.chunks[index]
            if Index.codecOf(chunk.codec) != .None or
               chunk.storedSize != chunk.outputSize or
               chunk.fileOffset != offset
            {
                return false
            }

            offset += chunk.storedSize
        }

        return true
    }

    // Returns a staging block for a span of `size` bytes.
    // Copies the chunks the inner source read to their reads, and returns those to their
    // loaders, which check and decompress them.
    mtd complete()
    {
        var stored: Array!{*Read}
        .queue.take(ref stored)
        for read in stored
        {
            let job = cast(*SourceRead, unwrap read.owner)
            let individual: [1] *Read = [unwrap job.outer]
            let shared = #move job.shared
            let outer: [..] const (*Read) = shared.isEmpty() ? individual[0 to] : shared.toSlice()
            for recipient in outer
            {
                if read.failed
                {
                    recipient.setFailed(read.error)
                }
                else if recipient.verifyBorrowedChunks or not (job.inPlace and .localCook and recipient.borrowedDestination)
                {
                    .describeChunks(job, recipient)
                }
            }

            let completions = unwrap job.completions
            if not job.inPlace
            {
                giveSourceStaging(job.block)
            }

            Memory.delete(job)
            discard .inFlight.sub(1)
            completions.push(outer)
        }
    }

    // Gives a read the chunks of its job and the part of each it covers. When the inner read
    // did not land in place, the result must keep the bytes past the staging block's lifetime.
    mtd describeChunks(job: *const SourceRead, outer: *Read)
    {
        let index = .packIndex()
        let span  = index.chunks[job.firstChunk].fileOffset
        let first = outer.offset
        let end   = outer.offset + outer.size
        for chunk in job.firstChunk to job.lastChunk
        {
            let entry = index.chunks[chunk]
            let start = index.chunkStarts[chunk]
            let low   = Math.max(start, first)
            let high  = Math.min(start + entry.outputSize, end)
            outer.chunks.add({storedOffset: entry.fileOffset - span,
                              storedSize: entry.storedSize,
                              outputSize: entry.outputSize,
                              codec: Index.codecOf(entry.codec),
                              hash: entry.hash,
                              skip: low - start,
                              used: high - low})
        }

        outer.checkInPlace = job.inPlace
        if not job.inPlace
        {
            outer.stored.add(job.block.bytes(job.stored.size))
        }
    }
}
