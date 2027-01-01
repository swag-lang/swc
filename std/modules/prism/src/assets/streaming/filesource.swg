#global public
#global namespace Streaming

using Swag, Core

// How a [[Prism.Streaming.FileSource]] performs its reads.
enum FileSourceBackend
{
    Automatic     // The I/O ring of the system where it is available, else threads.
    Threads       // Blocking reads on I/O threads of the source's own.
    Ring          // The I/O ring of the system, `io_uring` on Linux; where it is unavailable, reads fail.
}

// Settings of a [[Prism.Streaming.FileSource]].
//
// `queueDepth` bounds the reads the ring keeps in flight; the system may round it up, and a depth
// it refuses (above 32768 entries on Linux) makes the ring unavailable.
//
// `direct` makes the ring read a range that starts on a 4 KiB boundary of its file, into a
// destination aligned the same way with room for the range rounded up to whole 4 KiB blocks,
// straight from the device into the destination (`O_DIRECT` on Linux): the page cache keeps no
// copy and the bytes are not copied from it, which suits data read once, such as the chunks of a
// [[Prism.Streaming.Pack.Source]], whose staging memory has that alignment. Other ranges, and files
// whose file system refuses direct reads, are read through the page cache.
struct FileSourceOptions
{
    public
    {
        backend:    FileSourceBackend = .Automatic     // How the reads are performed.
        threads:    u32     // I/O threads of the `Threads` backend; zero for one per eight processors, two at least.
        queueDepth: u32     // Entries of the ring, one of which waits for new work; zero for 16 per processor, 256 at least.
        direct:     bool          // Whether the ring reads aligned ranges past the page cache.
    }

    maxReadBytes: u64 = 1024 * 1024 * 1024     // Largest range of one ring operation; larger ones take several.
}

// Reads byte ranges of files, the resource name being the path.
//
// On Linux, the source submits each batch to an `io_uring` ring of its own and harvests the
// completions in batches, from one I/O thread that also opens the files; elsewhere, or where the
// kernel refuses the ring, it spreads each batch over a few I/O threads doing blocking reads.
// Either way no worker of the runtime pool blocks on the disk, completions are pushed in batches,
// and each thread keeps the files it read last open: a file replaced since is read anew only after
// [[reopen]] names it. It decompresses no codec. A range that
// passes the end of its file fails. The threads start with the first batch and stop when the
// source is destroyed, after the reads it was given.
#[Swag.NoCopy]
struct FileSource
{
    options:   FileSourceOptions
    ring:      maybe *FileRing
    ringError: String     // Why a required ring is unavailable.
    laneMutex: Mutex      // Protects lazy lane creation while another thread invalidates a file.
    lanes:     Array!{*FileLane}
    next:      AtomicValue!{u32}
    readsCookCache: bool
}

private var cookReadersLock: Mutex
private var cookReaders: Array!{*FileSource}

// Separate caches can use the same directory. Retire this path in every live cook reader.
internal func retireCookFile(path: string)
{
    Sync.scopedLock(ref cookReadersLock)
    for source in cookReaders
    {
        source.reopen(path)
    }
}

// One I/O thread of a [[Prism.Streaming.FileSource]] and the reads waiting for it.
#[Swag.NoDoc,
  Swag.NoCopy]
struct FileLane
{
    executor: Executor
    work:     Work
    mutex:    Mutex
    pending:  Array!{FileLaneRead}
    reopened: Array!{String}     // Files to open again before the next read, guarded by `mutex`.
    running:  bool
    files:    Array!{FileLaneFile}
}

// A read waiting on a [[Prism.Streaming.FileLane]], with the queue that receives it: batches of
// several owners, such as several pack sources, can share a lane.
#[Swag.NoDoc]
struct FileLaneRead
{
    read:        *Read
    completions: *CompletionQueue
}

#[Swag.NoDoc]
struct FileLaneFile
{
    name:   String
    stream: File.FileStream
}

impl FileSource
{
    // Creates a file source with `options`.
    //
    // The ring, when one is used, is created here; the threads start with the first batch.
    func create(options: FileSourceOptions = {})->FileSource
    {
        var result: #returntype
        result.options         = options
        result.options.threads    = options.threads ? options.threads : Hardware.processorShare(2, 8)
        result.options.queueDepth = options.queueDepth ? options.queueDepth : Math.min(Hardware.processorShare(16) * 16, 32768)     // The kernel refuses a longer ring.

        if options.backend == .Threads
        {
            return result
        }

        if Swag.jit()
        {
            result.ringError = "the I/O ring is unavailable: a compile-time run has no thread to drive it"
            return result
        }

        result.ring = catch FileRing.create(result.options) as e
        {
            result.ringError = Format.toString("the I/O ring is unavailable: %", Errors.message(e))
            return result
        }

        return result
    }

    // Stops the ring or the I/O threads once they have completed the reads they were given.
    mtd opDrop()
    {
        if .readsCookCache
        {
            Sync.scopedLock(ref cookReadersLock)
            for source, index in cookReaders where source == me
            {
                cookReaders.removeAt(index)
                break
            }
        }

        if let ring = .ring
        {
            Memory.delete(ring)
        }

        for lane in .lanes
        {
            lane.work.wait()
            lane.executor.close()
            Memory.delete(lane)
        }
    }

    // Called after this source has reached its final address, before it reads any cook packs.
    internal mtd readsCookPacks()
    {
        Sync.scopedLock(ref cookReadersLock)
        if not .readsCookCache
        {
            cookReaders.add(me)
            .readsCookCache = true
        }
    }

    // Makes the reads submitted from now on open the file `name` again, instead of reading the
    // file kept open under that name: a file another writer replaced, as a cache that publishes a
    // new file over an old one does, is then read as it is on disk. Reads already submitted may
    // read either file.
    mtd reopen(name: string)
    {
        if let ring = .ring
        {
            ring.reopen(name)
            return
        }

        .laneMutex.lock()
        defer .laneMutex.unlock()
        for lane in .lanes
        {
            lane.reopen(name)
        }
    }

    // Drops the cached handles at a scene boundary. Reads already in flight keep their handles.
    internal mtd reopenAll()
        => .reopen("")

    // Returns how the reads are performed: `Ring` or `Threads`, never `Automatic`.
    //
    // A source created for `Ring` where the ring is unavailable answers `Ring`, and fails its reads.
    mtd const backend()->FileSourceBackend
    {
        if .ring or .options.backend == .Ring
        {
            return .Ring
        }

        return .Threads
    }
}

impl ISource for FileSource
{
    mtd impl decompresses(_: Codec)->bool => false

    mtd impl submit(reads: [..] const (*Read), completions: *CompletionQueue)
    {
        if let ring = .ring
        {
            ring.post(reads, completions)
            return
        }

        if .options.backend == .Ring
        {
            for read in reads
            {
                read.setFailed(.ringError)
            }

            completions.push(reads)
            return
        }

        scope
        {
            .laneMutex.lock()
            defer .laneMutex.unlock()
            if not .lanes.count
            {
                for _ in .options.threads
                {
                    let lane = Memory.new!{FileLane}()
                    lane.executor.start("Prism File I/O", .Background)
                    .lanes.add(lane)
                }
            }
        }

        // Consecutive reads of one batch go to one lane, so a file read in ranges stays on one
        // thread and keeps its handle open.
        let share = (reads.count + .lanes.count - 1) / .lanes.count
        var first = 0_u64
        while first < reads.count
        {
            let last = Math.min(first + share, reads.count)
            let lane = .lanes[.next.add(1) % .lanes.count]
            lane.post(reads[first until last], completions)
            first = last
        }
    }
}

private impl FileLane
{
    // Retires an idle handle now. A running lane owns its handles until the end of its batch.
    mtd reopen(name: string)
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .running
        {
            .retire(name)
            return
        }

        if not .reopened.contains(name)
        {
            .reopened.add(String.from(name))
        }
    }

    mtd retire(name: string)
    {
        if not name.count
        {
            .files.clear()
            return
        }

        for i in .files.count where .files[i].name == name
        {
            .files.removeAtOrdered(i)
            break
        }
    }

    // Queues reads on the lane and wakes its thread when it sleeps.
    mtd post(reads: [..] const (*Read), completions: *CompletionQueue)
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for read in reads
            {
                .pending.add(FileLaneRead{read, completions})
            }

            if .running
            {
                return
            }

            .running = true
        }

        // The previous pass ends just after it cleared `running`.
        .work.wait()
        let lane = me
        .work.submit(func|lane|() { lane.drain() }, .Background, ref .executor)
    }

    const BatchBytes = 256 * 1024_u64
    const BatchReads = 32_u64

    // Reads until the queue is empty and publishes completed ranges before unrelated I/O.
    mtd drain()
    {
        for
        {
            var pending:  Array!{FileLaneRead}
            var reopened: Array!{String}
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                if .pending.isEmpty()
                {
                    for name in .reopened
                    {
                        .retire(name.toString())
                    }
                    .reopened.clear()
                    .running = false
                    return
                }

                pending  = #move .pending
                reopened = #move .reopened
            }

            for name in reopened
            {
                .retire(name.toString())
            }

            var batch: Array!{*Read}
            var bytes = 0_u64
            var mergedUntil = 0_u64
            for i in pending.count
            {
                let entry = pending[i]
                let read  = entry.read
                #static if #os == Swag.TargetOs.Linux
                {
                    if i >= mergedUntil and batch.isEmpty() and read.size < BatchBytes
                    {
                        mergedUntil = i + .readAdjacent(pending.toSlice()[i to])
                    }
                }

                if i >= mergedUntil
                {
                    .perform(read)
                }

                batch.add(read)
                bytes += read.size

                // Keep notifications batched for short ranges that advance through one file.
                if i + 1 < pending.count and
                   batch.count < BatchReads and
                   bytes < BatchBytes and
                   not read.failed
                {
                    let following = pending[i + 1]
                    let next      = following.read
                    if following.completions == entry.completions and
                       next.resource == read.resource and
                       next.offset >= read.offset and
                       next.offset - read.offset <= read.size and
                       next.size <= BatchBytes - bytes
                    {
                        continue
                    }
                }

                entry.completions.push(batch.toSlice())
                batch.clear()
                bytes = 0
            }
        }
    }

    #static if #os == Swag.TargetOs.Linux
    {
        // Reads a prefix directly into its separate destinations. A short read leaves
        // the first incomplete range and any that follow for the ordinary read path.
        mtd readAdjacent(pending: [..] const FileLaneRead)->u64
        {
            if pending.count < 2
            {
                return 0
            }

            let first = ref pending[0]
            let start = first.read.offset
            const MaxOffset = cast(u64, Swag.S64.Max)
            if start > MaxOffset
            {
                return 0
            }

            var bytes = 0_u64
            var count = 0_u64
            for entry in pending[until Math.min(pending.count, BatchReads)]
            {
                let read = entry.read
                if entry.completions != first.completions or read.resource != first.read.resource or
                   read.stampFile or read.transientFile or read.offset != start + bytes or
                   not read.size or read.size > read.destination.count or read.size > BatchBytes - bytes
                {
                    break
                }

                count += 1
                bytes += read.size
            }

            if count < 2 or bytes > MaxOffset - start
            {
                return 0
            }

            let stream = catch .open(first.read.resource, null) { return 0 }
            let fd = catch stream.nativeFileDescriptor() { return 0 }
            var vectors: [BatchReads] Linux.iovec
            var profiles: Array!{ReadProfile}
            for entry, index in pending[until count]
            {
                let read = entry.read
                vectors[index] = {cast(maybe [*] void, read.destination.buffer), read.size}
                if read.profileCapture
                {
                    let profile = read.beginProfile("Read streamed asset")
                    if profile.work.capture
                    {
                        profiles.add(profile)
                    }
                }
            }

            let ranges = vectors[until count]
            let received = Linux.preadv(fd, ranges.buffer, cast(s32, count), cast(s64, start))
            for ref profile in profiles
            {
                profile.finish()
            }

            if received <= 0
            {
                return 0
            }

            var remaining = cast(u64, received)
            var completed = 0_u64
            for vector in ranges
            {
                if remaining < vector.iov_len
                {
                    break
                }

                remaining -= vector.iov_len
                completed += 1
            }

            return completed
        }
    }

    // Reads one range into its destination.
    mtd perform(read: *Read)
    {
        let span = read.beginProfile("Read streamed asset")
        defer span.finish()
        var transient: File.FileStream
        let stream = catch .open(read.resource, (read.transientFile or read.stampFile) ? ref transient : null) as e
        {
            read.setFailed(Errors.message(e))
            return
        }

        read.observeFile(stream)
        let complete = catch stream.readExactAt(read.offset, read.destination[0 until read.size]) as e
        {
            read.setFailed(Errors.message(e))
            return
        }

        if not complete
        {
            read.setFailed("the range is outside the file")
        }
    }

    // Returns an open stream on `name`, keeping the last few open.
    mtd open(name: String, transient: maybe *File.FileStream)->*File.FileStream fail
    {
        if transient
        {
            deref transient = try File.open(name, .Open, .Read, .Read | .Delete)
            return transient
        }

        const Kept = 8_u64
        for ref file in .files where file.name == name
        {
            return ref file.stream
        }

        if .files.count == Kept
        {
            .files.removeAtOrdered(0)
        }

        var stream = try File.open(name, .Open, .Read, .Read | .Delete)
        .files.add(FileLaneFile{String.from(name), #move stream})
        return ref .files.backPtr().stream
    }
}
