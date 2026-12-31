#global public
#global namespace Cook

using Swag, Core

// Renderers may open separate caches on the same local directory. Its writers must
// see one byte count, and its readers contribute to one eviction order.
#[Swag.NoCopy]
internal struct LocalCacheDirectory
{
    owners:     u64
    writerId:   Guid128
    writer:     Mutex
    used:       u64                         // Pack and manifest bytes, guarded by `writer`.
    hits:       Mutex
    recentHits: HashTable!{String, Time.DateTime}
    watcher:   Directory.Watcher
    watchThread: Executor
    watchWork:   Work
}

private var localDirectoriesLock: Mutex
private var localDirectories: HashTable!{String, *LocalCacheDirectory}

internal func retainLocalDirectory(path: String)->*LocalCacheDirectory
{
    Sync.scopedLock(ref localDirectoriesLock)
    if let found = localDirectories.tryFind(path)
    {
        found.value.owners += 1
        return found.value
    }

    let result      = Memory.new!{LocalCacheDirectory}()
    result.owners   = 1
    result.writerId = Guid128.random()
    localDirectories.add(path, result)
    return result
}

internal func releaseLocalDirectory(path: String, local: *LocalCacheDirectory)
{
    scope
    {
        Sync.scopedLock(ref localDirectoriesLock)
        local.owners -= 1
        if local.owners
        {
            return
        }

        localDirectories.remove(path)
    }

    Memory.delete(local)
}

impl LocalCacheDirectory
{
    mtd opDrop()
    {
        .watcher.cancel()
        .watchWork.wait()
        .watchThread.close()
    }

    // Called with `writer` held. Keep the sidecar inode so all processes keep using the same
    // lock. A different owner must rescan before its first mutation, even after a crash.
    internal mtd lockWriter(directory: string)->File.FileStream fail
    {
        const WaitMs = 2000_u64
        try Directory.create(directory, true)
        .watchPacks(directory)
        let path = Path.combine(directory, ".prism-cook.lock")
        let start = monotonicMilliseconds()
        for
        {
            var file = try tryLockLocalWriter(path)
            if file.isOpen()
            {
                try .refreshUsage(directory, ref file)
                return #move file
            }

            if monotonicMilliseconds() - start >= WaitMs
            {
                fail Swag.SystemError{"the cook cache writer is busy"}
            }

            Threading.Thread.sleep(2_ms)
        }
    }

    mtd refreshUsage(directory: string, file: *File.FileStream) fail
    {
        var previous: [2] u64
        if (try file.readExact(Slice.asMutableBytes(previous))) and
           previous[0] == .writerId.words[0] and
           previous[1] == .writerId.words[1]
        {
            return
        }

        let files = try Directory.enumerateFiles(directory)
        .used = 0
        for result in files where Cache.isBudgetedFile(result.fullName)
        {
            .used += result.size
        }

        try file.seek(.Begin, 0)
        try file.writeAll(Slice.asBytes(.writerId.words))
    }

    mtd watchPacks(directory: string)
    {
        if Swag.jit() or .watchWork.isPending()
        {
            return
        }

        .watcher = catch Directory.watch(directory, {filter: .FileName})
        {
            return
        }

        if not .watchThread.isStarted()
        {
            .watchThread.start("Prism Cook Watch", .Background)
        }

        let local = me
        .watchWork.submit(func|local|() { local.watchChanges() }, executor: ref .watchThread)
    }

    mtd watchChanges()
    {
        for
        {
            let batch = catch .watcher.next()
            {
                return
            }

            switch batch.status
            {
            case .Cancelled:
                return

            case .Overflow:
                .retireRecentPacks()

            case .Changes:
                for change in batch.changes
                {
                    if change.kind == .Renamed and Path.extension(change.oldPath) == Cache.PackExtension
                    {
                        Streaming.retireCookFile(change.oldPath)
                    }

                    if (change.kind == .Removed or change.kind == .Renamed or change.kind == .Added) and
                       Path.extension(change.path) == Cache.PackExtension
                    {
                        Streaming.retireCookFile(change.path)
                    }
                }

            case .TimedOut:
                break
            }
        }
    }

    mtd retireRecentPacks()
    {
        var names: Array!{String}
        scope
        {
            Sync.scopedLock(ref .hits)
            for name in .recentHits
            {
                names.add(name)
            }
        }

        for name in names
        {
            Streaming.retireCookFile(Path.combine(.watcher.root, name.toString()))
        }
    }

    internal mtd forgetHit(name: string)
    {
        Sync.scopedLock(ref .hits)
        .recentHits.remove(name)
    }
}
