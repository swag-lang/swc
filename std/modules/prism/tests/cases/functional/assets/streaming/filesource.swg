#global private

using Swag, Core

// Reads of pattern files given to a file source as one batch, with their memory.
struct RangeBatch
{
    reads:   Array!{Streaming.Read}
    buffers: Array!{Array!{u8}}
    seeds:   Array!{u64}
}

impl RangeBatch
{
    // Adds a read of `size` bytes at `offset` of `path`, a pattern file of `seed`.
    mtd add(path: string, seed, offset, size: u64)
    {
        with var buffer: Array!{u8}
        {
            .resize(size)
        }

        with var read: Streaming.Read
        {
            .resource    = path
            .offset      = offset
            .size        = size
            .outputSize  = size
            .destination = buffer.toSlice()
        }

        .reads.add(#move read)
        .buffers.add(#move buffer)
        .seeds.add(seed)
    }

    // Returns the reads as one batch.
    mtd batch()->Array!{*Streaming.Read}
    {
        var result: #returntype
        for ref read in .reads
        {
            result.add(read)
        }

        return result
    }

    // Submits the reads to `source` and returns once each has been pushed exactly once.
    mtd submitTo(source: Streaming.ISource)
    {
        var queue: Streaming.CompletionQueue
        var batch = .batch()
        source.submit(batch.toSlice(), ref queue)
        let done = harvest(ref queue, batch.count)
        var seen: HashSet!{u64}
        for read in done
        {
            seen.add(cast(u64, read))
        }

        Swag.require(done.count == batch.count and seen.count == batch.count)
    }

    // Returns whether read `index` succeeded with the bytes of its pattern.
    mtd const holds(index: u64)->bool
    {
        let read = .reads[index]
        return not read.failed and holdsPattern(read.destination, .seeds[index], read.offset)
    }

    // Returns whether every read succeeded with the bytes of its pattern.
    mtd const allHold()->bool
    {
        for i in .reads.count where not .holds(i)
        {
            return false
        }

        return true
    }
}

// Returns whether `bytes` are those of the pattern of `seed` from `offset`.
func holdsPattern(bytes: [..] const u8, seed, offset: u64)->bool
{
    for i in bytes.count where bytes[i] != patternByte(seed, offset + i)
    {
        return false
    }

    return true
}

// A range that ends at the end of the file is read; one that passes it, or starts after it, fails.
#test
{
    let path = patternFile(1, 1000)
    defer catch File.delete(path)
    for backend in fileSourceBackends()
    {
        var profile: ProfileSnapshot
        profile.durationMs = 600_000     // Longer than any wait of the test: no span falls outside.
        profile.collecting.store(Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks()))
        var files = Streaming.FileSource.create({backend: backend})
        var batch: RangeBatch
        batch.add(path, seed: 1, offset: 900, size: 100)
        batch.add(path, seed: 1, offset: 900, size: 101)
        batch.add(path, seed: 1, offset: 1200, size: 4)
        batch.add(path, seed: 1, offset: 0, size: 1000)
        for ref read in batch.reads
        {
            read.profileCapture = ref profile
        }

        batch.submitTo(ref files)
        Swag.require(batch.holds(0) and batch.holds(3))
        Swag.require(batch.reads[1].failed and batch.reads[2].failed)
        Swag.require(profile.streaming.count >= batch.reads.count)
        if not Swag.jit()
        {
            for span in profile.streaming
            {
                Swag.require(span.thread != Env.Process.currentThreadId())
            }
        }
    }
}

// Gives the slow read its own profiling gate without changing file-lane submission.
struct DelayedFileSource
{
    files:   Streaming.FileSource
    path:    string
    profile: *ProfileSnapshot
}

impl Streaming.ISource for DelayedFileSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        for read in reads where read.resource == .path
        {
            read.profileCapture = .profile
        }

        let source: Streaming.ISource = ref .files
        source.submit(reads, completions)
    }
}

// A ready decode starts while another file in the same lane is still completing.
#test
{
    if Swag.jit()
    {
        return
    }

    var fast = patternFile(7, 64)
    var slow = patternFile(8, 64)
    defer catch File.delete(fast)
    defer catch File.delete(slow)
    var profile: ProfileSnapshot
    profile.durationMs = 600_000     // Longer than any wait of the test: no span falls outside.
    profile.collecting.store(Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks()))
    var files   = DelayedFileSource{Streaming.FileSource.create({backend: .Threads, threads: 1}), slow, ref profile}
    var loader  = Streaming.Loader.create({})
    var decoded = Sync.Event.create()
    var first, second: Streaming.Request
    scope
    {
        // Only the second read has to acquire this lock before returning to the lane.
        profile.streamMutex.lock()
        defer profile.streamMutex.unlock()
        let stream: Streaming.ISource = ref files
        let loads = ref loader
        let done  = ref decoded
        loader.batch(func|stream, loads, done, ref fast, ref slow, ref first, ref second|()
        {
            first = loads.request({source: stream, resource: fast.toString(), size: 64, priority: 2,
                                   decode: func|done|(context: *Streaming.DecodeContext)
                                   {
                                       context.output.add(context.input)
                                       done.signal()
                                   }})
            second = loads.request({source: stream, resource: slow.toString(), size: 64, priority: 1})
        })

        // The first decode runs while the second read is still held back.
        Threading.waitUntil("a completed read is decoded before an unrelated file", func|done|()->bool => expect done.waitFor(0_ms))
        Swag.check(loader.state(second) == .Reading)
    }

    loader.waitFor(first)
    loader.waitFor(second)
    Swag.check(holdsPattern(loader.data(first), seed: 7, offset: 0))
    Swag.check(holdsPattern(loader.data(second), seed: 8, offset: 0))
    loader.release(first)
    loader.release(second)
}

// The same lane still publishes consecutive short ranges of a single file together.
#test
{
    let path = patternFile(9, 64)
    defer catch File.delete(path)
    var files = Streaming.FileSource.create({backend: .Threads, threads: 1})
    var batch: RangeBatch
    for index in 4
    {
        batch.add(path, seed: 9, offset: index * 16, size: 16)
    }

    var pushes: AtomicValue!{u32}
    let count = ref pushes
    var queue:  Streaming.CompletionQueue
    queue.notify = func|count|() { discard count.add(1) }
    let source: Streaming.ISource = ref files
    var reads = batch.batch()
    source.submit(reads.toSlice(), ref queue)
    let complete = harvest(ref queue, reads.count)
    let output   = ref queue
    Swag.helpUntil(func|output|()->bool => output.active.load() == 0)
    Swag.require(complete.count == 4 and pushes.load() == 1 and batch.allHold())
}

// A file replaced on disk while the source keeps it open is read as it was until `reopen` names
// it; the reads submitted after read the new file, and another file kept open stays readable.
#test
{
    let path  = patternFile(3, 1000)
    let other = patternFile(5, 600)
    defer catch File.delete(path)
    defer catch File.delete(other)
    for backend in fileSourceBackends()
    {
        let replacement = patternFile(4, 800)
        defer catch File.delete(replacement)
        let restored = patternFile(3, 1000)
        defer catch File.delete(restored)
        var files = Streaming.FileSource.create({backend: backend, threads: 1})
        var first: RangeBatch
        first.add(path, seed: 3, offset: 0, size: 1000)
        first.add(other, seed: 5, offset: 0, size: 600)
        first.submitTo(ref files)
        Swag.require(first.allHold())

        expect File.move(path, replacement, true)
        var kept: RangeBatch
        kept.add(path, seed: 3, offset: 100, size: 900)
        kept.submitTo(ref files)
        Swag.require(kept.allHold(), "the source does not keep the file it opened")

        files.reopen(path)
        var reopened: RangeBatch
        reopened.add(path, seed: 4, offset: 0, size: 800)
        reopened.add(path, seed: 4, offset: 800, size: 1)
        reopened.add(other, seed: 5, offset: 0, size: 600)
        reopened.submitTo(ref files)
        Swag.require(reopened.holds(0) and reopened.holds(2), "the source reads the replaced file after reopen")
        Swag.require(reopened.reads[1].failed, "the source reads past the end of the new file")

        // Restore the first file for the next backend.
        expect File.move(path, restored, true)
    }
}

// With direct reads, ranges aligned on 4 KiB in memory aligned the same way skip the page cache,
// one cut short by the end of the file included, and the others are read through it.
#test
{
    const Size = 3 * 4096 + 100_u64
    let path = patternFile(9, Size)
    defer catch File.delete(path)
    struct Range { offset: u64, size: u64 }
    let ranges = [Range{4096, 5000}, Range{8192, Size - 8192}, Range{100, 4096}, Range{0, Size}, Range{8192, Size - 8191}]
    for backend in fileSourceBackends()
    {
        var files = Streaming.FileSource.create({backend: backend, direct: true})
        var arena:  Streaming.StagingArena
        var reads:  Array!{Streaming.Read}
        var blocks: Array!{Streaming.StagingBlock}
        for range in ranges
        {
            let block = arena.take(range.size)
            blocks.add(block)
            reads.add(Streaming.Read{resource: path, offset: range.offset, size: range.size, outputSize: range.size, destination: block.bytes(block.capacity)})
        }

        var batch: Array!{*Streaming.Read}
        for ref read in reads
        {
            batch.add(read)
        }

        var queue:  Streaming.CompletionQueue
        let source: Streaming.ISource = ref files
        source.submit(batch.toSlice(), ref queue)
        discard harvest(ref queue, batch.count)
        for i in 4
        {
            let read = reads[i]
            Swag.require(not read.failed and holdsPattern(read.destination[0 until read.size], 9, read.offset))
        }

        Swag.require(reads[4].failed)
        for block in blocks
        {
            arena.give(deref block)
        }
    }
}

// A range larger than one operation of the ring is read in several, each continuing the last.
#test
{
    let path = patternFile(2, 10000)
    defer catch File.delete(path)
    for backend in fileSourceBackends()
    {
        var files = Streaming.FileSource.create({backend: backend, maxReadBytes: 7})
        var batch: RangeBatch
        batch.add(path, seed: 2, offset: 3, size: 9990)
        batch.add(path, seed: 2, offset: 9995, size: 10)
        batch.submitTo(ref files)
        Swag.require(batch.holds(0) and batch.reads[1].failed)
    }
}

// Thousands of reads of 4 KiB to 64 KiB in one batch, over a ring much smaller than the batch,
// are each completed once with their bytes.
#test
{
    var paths: Array!{String}
    defer
    {
        for path in paths
        {
            discard catch File.delete(deref path)
        }
    }

    const FileSize = 1024 * 1024
    for seed in 3
    {
        paths.add(patternFile(seed, FileSize))
    }

    for backend in fileSourceBackends()
    {
        var files = Streaming.FileSource.create({backend: backend, queueDepth: 32})
        var batch:  RangeBatch
        var random: Random.Generator
        random.seedU32(5)
        for _ in 3000
        {
            let seed = cast(u64, random.nextU32() % 3)
            let size = cast(u64, 4096 + random.nextU32() % (60 * 1024))
            batch.add(paths[seed], seed, offset: cast(u64, random.nextU32()) % (FileSize - size), size: size)
        }

        batch.submitTo(ref files)
        Swag.require(batch.allHold())
    }
}

// More files than the source keeps open, read twice through a small ring, are each read correctly.
#test
{
    var paths: Array!{String}
    defer
    {
        for path in paths
        {
            discard catch File.delete(deref path)
        }
    }

    for seed in 100
    {
        paths.add(patternFile(seed, 256))
    }

    for backend in fileSourceBackends()
    {
        var files = Streaming.FileSource.create({backend: backend, queueDepth: 8})
        var batch: RangeBatch
        for round in 2
        {
            for seed in paths.count
            {
                batch.add(paths[seed], seed, offset: round * 16, size: 128)
            }
        }

        batch.submitTo(ref files)
        Swag.require(batch.allHold())
    }
}

// Destroying the source waits for the reads it was given, which are all pushed.
#test
{
    let path = patternFile(4, 256 * 1024)
    defer catch File.delete(path)
    for backend in fileSourceBackends()
    {
        var batch: RangeBatch
        for i in 500
        {
            batch.add(path, seed: 4, offset: i * 512, size: 512)
        }

        var queue: Streaming.CompletionQueue
        var reads = batch.batch()
        scope
        {
            var files = Streaming.FileSource.create({backend: backend, queueDepth: 16})
            let source: Streaming.ISource = ref files
            source.submit(reads.toSlice(), ref queue)
        }

        var done: Array!{*Streaming.Read}
        queue.take(ref done)
        Swag.require(done.count == reads.count and batch.allHold())
    }
}

// Requests released while their reads are in flight deliver nothing and return their staging;
// the others arrive with their bytes.
#test
{
    let path = patternFile(5, 512 * 1024)
    defer catch File.delete(path)
    for backend in fileSourceBackends()
    {
        var files  = Streaming.FileSource.create({backend: backend})
        var loader = Streaming.Loader.create({maxReadsInFlight: 64})
        var requests: Array!{Streaming.Request}
        for i in 400
        {
            requests.add(loader.request({source: ref files, resource: path, offset: i * 1024, size: 4096, priority: 1}))
        }

        for i in requests.count where i % 2
        {
            loader.release(requests[i])
        }

        while not loader.isIdle()
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
        }

        var delivered: Array!{Streaming.Request}
        loader.pump(ref delivered)
        Swag.require(delivered.count == requests.count / 2)
        for i in requests.count where not (i % 2)
        {
            Swag.require(holdsPattern(loader.data(requests[i]), seed: 5, offset: i * 1024))
            loader.release(requests[i])
        }

        Swag.require(loader.stats().stagingBytes == 0)
    }
}

// Release alternate adjacent reads while their file lane is still completing the batch.
#test
{
    if Swag.jit()
    {
        return
    }

    const Count = 8
    const Size  = 4096_u64
    let path = patternFile(7, Count * Size)
    defer catch File.delete(path)
    var profile: ProfileSnapshot
    profile.durationMs = 600_000
    profile.collecting.store(Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks()))
    var files  = Streaming.FileSource.create({backend: .Threads, threads: 1})
    var loader = Streaming.Loader.create({maxReadsInFlight: Count})
    loader.profileCapture = ref profile
    var requests: [Count] Streaming.Request
    scope
    {
        profile.streamMutex.lock()
        defer profile.streamMutex.unlock()
        let stream: Streaming.ISource = ref files
        let loads = ref loader
        loader.batch(func|loads, stream, path = path.toString(), ref requests|()
        {
            for ref request, index in requests
            {
                deref request = loads.request({source: stream, resource: path, offset: index * Size, size: Size})
            }
        })

        for request, index in requests where index % 2
        {
            Swag.require(loader.state(request) == .Reading)
            loader.release(request)
        }
    }

    var delivered: Array!{Streaming.Request}
    for request, index in requests where not (index % 2)
    {
        loader.waitFor(request)
        let data = loader.data(request)
        Swag.require(data.count == Size and holdsPattern(data, seed: 7, offset: index * Size))
    }

    loader.pump(ref delivered)
    Swag.require(delivered.count == Count / 2)
    for request in delivered
    {
        loader.release(request)
    }

    Threading.waitUntil("released file reads return their staging", func|loader = ref loader|()->bool
    {
        return loader.stats().stagingBytes == 0
    })
}

// A ring the system refuses leaves `Automatic` on threads and fails every read of `Ring`.
#test
{
    let path = patternFile(6, 64)
    defer catch File.delete(path)
    const Refused = 1_u32 << 24
    var automatic = Streaming.FileSource.create({queueDepth: Refused})
    var ring      = Streaming.FileSource.create({backend: .Ring, queueDepth: Refused})
    Swag.require(automatic.backend() == .Threads and ring.backend() == .Ring)

    var read: RangeBatch
    read.add(path, seed: 6, offset: 0, size: 64)
    read.submitTo(ref automatic)
    Swag.require(read.holds(0))

    var refused: RangeBatch
    refused.add(path, seed: 6, offset: 0, size: 64)
    refused.submitTo(ref ring)
    Swag.require(refused.reads[0].failed and Utf8.startsWith(refused.reads[0].error, "the I/O ring is unavailable"))
}

// A reader keeps its caches hot across ranges, but cook replacement and eviction invalidate
// the old handle even when a different cache instance writes in the same directory.
#test
{
    const Size = 4096_u64
    for backend in fileSourceBackends()
    {
        let directory = CookDirectory.create("evicted-reader")
        let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
        let options = Cook.CacheOptions{tiers: tiers, localBudget: 2 * Size}
        var cache: Cook.Cache
        cache.open(options)
        let cooker = MeshCook.cooker()
        var keyBuilder = Cook.KeyBuilder.create(cooker)
        let first = keyBuilder.finish()
        keyBuilder.addNumber("pack", 2)
        let second = keyBuilder.finish()
        let firstPath = cache.localPath(cooker, first)
        let secondPath = cache.localPath(cooker, second)
        var bytes: Array!{u8}
        bytes.resize(2 * Size)
        for ref byte, index in bytes
        {
            deref byte = patternByte(1, index)
        }
        let initial = cache.putLocal(Cook.Cache.fileName(cooker, first), bytes.toSlice()[0 until Size])
        Swag.require(initial == .Committed)

        var files = Streaming.FileSource.create({backend: backend, threads: 1})
        files.readsCookPacks()
        var warm: RangeBatch
        warm.add(firstPath, seed: 1, offset: 0, size: Size)
        warm.submitTo(ref files)
        Swag.require(warm.allHold())

        for index in Size
        {
            bytes[index] = patternByte(2, index)
        }
        let replaced = cache.putLocal(Cook.Cache.fileName(cooker, first), bytes.toSlice()[0 until Size])
        Swag.require(replaced == .Committed)
        var newBytes: RangeBatch
        newBytes.add(firstPath, seed: 2, offset: 0, size: Size)
        newBytes.submitTo(ref files)
        Swag.require(newBytes.allHold())

        var writer: Cook.Cache
        writer.open(options)
        let admitted = writer.putLocal(Cook.Cache.fileName(cooker, second), bytes.toSlice())
        Swag.require(admitted == .Committed and writer.stats().evicted == 1 and not File.exists(firstPath))
        if backend == .Threads
        {
            let lane = files.lanes[0]
            let path = firstPath.toString()
            Threading.waitUntil("the idle lane releases the evicted pack", func|lane, path|()->bool
            {
                Sync.scopedLock(ref lane.mutex)
                if lane.running
                {
                    return false
                }

                for file in lane.files where file.name == path
                {
                    return false
                }
                return true
            })
        }

        var evicted: RangeBatch
        evicted.add(firstPath, seed: 2, offset: 0, size: Size)
        evicted.add(secondPath, seed: 1, offset: Size, size: Size)
        evicted.submitTo(ref files)
        Swag.require(evicted.reads[0].failed and evicted.holds(1))

        writer.remove(cooker, second)
        var removed: RangeBatch
        removed.add(secondPath, seed: 1, offset: Size, size: Size)
        removed.submitTo(ref files)
        Swag.require(removed.reads[0].failed)
    }
}

// Two holders of a load have one read and decode, but subsequent loads of the
// same range, including on another loader, need their own identity in the trace.
#test
{
    if Swag.jit()
    {
        return
    }

    let path = patternFile(13, 64)
    defer catch File.delete(path)
    var profile: ProfileSnapshot
    profile.durationMs = 600_000
    profile.collecting.store(Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks()))
    let copy = func(context: *Streaming.DecodeContext) { context.output.add(context.input) }
    for _ in 2
    {
        var files  = Streaming.FileSource.create({backend: .Threads, threads: 1})
        var loader = Streaming.Loader.create({})
        loader.profileCapture = ref profile
        let request = Streaming.RequestDesc{source: ref files, resource: path, size: 64, key: 1,
                                             profileAsset: "Shared source", decode: copy}
        let first = loader.request(request)
        let other = loader.request(request)
        loader.waitFor(first)
        loader.waitFor(other)
        Swag.require(loader.stats().coalesced == 1 and loader.data(first) == loader.data(other))
        loader.release(first)
        loader.release(other)

        let repeated = loader.request(request)
        loader.waitFor(repeated)
        Swag.require(holdsPattern(loader.data(repeated), seed: 13, offset: 0))
        loader.release(repeated)
    }

    var reads, decodes: Array!{u64}
    var trace: FrameTrace
    for ref span in profile.streaming where span.asset == "Shared source"
    {
        switch span.name
        {
        case "Read streamed asset": reads.add(span.loadId)
        case "Decode streamed asset": decodes.add(span.loadId)
        default: break
        }

        trace.addStreamingSpan(span)
    }

    Swag.require(reads.count == 4 and decodes.count == 4)
    for read, index in reads
    {
        Swag.require(read != 0)
        var matching = 0_u32
        for decode in decodes where decode == read
        {
            matching += 1
        }

        Swag.require(matching == 1)
        for previous in index
        {
            Swag.require(reads[previous] != read)
        }
    }

    let json = trace.toJson()
    for read in reads
    {
        let id = Format.toString("\"load_id\":\"%\"", read)
        Swag.require(json.contains(id.toString()))
    }
}
