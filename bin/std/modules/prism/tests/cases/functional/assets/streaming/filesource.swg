#global private

using Swag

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
        profile.durationMs = 10_000
        profile.collecting.store(monotonicTicksToNanoseconds(Time.monotonicTicks()))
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
        for 3000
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
