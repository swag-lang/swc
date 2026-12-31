#global public
#global namespace Cook

using Swag, Core

#[Swag.NoDoc]
impl CacheTier
{
    // Returns whether the tier is skipped after a timeout.
    mtd isOffline()->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .closeAt != 0 or .offlineUntil > monotonicMilliseconds()
    }

    mtd hasSeenSharedMount()->bool
    {
        Sync.scopedLock(ref .mutex)
        return .wasRemote
    }

    mtd observeSharedMount(remote: bool)
    {
        if remote
        {
            Sync.scopedLock(ref .mutex)
            .wasRemote = true
        }
    }

    // Skips the tier for `milliseconds`.
    mtd setOffline(milliseconds: u32)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .offlineUntil = monotonicMilliseconds() + milliseconds
        .sharedCopies.clear()
        .space.wakeAll()
    }

    // Demand reads have a lane of their own so an upload cannot delay the
    // lookup or the first visible pages of a scene.
    mtd post(job: *TierJob)
    {
        let reading = job.kind == .Find or job.kind == .Range
        let jobs = reading ? ref .readerJobs : ref .jobs
        let active = reading ? ref .readerRunning : ref .running
        scope
        {
            Sync.scopedLock(ref .mutex)
            jobs.add(job)
            if deref active
            {
                return
            }

            deref active = true
        }

        let work = reading ? ref .readerWork : ref .work
        let executor = reading ? ref .readerExecutor : ref .executor

        // The previous pass ends just after it cleared the active flag.
        work.wait()
        let tier = me
        work.submit(func|tier, reading|() { tier.drain(reading) }, .Background, executor)
    }

    // Runs one lane until it has no queued jobs.
    mtd drain(reading: bool)
        where ends any TierJob
    {
        let jobs = reading ? ref .readerJobs : ref .jobs
        let active = reading ? ref .readerRunning : ref .running
        for
        {
            var job: maybe *TierJob
            scope
            {
                Sync.scopedLock(ref .mutex)
                if jobs.isEmpty()
                {
                    deref active = false
                    return
                }

                job = jobs.front()
                jobs.removeAt(0)
            }

            let current = unwrap job
            if current.kind == .Range
            {
                .readRanges(current)
                Memory.delete(current)
                continue
            }

            if current.kind == .Find and .sharedReader.path == current.path
            {
                // A new lookup may observe an atomic replacement after a
                // damaged stream. Open the new inode on the next range.
                .sharedReader.path = {}
            }

            if Swag.jit()
            {
                let remote = Directory.isRemote(.path)
                .observeSharedMount(remote)
                if remote or not .hasSeenSharedMount()
                {
                    current.run(requireRemote: remote, directory: .path, journal: .sharedJournal)
                }
            }
            else
            {
                catch .runSharedJob(current)
            }

            if current.charge
            {
                current.upload = {}
                if current.written
                {
                    .confirmSharedCopy(Path.fileName(current.path) orelse "")
                }

                .mutex.lock()
                .queuedWrites -= 1
                .queuedBytes  -= current.charge
                if current.written
                {
                    .written += 1
                }
                else
                {
                    .writeFailures += 1
                }

                .space.wakeAll()
                .mutex.unlock()
            }

            current.mutex.lock()
            current.finished = true
            if current.abandoned
            {
                current.mutex.unlock()
                Memory.delete(current)
                continue
            }

            current.done.wakeAll()
            current.mutex.unlock()
        }
    }
}

#[Swag.NoDoc]
impl TierJob
{
    // Performs synchronous filesystem work in the process that owns the job.
    mtd run(requireRemote: bool, directory: string = "", journal: string = "", progress: maybe *AtomicValue!{u64} = null)
    {
        if .kind == .Write
        {
            // A cook after a shared miss also repairs a damaged result under the same key.
            let bytes = (unwrap .upload.get()).bytes.toSlice()
            if .compression == .None
            {
                catch writeReplacing(.path, bytes, requireRemote: requireRemote)
                {
                    return
                }
            }
            else
            {
                let codec = .compression
                let write = func|bytes, codec|(file: *File.FileStream) fail
                {
                    var writer: SharedPackWriter
                    try writer.open(file, codec, bytes.count)
                    var offset = 0_u64
                    while offset < bytes.count
                    {
                        let end = offset + Math.min(SharedBlockBytes, bytes.count - offset)
                        try writer.append(file, bytes[offset until end])
                        offset = end
                    }

                    try writer.finish(file)
                }

                catch publishSharedStage(.path, directory, journal, requireRemote, write)
                {
                    return
                }
            }

            .written = true
            return
        }

        if not File.exists(.path)
        {
            return
        }

        if .producer == 0
        {
            .bytes = catch File.readAllBytes(.path) orelse Array!{u8}{}
            .found = .bytes.count != 0
            return
        }

        if not .whole
        {
            let match = catch matchesSharedPack(.path, .producer, .key, progress)
            {
                return
            }
            .found = match.found
            .compressed = match.compressed
            return
        }

        catch .readSharedDownload()
        {
            return
        }

        .verifyPack()
    }

    private mtd readSharedDownload() fail
    {
        var reader = try SharedPackReader.open(.path)
        .compressed = reader.codec != .None
        if not .reserveSharedDownload(reader.size)
        {
            .limited = true
            return
        }

        while reader.remaining
        {
            let count = Math.min(SharedBlockBytes, reader.remaining)
            let offset = .bytes.count
            .bytes.resizeUninitialized(offset + count)
            try reader.readBlock(.bytes.toSlice()[offset to])
        }
    }

    internal mtd reserveSharedDownload(size: u64)->bool
    {
        let cache = unwrap .cache
        let limit = cache.options.localBudget
        if limit and size > limit
        {
            cache.noteWriteFailure(.CacheFull)
            return false
        }

        if let local = cache.copyTarget()
        {
            // A read can fall back to the share without evicting the current
            // scene's local data. Check staging headroom before holding a pack.
            let volume = catch Directory.volumeSpace(local.path) { return false }
            let reserve = cache.options.localFreeSpaceReserve
            if size > volume.available - Math.min(volume.available, reserve)
            {
                cache.noteWriteFailure(.CacheFull)
                return false
            }
        }

        .downloadMemory = cache.reserveCookMemory(size)
        if not .downloadMemory.hasValue()
        {
            return false
        }

        .bytes.reserve(size)
        return true
    }

    internal mtd verifyPack()
    {
        let index = catch Streaming.Pack.Index.parse(.bytes.toSlice()) orelse Streaming.Pack.Index{}
        if index.producer != .producer or index.key != .key
        {
            return
        }

        catch index.verify(.bytes.toSlice())
        {
            return
        }

        .found = true
    }
}
