#global internal

using Core

private struct FileIndexStorage
{
    allocator:  maybe Swag.IAllocator
    references: s64 = 1
    index:      FileIndex.Index
}

// Readers keep a published index alive without holding the worker's scheduling lock.
private struct FileIndexSnapshot
{
    storage: maybe *FileIndexStorage
}

private impl FileIndexSnapshot
{
    func create(index: #move FileIndex.Index)->FileIndexSnapshot
    {
        let allocator = Swag.getContext().allocator
        let storage   = Memory.new!{FileIndexStorage}(allocator)
        storage.allocator = allocator
        storage.index     = #move index
        return {storage}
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
            Memory.delete(storage, storage.allocator)
        }
        .storage = null
    }
}

struct IndexStatus
{
    root: String
    pending: String
    error: String
    running: bool
    entries: u64
    failedDirectories: u64
    snapshot: bool
    namesOnly: bool
    paused: bool
    volumeMetadata: bool
}

struct SearchResults
{
    count: u64
    paths: Array!{String}
}

private struct IndexRequest
{
    path: String
    warm: bool
    refresh: bool
}

private struct IndexedLocation
{
    root: String
    volume: String
    snapshot: FileIndexSnapshot
    loaded: bool
    warmed: bool
    error: String
}

private struct FileIndexService
{
    mutex: Swag.Mutex
    changed: Swag.Condition
    queue: Array!{IndexRequest}
    locations: ArrayPtr!{IndexedLocation}
    selected: String
    pending: String
    realtime: u32
    started: bool
    stopping: bool
    worker: Swag.Task
    executor: Swag.Executor
}

private var g_FileIndexes: FileIndexService

// The Explorer suggests a path after presenting its filesystem listing.
func warmFileIndex(path: string)
{
    #static if WINDOWS
    {
        if not Env.isSandboxed()
        {
            g_FileIndexes.enqueue({path: String.from(path), warm: true})
        }
    }
}

func startFileIndex(root: string, refresh: bool) fail
{
    if not root.count
    {
        fail Errors.BadParameterError{"Indexing needs a folder or volume path"}
    }

    let absolute = try Path.absolute(root)
    if not Directory.exists(absolute)
    {
        fail Errors.BadParameterError{"Indexing needs an existing folder or volume"}
    }

    g_FileIndexes.enqueue({path: absolute, refresh: refresh})
}

func fileIndexStatus(root: string)->IndexStatus => g_FileIndexes.status(root)

func searchIndexedFiles(text: string, limit: u64, root: string)->SearchResults fail
{
    let snapshot = g_FileIndexes.snapshot(root)
    let storage  = snapshot.storage
    if not storage
    {
        fail Errors.BadParameterError{"Index a folder first"}
    }

    var ids: Array!{u32}
    var result = SearchResults{count: storage.index.search(text, ref ids, limit)}
    for id in ids
    {
        result.paths.add(storage.index.path(id))
    }
    return result
}

// A materialized realtime viewer holds one pause until its session is retired.
struct FileIndexPause
{
    private held: bool
}

impl FileIndexPause
{
    mtd acquire()
    {
        Swag.assert(not .held)
        .held = true
        g_FileIndexes.changeRealtime(1)
    }

    mtd opPostCopy()
    {
        if .held
        {
            g_FileIndexes.changeRealtime(1)
        }
    }

    mtd opDrop()
    {
        if .held
        {
            g_FileIndexes.changeRealtime(-1)
        }
    }
}

private impl FileIndexService
{
    mtd changeRealtime(delta: s32)
    {
        .mutex.lock()
        .realtime = cast(u32, cast(s32, .realtime) + delta)
        let resume = Swag.jit() and not .realtime and not .started and not .stopping and not .queue.isEmpty()
        if resume
        {
            .started = true
        }
        .mutex.unlock()
        .changed.wakeAll()
        if resume
        {
            .startWorker()
        }
    }

    mtd enqueue(request: #move IndexRequest)
    {
        .mutex.lock()
        if .stopping
        {
            .mutex.unlock()
            return
        }
        for queued in .queue where queued.warm and request.warm and Path.equals(queued.path, request.path)
        {
            .mutex.unlock()
            return
        }

        if not request.warm
        {
            .selected = request.path
        }

        .queue.add(#move request)
        let start = not .started
        .started = true
        .mutex.unlock()

        if start
        {
            .startWorker()
        }
        else
        {
            .changed.wake()
        }
    }

    mtd startWorker()
    {
        let service = me
        .executor.start("Scope File Index", .Background)
        .worker.submit(func|service|() { service.run() }, executor: ref .executor)
    }

    // Called with the scheduler lock held.
    mtd find(root: string)->maybe *IndexedLocation
    {
        for location in .locations where Path.equals(location!.root, root)
        {
            return location
        }
        return null
    }

    mtd snapshot(root: string)->FileIndexSnapshot
    {
        .mutex.lock()
        defer .mutex.unlock()
        let location = .find(root.count ? root : .selected.toString())
        return location?.snapshot orelse {}
    }

    mtd status(root: string)->IndexStatus
    {
        .mutex.lock()
        defer .mutex.unlock()
        let target = root.count ? root : .selected.toString()
        let location = .find(target)
        let storage  = location?.snapshot.storage orelse null
        let pending  = not .pending.isEmpty() and (not root.count or Path.equals(target, .pending))
        var queued: String
        for request in .queue where not root.count or Path.equals(request.path, root)
        {
            queued = request.path
            break
        }

        return {root: target,
                pending: pending ? .pending : queued,
                error: location?.error orelse String{},
                running: pending or not queued.isEmpty(),
                entries: storage?.index.count() orelse 0,
                failedDirectories: storage?.index.failures() orelse 0,
                snapshot: location?.loaded orelse false,
                namesOnly: storage?.index.isNamesOnly() orelse false,
                paused: .realtime != 0,
                volumeMetadata: storage?.index.usesVolumeMetadata() orelse false}
    }

    mtd nextRequest(result: *IndexRequest)->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        while not .stopping and (.queue.isEmpty() or .realtime != 0)
        {
            if Swag.jit()
            {
                .started = false
                return false
            }

            .changed.wait(ref .mutex)
        }

        if .stopping
        {
            return false
        }

        deref result = #move deref .queue.frontPtr()
        .queue.removeAtOrdered(0)
        .pending = result.path
        return true
    }

    mtd checkpoint(last: *u64)->bool
    {
        if Swag.jit()
        {
            return not Swag.isCancelled()
        }

        let now      = Time.monotonicMicroseconds()
        let deadline = now + Math.min((now - deref last) * 2, 20_000)
        .mutex.lock()
        defer .mutex.unlock()
        while not .stopping and not Swag.isCancelled()
        {
            if .realtime
            {
                .changed.wait(ref .mutex)
                continue
            }

            let current = Time.monotonicMicroseconds()
            if current >= deadline
            {
                deref last = current
                return true
            }
            discard .changed.waitFor(ref .mutex, cast(u32, (deadline - current + 999) / 1000))
        }
        return false
    }

    mtd run()
    {
        var request: IndexRequest
        while .nextRequest(ref request)
        {
            .index(ref request)
            .mutex.lock()
            .pending.clear()
            .mutex.unlock()
        }
    }

    mtd index(request: *const IndexRequest)
    {
        var last = Time.monotonicMicroseconds()
        let checkpoint = func|service = me, ref last|()->bool => service.checkpoint(ref last)
        if not checkpoint()
        {
            return
        }

        var volume: FileIndex.VolumeLocation
        if request.warm
        {
            var privacy = File.MountPrivacy.query(request.path)
            discard privacy.refresh()
            if privacy.privateMode
            {
                return
            }

            volume = FileIndex.volumeLocation(request.path)
        }
        let root = request.warm ? volume.root : request.path
        if root.isEmpty()
        {
            return
        }

        .mutex.lock()
        var location = .find(root)
        if not location
        {
            location = .locations.addNew()
            location.root = root
        }

        if request.warm and location.warmed and location.volume == volume.identity
        {
            if location.snapshot.storage
            {
                .selected = root
            }
            .mutex.unlock()
            return
        }
        // A mount path can be reused by another removable volume.
        var previous: FileIndexSnapshot
        let changedVolume = request.warm and not location.volume.isEmpty() and location.volume != volume.identity
        if changedVolume
        {
            previous = #move location.snapshot
            location.loaded = false
        }
        if request.warm
        {
            location.volume = volume.identity
        }
        location.warmed = true
        location.error.clear()
        .pending = root
        .mutex.unlock()
        previous = {}

        var index: FileIndex.Index
        let cache = catch FileIndexCache.path(root) orelse {}
        var progress: String
        if request.warm and cache.count
        {
            catch
            {
                try Directory.create(Path.directoryName(cache) orelse "", recurse: true)
                progress = Format.toString("%.mft-progress", cache)
            }
        }
        if not request.refresh and not changedVolume and cache.count
        {
            catch { try index.load(cache, checkpoint) }
            if index.count() and Path.equals(index.path(0), root)
            {
                if not checkpoint()
                {
                    return
                }
                let current = index.freshness() == .Current or (request.warm and index.tryRefreshVolumeNames(checkpoint))
                .publish(location, #move index, loaded: true)
                if current
                {
                    if progress.count
                    {
                        discard catch File.delete(progress)
                    }
                    return
                }
            }
            index = {}
        }

        if not index.tryVolumeNames(root, checkpoint, progress)
        {
            // Opening Explorer never starts a recursive fallback over a whole drive.
            if request.warm
            {
                .mutex.lock()
                if not .stopping
                {
                    location.error = "NTFS volume records are unavailable"
                    if .selected.isEmpty()
                    {
                        .selected = root
                    }
                }
                .mutex.unlock()
                return
            }

            if not checkpoint()
            {
                return
            }

            catch .scanDirectories(ref index, root, checkpoint) as error
            {
                .mutex.lock()
                location.error = Errors.message(error)
                .mutex.unlock()
                return
            }
        }

        if checkpoint()
        {
            if not index.failures()
            {
                catch
                {
                    try FileIndexCache.save(ref index, root, checkpoint)
                    if progress.count
                    {
                        discard catch File.delete(progress)
                    }
                }
            }
            if checkpoint()
            {
                .publish(location, #move index, loaded: false)
            }
        }
    }

    mtd publish(location: *IndexedLocation, index: #move FileIndex.Index, loaded: bool)
    {
        var snapshot = FileIndexSnapshot.create(#move index)
        var previous: FileIndexSnapshot
        .mutex.lock()
        previous = #move location.snapshot
        location.snapshot = #move snapshot
        location.loaded   = loaded
        .selected         = location.root
        .mutex.unlock()
    }

    func scanDirectories(index: *FileIndex.Index, root: string, checkpoint: FileIndex.Checkpoint) fail
    {
        try index.begin(root)
        var mounts: HashSet!{String}
        let drives = catch Directory.drives() orelse {}
        for ref drive in drives where drive.count > 1
        {
            mounts.add(String.from(drive.toString()[until drive.count - 1]))
        }

        let visit = func|ref mounts, root|(folder: string) => Path.equals(folder, root) or not mounts.contains(String.from(folder))
        while index.scanning() and checkpoint() and index.advance(visit)
        {
        }
    }

    mtd shutdown()
    {
        .mutex.lock()
        .stopping = true
        .mutex.unlock()
        .worker.cancel()
        .changed.wakeAll()
        .executor.close()
    }
}

#drop
{
    g_FileIndexes.shutdown()
}
