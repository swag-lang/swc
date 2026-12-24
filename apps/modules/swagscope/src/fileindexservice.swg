#global internal

using Core

private const IndexWorkSliceUs = 12_000_u64
private const IndexRestUs      = 4_000_u64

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

    mtd const retain()->FileIndexSnapshot
    {
        let storage = .storage
        if storage
        {
            Atomic.add(ref storage.references, 1)
        }

        return {storage}
    }

    mtd opDrop()
    {
        if let storage = .storage where Atomic.add(ref storage.references, -1) == 1
        {
            // The allocator lives in the block it frees.
            let allocator = storage.allocator
            Memory.delete(storage, allocator)
        }

        .storage = null
    }
}

struct IndexStatus
{
    root:              String
    pending:           String
    error:             String
    running:           bool
    entries:           u64
    failedDirectories: u64
    snapshot:          bool
    namesOnly:         bool
    paused:            bool
    volumeMetadata:    bool
    accessDenied:      bool
    stale:             bool
}

struct SearchResults
{
    count: u64
    paths: Array!{String}
}

struct IndexedFile
{
    path:      String
    directory: bool
}

struct IndexedFiles
{
    count: u64
    private groups: Array!{IndexedMatchGroup}
}

private struct IndexedMatchGroup
{
    snapshot: FileIndexSnapshot
    ids:      Array!{u32}
}

impl IndexedFiles
{
    mtd const readPage(offset, size: u64, entries: *Array!{IndexedFile})
        where ends entries
    {
        entries.clear()
        var skip = offset
        for ref group in .groups
        {
            if skip >= group.ids.count
            {
                skip -= group.ids.count
                continue
            }

            let index = ref group.snapshot.storage!.index
            let count = Math.min(group.ids.count - skip, size - entries.count)
            for id in group.ids.toSlice()[skip until skip + count]
            {
                entries.add({path: index.path(id), directory: index.entry(id).attributes.has(.Directory)})
            }

            if entries.count == size
            {
                return
            }

            skip = 0
        }
    }
}

private struct IndexRequest
{
    path:           String
    warm:           bool
    refresh:        bool
    monitor:        bool
    cacheChanged:   bool
    searchFallback: bool
}

private struct IndexedLocation
{
    root:            String
    volume:          String
    snapshot:        FileIndexSnapshot
    loaded:          bool
    warmed:          bool
    folderScanTried: bool
    accessDenied:    bool
    folderSizes:     ExplorerFolderSizes
    error:           String
    stamp:           FileIndex.JournalStamp
    checkAt:         u64
    saveAt:          u64
    stale:           bool
}

private struct FileIndexService
{
    mutex:     Swag.Mutex
    changed:   Swag.Condition
    queue:     Array!{IndexRequest}
    locations: ArrayPtr!{IndexedLocation}
    selected:  String
    pending:   String
    realtime:  u32
    started:   bool
    stopping:  bool
    revision:  u64
    folderSizeRevision: u64
    worker:    Swag.Task
    executor:  Swag.Executor
}

private var g_FileIndexes: FileIndexService

// The Explorer suggests a path after presenting its filesystem listing.
func warmFileIndex(path: string, cacheChanged = false, searchFallback = false)
{
    discard path
    discard cacheChanged
    discard searchFallback
    #static if WINDOWS
    {
        if not Env.isSandboxed()
        {
            g_FileIndexes.enqueue({path: String.from(path), warm: true, cacheChanged: cacheChanged, searchFallback: searchFallback})
        }
    }
}

// An explicit Lens query can read an existing snapshot even while indexing is paused.
func loadSearchCache(path: string)
{
    discard path
    #static if WINDOWS
    {
        if not path.count or Env.isSandboxed()
        {
            return
        }

        let volume = FileIndex.volumeLocation(path)
        if volume.root.isEmpty() or g_FileIndexes.snapshot(volume.root).storage
        {
            return
        }

        var index: FileIndex.Index
        if FileIndexCache.loadForSearch(ref index, volume.root, preferNames: true)
        {
            g_FileIndexes.seedSearchCache(ref volume, #move index)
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

func deniedFileIndexVolume()->String => g_FileIndexes.deniedVolume()

func fileIndexPaused()->bool
{
    g_FileIndexes.mutex.lock()
    defer g_FileIndexes.mutex.unlock()
    return g_FileIndexes.realtime != 0
}

func readIndexedVolumeMetadata(index: *FileIndex.Index, root: string)->bool
{
    var stamp: FileIndex.JournalStamp
    let snapshot = g_FileIndexes.snapshot(root, ref stamp)
    return snapshot.storage and index.tryVolumeMetadata(ref snapshot.storage.index, stamp)
}

func searchIndexedFiles(text: string, limit: u64, root: string)->SearchResults fail
{
    let snapshot = g_FileIndexes.snapshot(root)
    let storage  = snapshot.storage
    if not storage
    {
        fail Errors.BadParameterError{"Index a folder first"}
    }

    var ids: Array!{u32}
    let query  = FileSearchQuery.create(text)
    var result = SearchResults{count: query.search(ref storage.index, ref ids, limit)}
    for id in ids
    {
        result.paths.add(storage.index.path(id))
    }

    return result
}

func fileIndexRevision()->u64
{
    g_FileIndexes.mutex.lock()
    defer g_FileIndexes.mutex.unlock()
    return g_FileIndexes.revision
}

func refreshIndexedFolderSizes(folder: string, entries: [..] ExplorerEntry, revision: *u64)->bool
{
    g_FileIndexes.mutex.lock()
    defer g_FileIndexes.mutex.unlock()
    if deref revision == g_FileIndexes.folderSizeRevision
    {
        return false
    }

    deref revision = g_FileIndexes.folderSizeRevision

    var match: maybe *const ExplorerFolderSizes
    for location in g_FileIndexes.locations
    {
        let sizes = ref location!.folderSizes
        if sizes.root.count > (match?.root.count orelse 0) and containsIndexedRoot(sizes.root, folder)
        {
            match = sizes
        }
    }

    if match
    {
        return match.apply(folder, entries)
    }

    let empty: ExplorerFolderSizes
    return empty.apply(folder, entries)
}

func hasPublishedFileIndex()->bool
{
    g_FileIndexes.mutex.lock()
    defer g_FileIndexes.mutex.unlock()
    for location in g_FileIndexes.locations where location!.snapshot.storage
    {
        return true
    }

    return false
}

func findPublishedFiles(text: string)->IndexedFiles
{
    var roots = g_FileIndexes.publishedRoots()
    let query = FileSearchQuery.create(text)
    if not query.folders().isEmpty()
    {
        // A covering index can show the folder before a separate index of one of its subfolders.
        roots.sort(func(a, b) => a.count <=> b.count)
    }

    var result:     #returntype
    var seen:       HashSet!{String}
    var childRoots: Array!{string}
    for root, index in roots
    {
        let rootPath = root.toString()
        var snapshot = g_FileIndexes.snapshot(rootPath)
        let storage  = snapshot.storage
        if not storage
        {
            continue
        }

        childRoots.clear()
        var hasParent: bool
        for other, otherIndex in roots where otherIndex != index
        {
            let otherPath = other.toString()
            if containsIndexedRoot(otherPath, rootPath)
            {
                hasParent = true
                break
            }

            if containsIndexedRoot(rootPath, otherPath)
            {
                childRoots.add(otherPath)
            }
        }

        // Keep only identifiers for paging. Paths are needed here only to deduplicate overlapping indexes.
        let overlaps = hasParent or not childRoots.isEmpty()
        var ids: Array!{u32}
        discard query.search(ref storage.index, ref ids, Swag.U64.Max)
        if overlaps
        {
            var kept: u64
            for id in ids
            {
                if Swag.isCancelled()
                {
                    return result
                }

                let path   = storage.index.path(id)
                var shared = hasParent
                if not shared
                {
                    for child in childRoots where containsIndexedRoot(child, path)
                    {
                        shared = true
                        break
                    }
                }

                if shared
                {
                    let key      = WINDOWS ? path.toUpper(.Unicode) : path
                    let previous = seen.count
                    seen.add(key)
                    if seen.count == previous
                    {
                        continue
                    }
                }

                ids[kept] = id
                kept      += 1
            }

            ids.resize(kept)
        }

        if not ids.isEmpty()
        {
            result.count += ids.count
            result.groups.add({snapshot: #move snapshot, ids: #move ids})
        }
    }

    return result
}

private func containsIndexedRoot(root, path: string)->bool
{
    var current = path
    while current.count
    {
        if Path.equals(root, current)
        {
            return true
        }

        let parent = Path.directoryName(current) orelse ""
        if parent == current
        {
            break
        }

        current = parent
    }

    return false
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

        for queued in .queue where queued.warm and
                                   request.warm and
                                   queued.cacheChanged == request.cacheChanged and
                                   queued.searchFallback == request.searchFallback and
                                   Path.equals(queued.path, request.path)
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

    mtd snapshot(root: string, stamp: maybe *FileIndex.JournalStamp = null)->FileIndexSnapshot
    {
        .mutex.lock()
        defer .mutex.unlock()
        let location = .find(root.count ? root : .selected.toString())
        if not location
        {
            return {}
        }

        if stamp
        {
            if location.stale
            {
                return {}
            }

            deref stamp = location.stamp
        }

        return location.snapshot.retain()
    }

    mtd seedSearchCache(volume: *const FileIndex.VolumeLocation, index: #move FileIndex.Index)
    {
        var snapshot = FileIndexSnapshot.create(#move index)
        .mutex.lock()
        defer .mutex.unlock()
        if .stopping
        {
            return
        }

        var location = .find(volume.root)
        if not location
        {
            location        = .locations.addNew()
            location.root   = volume.root
            location.volume = volume.identity
        }

        if not location.snapshot.storage and (location.volume.isEmpty() or location.volume == volume.identity)
        {
            location.volume   = volume.identity
            location.snapshot = #move snapshot
            location.loaded   = true
            location.stale    = true
            .revision         += 1
        }
    }

    mtd publishedRoots()->Array!{String}
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result: #returntype
        for location in .locations where location!.snapshot.storage
        {
            result.addBorrowed(ref location.root)
        }

        return result
    }

    mtd deniedVolume()->String
    {
        .mutex.lock()
        defer .mutex.unlock()
        for location in .locations where location!.accessDenied
        {
            return location.root
        }

        return {}
    }

    mtd status(root: string)->IndexStatus
    {
        .mutex.lock()
        defer .mutex.unlock()
        let target   = root.count ? root : .selected.toString()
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
                volumeMetadata: storage?.index.usesVolumeMetadata() orelse false,
                accessDenied: location?.accessDenied orelse false,
                stale: location?.stale orelse false}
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

            if .realtime
            {
                .changed.wait(ref .mutex)
                continue
            }

            var watching: bool
            let now = Time.monotonicMicroseconds()
            for location in .locations where location!.checkAt
            {
                watching = true
                if location.checkAt <= now
                {
                    deref result = {path: location.root, warm: true, monitor: true}
                    return true
                }
            }

            if watching
            {
                discard .changed.waitFor(ref .mutex, 250)
            }
            else
            {
                .changed.wait(ref .mutex)
            }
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

    mtd checkpoint(workUntil: *u64)->bool
    {
        if Swag.jit()
        {
            return not Swag.isCancelled()
        }

        // Check for pause and cancellation at every boundary, but yield once per time slice.
        // A timed wait at every boundary lets the system timer dominate small batches.
        var resumeAt: u64
        .mutex.lock()
        defer .mutex.unlock()
        while not .stopping and not Swag.isCancelled()
        {
            if .realtime
            {
                .changed.wait(ref .mutex)
                deref workUntil = 0
                resumeAt        = 0
                continue
            }

            let current = Time.monotonicMicroseconds()
            if not deref workUntil or (resumeAt and current >= resumeAt)
            {
                deref workUntil = current + IndexWorkSliceUs
                return true
            }

            if current < deref workUntil
            {
                return true
            }

            if not resumeAt
            {
                resumeAt = current + IndexRestUs
            }

            discard .changed.waitFor(ref .mutex, cast(u32, (resumeAt - current + 999) / 1000))
        }

        return false
    }

    mtd run()
    {
        var request: IndexRequest
        while .nextRequest(ref request)
        {
            if request.monitor
            {
                .monitor(request.path)
            }
            else
            {
                .index(ref request)
            }

            .mutex.lock()
            .pending.clear()
            .mutex.unlock()
        }
    }

    mtd monitor(root: string)
    {
        var privacy = File.MountPrivacy.query(root)
        discard privacy.refresh()
        .mutex.lock()
        let location = unwrap .find(root)
        let snapshot = location.snapshot.retain()
        let stale    = location.stale
        let stamp    = location.stamp
        if privacy.privateMode
        {
            location.checkAt = 0
        }

        .mutex.unlock()
        if privacy.privateMode or not snapshot.storage
        {
            return
        }

        var workUntil: u64
        let checkpoint = func|service = me, ref workUntil|()->bool => service.checkpoint(ref workUntil)
        if not stale and .reconcileNames(location, root, ref snapshot, stamp, checkpoint)
        {
            return
        }

        if not checkpoint()
        {
            return
        }

        .mutex.lock()
        location.stale   = true
        location.checkAt = Time.monotonicMicroseconds() + 5_000_000
        .mutex.unlock()
        let rebuild = IndexRequest{path: root, warm: true, refresh: true, monitor: true}
        .index(ref rebuild)
    }

    mtd reconcileNames(location: *IndexedLocation, root: string, snapshot: *const FileIndexSnapshot, publishedStamp: FileIndex.JournalStamp, checkpoint: FileIndex.Checkpoint)->bool
    {
        var stamp  = publishedStamp
        var replacement: FileIndex.Index
        let replay = snapshot.storage!.index.replayVolumeNames(ref stamp, ref replacement, checkpoint)
        if not checkpoint()
        {
            return false
        }

        switch #complete replay
        {
        case .Current:
            .mutex.lock()
            location.stamp   = stamp
            location.stale   = false
            location.checkAt = Time.monotonicMicroseconds() + 250_000
            .mutex.unlock()
            return true

        case .Updated:
            let save = Time.monotonicMicroseconds() >= location.saveAt
            .publish(location, #move replacement, loaded: false, select: false)
            if save
            {
                let updated = .snapshot(root)
                if updated.storage
                {
                    catch FileIndexCache.save(ref updated.storage.index, root, checkpoint) {}
                }

                location.saveAt = Time.monotonicMicroseconds() + 60_000_000
            }

            return true

        case .Rebuild:
            return false
        }
    }

    mtd index(request: *const IndexRequest)
    {
        var workUntil: u64
        let checkpoint = func|service = me, ref workUntil|()->bool => service.checkpoint(ref workUntil)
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

        let root = request.warm and not request.cacheChanged ? volume.root : request.path
        if root.isEmpty()
        {
            return
        }

        .mutex.lock()
        var location = .find(root)
        if not location
        {
            location      = .locations.addNew()
            location.root = root
        }

        let sameVolume   = location.warmed and location.volume == volume.identity
        let alreadyNames = location.snapshot.storage?.index.isNamesOnly() orelse false
        let needFallback = request.searchFallback and not alreadyNames and not location.folderScanTried
        if request.warm and
           not request.refresh and
           sameVolume and
           not request.cacheChanged and
           not needFallback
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
            previous                 = #move location.snapshot
            location.loaded          = false
            location.folderScanTried = false
            location.accessDenied    = false
            location.folderSizes     = {}
            .revision                += 1
            .folderSizeRevision      += 1
        }

        if request.warm
        {
            location.volume = volume.identity
        }

        location.warmed = location.warmed or not request.cacheChanged
        location.error.clear()
        .pending = root
        .mutex.unlock()
        previous = {}

        var index: FileIndex.Index
        if request.cacheChanged and alreadyNames and not changedVolume
        {
            if FileIndexCache.loadForSizes(ref index, root, checkpoint)
            {
                .publishSizes(location, ref index, checkpoint)
            }

            return
        }

        var progress: String
        if request.warm and not request.cacheChanged
        {
            catch
            {
                let path = try FileIndexCache.volumeProgressPath(root)
                if path.count
                {
                    try Directory.create(Path.directoryName(path) orelse "", recurse: true)
                    progress = path
                }
            }
        }

        if not request.refresh and
           not changedVolume and
           FileIndexCache.loadForSearch(ref index, root, request.warm, checkpoint)
        {
            if not checkpoint()
            {
                return
            }

            let namesOnly = index.isNamesOnly()
            let current   = not index.scanning() and index.freshness() == .Current
            let stamp     = index.journalStamp()
            .mutex.lock()
            location.stale = request.warm and not current
            .mutex.unlock()
            .publish(location, #move index, loaded: true)
            if not namesOnly or location.folderSizes.root.isEmpty()
            {
                let cached = .snapshot(root)
                if cached.storage and not namesOnly
                {
                    .publishSizes(location, ref cached.storage.index, checkpoint)
                }
                else if FileIndexCache.loadForSizes(ref index, root, checkpoint)
                {
                    .publishSizes(location, ref index, checkpoint)
                }
            }

            if current and (not request.warm or namesOnly)
            {
                if progress.count
                {
                    discard catch File.delete(progress)
                }

                return
            }

            if request.warm and namesOnly
            {
                let cached = .snapshot(root)
                if cached.storage and .reconcileNames(location, root, ref cached, stamp, checkpoint)
                {
                    if progress.count
                    {
                        discard catch File.delete(progress)
                    }

                    return
                }
            }
        }

        index = {}
        if request.cacheChanged
        {
            return
        }

        if not checkpoint()
        {
            return
        }

        var folderCache: String
        var denied:      bool
        let enumerated = index.tryVolumeNames(root, checkpoint, progress, ref denied)
        .mutex.lock()
        if location.accessDenied != denied
        {
            location.accessDenied = denied
            .revision += 1
        }

        .mutex.unlock()
        if not enumerated
        {
            let retained = .snapshot(root)
            if request.searchFallback and retained.storage and not retained.storage.index.scanning()
            {
                return
            }

            // A plain Explorer visit does not start a recursive fallback over the drive.
            if request.warm and not request.searchFallback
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

            if request.searchFallback
            {
                location.folderScanTried = true
                folderCache = catch FileIndexCache.folderSearchPath(root) orelse {}
                if folderCache.count and not changedVolume
                {
                    catch { try FileIndexCache.load(ref index, folderCache, checkpoint) }
                    if index.count() and Path.equals(index.path(0), root) and not index.scanning()
                    {
                        .publishSizes(location, ref index, checkpoint)
                        .publish(location, #move index, loaded: true)
                        return
                    }
                }
            }

            let minimumPublish = request.searchFallback ? retained.storage?.index.count() orelse 0 : 0
            catch .scanDirectories(ref index, root, checkpoint, location, folderCache, minimumPublish) as error
            {
                .mutex.lock()
                location.error = Errors.message(error)
                .mutex.unlock()
                return
            }
        }

        if checkpoint()
        {
            let save = folderCache.count != 0 or not index.failures() or index.usesVolumeMetadata()
            .publish(location, #move index, loaded: false, select: not request.monitor)
            let published = .snapshot(root)
            if published.storage
            {
                .publishSizes(location, ref published.storage.index, checkpoint)
            }

            if save
            {
                if published.storage
                {
                    catch
                    {
                        if folderCache.count
                        {
                            try FileIndexCache.saveFolderSearch(ref published.storage.index, folderCache, checkpoint)
                        }
                        else
                        {
                            try FileIndexCache.save(ref published.storage.index, root, checkpoint)
                        }

                        if progress.count
                        {
                            discard catch File.delete(progress)
                        }
                    }
                }
            }
        }
    }

    mtd publishSizes(location: *IndexedLocation, index: *const FileIndex.Index, checkpoint: FileIndex.Checkpoint)
    {
        var sizes = ExplorerFolderSizes.build(index, checkpoint)
        if sizes.root.isEmpty()
        {
            return
        }

        var previous: ExplorerFolderSizes
        .mutex.lock()
        previous = #move location.folderSizes
        location.folderSizes = #move sizes
        .folderSizeRevision  += 1
        .mutex.unlock()
    }

    mtd publish(location: *IndexedLocation, index: #move FileIndex.Index, loaded: bool, select = true)
    {
        var snapshot = FileIndexSnapshot.create(#move index)
        var previous: FileIndexSnapshot
        .mutex.lock()
        previous          = #move location.snapshot
        location.snapshot = #move snapshot
        .revision         += 1
        location.loaded   = loaded
        if select
        {
            .selected = location.root
        }

        if not loaded
        {
            location.stale = false
        }

        let storage = location.snapshot.storage
        location.checkAt = 0
        if location.volume.count and storage and storage.index.isNamesOnly()
        {
            location.stamp   = storage.index.journalStamp()
            location.checkAt = Time.monotonicMicroseconds() + 250_000
            if not location.saveAt
            {
                location.saveAt = Time.monotonicMicroseconds() + 60_000_000
            }
        }

        .mutex.unlock()
    }

    mtd scanDirectories(index: *FileIndex.Index, root: string, checkpoint: FileIndex.Checkpoint, location: *IndexedLocation, folderCache: string, minimumPublish: u64) fail
    {
        if not index.scanning() or not Path.equals(index.path(0), root)
        {
            try index.begin(root)
        }

        var mounts: HashSet!{String}
        let drives = catch Directory.drives() orelse {}
        for ref drive in drives where drive.count > 1
        {
            mounts.add(String.from(drive.toString()[until drive.count - 1]))
        }

        let visit          = func|ref mounts, root|(folder: string) => Path.equals(folder, root) or not mounts.contains(String.from(folder))
        var nextPublish    = Time.monotonicMicroseconds() + 120_000
        var nextCheckpoint = Time.monotonicMicroseconds() + 15_000_000
        var publishedCount = Math.max(index.count(), minimumPublish)
        while index.scanning() and checkpoint() and index.advance(visit)
        {
            let now = Time.monotonicMicroseconds()
            if index.count() > publishedCount and now >= nextPublish
            {
                publishedCount = index.count()
                var partial = deref index
                .publish(location, #move partial, loaded: false)

                // Large snapshots cost more to clone. Leave progressively more room for scanning.
                nextPublish = now + Math.max(750_000_u64, (Time.monotonicMicroseconds() - now) * 8)
            }

            if folderCache.count and now >= nextCheckpoint
            {
                if index.count() >= minimumPublish
                {
                    .publishSizes(location, index, checkpoint)
                }

                catch { try FileIndexCache.saveFolderSearch(index, folderCache, checkpoint) }
                nextCheckpoint = Time.monotonicMicroseconds() + 30_000_000
            }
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
