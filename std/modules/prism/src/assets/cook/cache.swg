#global public
#global namespace Cook

using Swag, Core

internal const TextureMip0CookerName = "prism-texture-mip0"
internal const TextureMipsCookerName = "prism-texture-mips"
internal const DefaultLocalFreeSpaceReserve = 256 * 1024 * 1024_u64

// What a [[Prism.Cook.Cache]] may do with a tier.
enum TierAccess
{
    Read          // Results are looked up, never written.
    Write         // Results are written, never looked up.
    ReadWrite     // Results are looked up and written.
}

// One directory a [[Prism.Cook.Cache]] keeps results in.
struct Tier
{
    public
    {
        path:   string     = ""             // Directory of the results.
        access: TierAccess = .ReadWrite     // What the cache does with it.
        shared: bool     // Whether other machines use it too, as a directory on a network volume.
        compression: SharedCompression = .None // Format of new shared packs. Ignored for local tiers.
    }
}

// Settings of a [[Prism.Cook.Cache]].
struct CacheOptions
{
    public
    {
        tiers:         [..] const Tier = []     // Where results are kept, looked up in order; none keeps nothing.
        cookMemoryBudget: u64 = DefaultMemoryBudget // CPU cook workspace. The smallest budget of active asset cooks bounds their aggregate. Zero admits no asset work.
        localBudget:   u64  = 0                 // Optional ceiling in bytes for packs and manifests per writable local tier. Zero uses the free-space policy alone.
        sharedTimeout: u32  = 2000              // Milliseconds a lookup waits for a shared tier before it counts as a miss.
        sharedRetry:   u32  = 30_000            // Milliseconds a shared tier is skipped after it timed out.
        copyShared:    bool = true              // Whether a result found in a shared tier is copied to the first writable local one, rather than read where it is.
        verifySources: bool                     // Whether every input is hashed each time, rather than trusted to the source index while its file is unchanged.
        racyWindow:    u32  = 2000              // Milliseconds a source must be older than for its digest to be remembered (the precision of write times).
        localFreeSpaceReserve: u64 = DefaultLocalFreeSpaceReserve // Minimum free bytes to leave on the volume when publishing to a local tier. Zero reserves no space.
    }

    // Device shader compilation is a prerequisite of asset work. Its own
    // cache budget must not await the asset whose draw needs the compiler.
    internal devicePrerequisite: bool
}

// Counters of a [[Prism.Cook.Cache]].
struct CacheStats
{
    public
    {
        localHits:       u64     // Lookups found in a local tier.
        sharedHits:      u64     // Lookups found in a shared tier.
        misses:          u64     // Lookups found nowhere.
        damaged:         u64     // Files found damaged, cut or of another producer, and treated as misses.
        published:       u64     // Results written to a local tier.
        localWriteFailures: u64  // Local writes refused by the budget or the filesystem.
        localCacheFull:     u64  // Of those, writes refused for lack of space.
        cookMemoryReserved: u64  // Estimated bytes admitted in the shared CPU cooking budget.
        cookMemoryPeak:     u64  // Highest reservation total since the cache opened.
        otherCookLimited:   u64  // Other asset cooks or pack assemblies refused by the CPU budget.
        sharedWriteSkipped: u64  // Shared publications dropped when their writer could not make progress.
        textureCookLimited: u64  // Texture cooks that exceeded available CPU memory.
        textureCacheLimited: u64 // Textures delivered at reduced resolution because the full pack cannot fit.
        meshCookLimited:    u64  // Mesh cooks that could not build their requested detail within the CPU budget.
        sharedPublished: u64     // Results successfully committed to a shared tier.
        sharedTimeouts:  u64     // Shared lookups that did not answer in time.
        evicted:         u64     // Files evicted from local tiers.
        evictedBytes:    u64     // Bytes of them.
        sources:         SourceIndexStats     // Counters of the source index.
        sharedWriteFailures: u64 // Shared publications refused by the filesystem.
    }
}

// Where a lookup found a result.
struct Lookup
{
    public
    {
        key:  Key              // Key the lookup searched for.
        path: String           // File of the result; empty for a miss.
        tier: u32 = NoTier     // Tier of the file.
    }
}

impl Lookup
{
    // The tier of a miss.
    const NoTier = Swag.U32.Max

    // Returns whether the result was found.
    mtd const isHit()->bool => .path.count != 0

    // Returns the bytes [[Prism.Cook.Cache.requestLookup]] delivers for this lookup.
    mtd const encode()->Array!{u8}
    {
        var result: #returntype
        appendValue(ref result, .key)
        appendValue(ref result, .tier)
        result.add(.path.toSlice())
        return result
    }

    // Parses the data of a request of [[Prism.Cook.Cache.requestLookup]].
    func decode(data: [..] const u8)->Lookup fail
    {
        var reader = ByteReader{bytes: data}
        var result: #returntype
        result.key  = try reader.value!{Key}()
        result.tier = try reader.value!{u32}()
        result.path = String.from(cast(string, data[reader.offset to]))
        return result
    }
}

// The lookup of a streamed mesh also identifies each range it will read on a miss.
internal struct StreamedLookup
{
    lookup:  Lookup
    digests: Array!{Hash.Md5.Digest}
}

internal impl StreamedLookup
{
    func decode(data: [..] const u8)->StreamedLookup fail
    {
        var reader = ByteReader{bytes: data}
        var result: #returntype
        for try reader.value!{u32}()
        {
            result.digests.add(try reader.value!{Hash.Md5.Digest}())
        }

        result.lookup = try Lookup.decode(data[reader.offset to])
        return result
    }
}

// One result kept in a tier, as [[Prism.Cook.Cache.entries]] lists it.
struct CacheEntry
{
    public
    {
        path:    String            // File of the result.
        cooker:  String            // Name of its cooker.
        key:     Key               // Key of its content.
        size:    u64               // Bytes of the file.
        lastUse: Time.DateTime     // Last time it was written or found, in a local tier.
    }
}

/*
Keeps cooked results in tiers of directories, finds them by key, and remembers the content of the
source files.

Each result is a pack ([[Prism.Streaming.Pack.Writer]]) named `<cooker>-<key>.swagpack`, written by
a [[Prism.Cook.Cooker]] whose identity is the pack's producer and whose key gives the pack's key.
A lookup tries the tiers in order: a local tier answers from its directory; a shared tier, on a
network volume that other machines fill, answers within [[Prism.Cook.CacheOptions.sharedTimeout]]
or counts as a miss, and is then skipped for a while, so that a slow or unreachable volume never
blocks its caller for long. A result found in a shared tier is checked whole, then copied to the
first writable local tier. Standard packs can also be read where they are. A file is found only
when its header, version, index, producer, key and size are right. A copy also checks every chunk.
A damaged, cut or foreign file is a miss.

[[Prism.Cook.Cache.publish]] writes a result to every writable local tier, then, in the background,
to every writable shared tier. Each write goes to a temporary file of the same directory renamed
over the final name, so no reader sees a file partly written, and two machines or threads that
publish the same key write the same pack contents. Shared tiers can use
[[Prism.Cook.Tier.compression]] to store those contents in a smaller file. Local
tiers leave [[Prism.Cook.CacheOptions.localFreeSpaceReserve]] bytes free on their volume by
default. [[Prism.Cook.CacheOptions.localBudget]] can also set a fixed ceiling. A publication
that needs room may evict older results. The renderer's texture and mesh streaming lookups record
every hit in memory and refresh its timestamp on disk when it is at least ten minutes old.
Shared tiers are never evicted.

Cooking is asynchronous through a [[Prism.Streaming.Loader]]: [[Prism.Cook.Cache.requestLookup]]
computes the key of a recipe and finds its result on loader workers, hashing on those workers the
inputs the source index does not know, read through the loader's source in batches. The owner
then reads the result, or cooks it in the decode of a loader request keyed by the result's key,
so that identical cooks in flight run once, by priority, and stop if their last holder releases
them. Renderer cooks queue finished packs on a bounded background writer and make the drawable
payload available while the pack is being written. Paged meshes wait for a readable local pack
before fetching finer cuts from it. [[Prism.Cook.Graph]] cooks a hierarchy of assets through the
same cache.

A cache is opened in place, must not move once open, and must outlive the requests and graphs
that use it. It is safe to use from several threads.

```swag
let tiers: [1] Cook.Tier = [{path: "cooked"}]
var cache: Cook.Cache
cache.open({tiers: tiers})
let cooker = Cook.Cooker{name: "upper", version: 1}

var recipe = Cook.Recipe.create(cooker)
recipe.addInput("notes.txt")
let key = try cache.keyOf(recipe)
if not cache.lookup(cooker, key).isHit()
{
    let notes  = try File.readAllText("notes.txt")
    let text   = notes.toUpper()
    var writer = Streaming.Pack.Writer.create(cooker.producer(), key.value64())
    let parts: [1] [..] const u8 = [text.toSlice()]
    writer.add(kind: 1, name: "text", parts: parts)
    cache.publish(cooker, key, writer.finish().toSlice())
}
```
*/
#[Swag.NoCopy]
struct Cache
{
    options:          CacheOptions
    tiers:            Array!{*CacheTier}
    sources:          SourceIndex
    mutex:            Mutex
    counters:         CacheStats
    cookers:          HashTable!{String, u32}     // Version of each registered cooker.
    cookMemoryChange: Condition
    cookMemoryRevision: AtomicValue!{u64}
    writes:           PackWrites
    beforeLocalWrite: maybe func||(name: string)     // Test seam for a slow or suspended local tier.

    internal temporaryDirectory: String     // Private to this cache, removed once the workers have stopped.
}

#[Swag.NoDoc]
#[Swag.NoCopy]
struct CacheTier
{
    path:       String
    access:     TierAccess
    shared:     bool
    compression: SharedCompression
    local:      maybe *LocalCacheDirectory

    // A shared tier orders its jobs on a dedicated executor.
    executor:     Executor
    work:         Work
    mutex:        Mutex
    space:        Condition
    jobs:         Array!{*TierJob}
    running:      bool
    offlineUntil: u64     // Ticks of the monotonic clock until which the tier is skipped.
    queuedWrites: u64     // Streaming writes charged to this tier, including its current write.
    queuedBytes:  u64
    written:      u64
    writeFailures: u64
    skippedWrites: u64
    wasRemote:     bool    // The worker has seen a remote mount at this path.
    sharedJournal: String
    closeAt:       u64     // Zero while the cache accepts shared work. Guarded by mutex.
}

// Renderers may open separate caches on the same local directory. Its writers must
// see one byte count, and its readers contribute to one eviction order.
#[Swag.NoCopy]
private struct LocalCacheDirectory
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

private func retainLocalDirectory(path: String)->*LocalCacheDirectory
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

private func releaseLocalDirectory(path: String, local: *LocalCacheDirectory)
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

private impl LocalCacheDirectory
{
    mtd opDrop()
    {
        .watcher.cancel()
        .watchWork.wait()
        .watchThread.close()
    }

    // Called with `writer` held. Keep the sidecar inode so all processes keep using the same
    // lock. A different owner must rescan before its first mutation, even after a crash.
    mtd lockWriter(directory: string)->File.FileStream fail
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
           previous[0] == .writerId.words[0] and previous[1] == .writerId.words[1]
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

    mtd forgetHit(name: string)
    {
        Sync.scopedLock(ref .hits)
        .recentHits.remove(name)
    }
}

#[Swag.NoDoc]
enum TierJobKind
{
    Find
    Write
    Clean
}

// One operation on a shared tier, owned by its waiter until it gives up, then by the tier.
#[Swag.NoDoc]
#[Swag.NoCopy]
struct TierJob
{
    kind:      TierJobKind
    path:      String
    producer:  u64
    key:       u64
    whole:     bool           // Whether a find reads and checks the whole file, to copy it.
    bytes:     Array!{u8}     // What a write writes; the file a find read whole.
    charge:    u64            // Bytes reserved for a streaming write in the shared tier.
    cache:     maybe *Cache   // Owns the budget for a compressed download.
    downloadMemory: Shared!{MemoryCharge}
    compression: SharedCompression
    found:     bool
    written:   bool
    mutex:     Mutex
    done:      Condition
    finished:  bool
    abandoned: bool
}

impl Cache
{
    // Extension of the file of a result.
    const PackExtension = ".swagpack"

    // Extension of the file of a manifest.
    const ManifestExtension = ".cookmanifest"

    // Name of the file of the source index in the first writable local tier.
    const SourceIndexName = "sources.cookindex"

    // Opens the cache on the tiers of `options`.
    //
    // It loads the source index of the first writable local tier and checks the space available
    // to the cache.
    mtd open(options: CacheOptions)
        where ends .sources.entries
        where ends .tiers
    {
        .options       = options
        .options.tiers = []
        var indexPath: String
        for tier in options.tiers
        {
            let entry = Memory.new!{CacheTier}()
            entry.path   = tier.shared ? String.from(tier.path) : (catch Path.absolute(tier.path) orelse String.from(tier.path))
            entry.access = tier.access
            entry.shared = tier.shared
            entry.compression = tier.compression
            if tier.shared
            {
                entry.executor.start("Prism Cook", .Background)
            }
            else
            {
                entry.local = retainLocalDirectory(entry.path)
                if tier.access == .Read
                {
                    let local = entry.local
                    Sync.scopedLock(ref local.writer)
                    local.watchPacks(entry.path)
                }
                else if indexPath.isEmpty()
                {
                    indexPath = Path.combine(entry.path, SourceIndexName)
                }
            }

            .tiers.add(entry)
        }

        .sources.open(indexPath, options.racyWindow)
        let temporary = Env.getSpecialDirectory(.Temp)
        for tier in .tiers where tier.shared
        {
            let local = Path.directoryName(indexPath) orelse temporary.toString()
            tier.sharedJournal = Path.combine(local, Format.toString(".prism-shared-%", Hash.xxHash64(tier.path)))
            if not Swag.jit() and tier.access != .Read and Directory.exists(tier.sharedJournal)
            {
                let job = Memory.new!{TierJob}()
                job.kind = .Clean
                job.abandoned = true
                tier.post(job)
            }
        }
        .evict()
    }

    // Let streaming and baking callers stop waiting for shared work during shutdown.
    internal mtd beginSharedClose()
    {
        for tier in .tiers where tier.shared
        {
            Sync.scopedLock(ref tier.mutex)
            if not tier.closeAt
            {
                tier.closeAt = monotonicMilliseconds() + 500
                tier.space.wakeAll()
            }
        }
    }

    // Finishes local writes, saves the source index, and gives shared I/O a short grace period.
    mtd opDrop()
    {
        .beginSharedClose()
        .writes.close()
        catch .flush()
        for tier in .tiers
        {
            tier.work.wait()
            tier.executor.close()
            for job in tier.jobs
            {
                Memory.delete(job)
            }

            if let local = tier.local
            {
                releaseLocalDirectory(tier.path, local)
            }
            Memory.delete(tier)
        }

        if not .temporaryDirectory.isEmpty()
        {
            catch Directory.delete(.temporaryDirectory, true)
        }
    }

    // Returns whether the cache has a tier to keep results in.
    mtd const isEnabled()->bool => .tiers.count != 0

    // Returns the source index of the cache.
    mtd sourceIndex()->*SourceIndex => ref .sources

    // Registers `cooker` as the only version of its name in this process.
    //
    // Registering it again does nothing.
    mtd register(cooker: Cooker)
    {
        .mutex.lock()
        defer .mutex.unlock()
        if let found = .cookers.tryFind(cooker.name)
        {
            Swag.assert(found.value == cooker.version, "a cooker of this name is registered with another version")
            return
        }

        .cookers.add(cooker.name, cooker.version)
    }

    // Returns the name of the file of the result of `cooker` under `key`.
    func fileName(cooker: Cooker, key: Key)->String => resultName(cooker.name, key, PackExtension)

    // Returns the path of a result in the first writable local tier.
    //
    // The path is that of the result of `cooker` under `key`, whether the tier holds it or not;
    // it is empty when no local tier is writable.
    mtd const localPath(cooker: Cooker, key: Key)->String
    {
        for tier in .tiers where not tier.shared and tier.access != .Read
        {
            return Path.combine(tier.path, fileName(cooker, key))
        }

        return {}
    }

    // Returns the key of `recipe`, which must have no dependencies.
    //
    // Inputs the source index does not know are read and hashed before it returns.
    mtd keyOf(recipe: Recipe)->Key fail
    {
        Swag.assert(recipe.dependencies.isEmpty(), "a recipe with dependencies is keyed by a graph")
        var digests: Array!{Hash.Md5.Digest}
        for input in recipe.inputs
        {
            digests.add(try .sources.digestOf(deref input, .options.verifySources))
        }

        return recipe.sourceKey(digests.toSlice(), [])
    }

    // Finds the result of `cooker` under `key` in the tiers, in order.
    //
    // A shared tier is waited for at most [[Prism.Cook.CacheOptions.sharedTimeout]].
    mtd lookup(cooker: Cooker, key: Key)->Lookup
        => .lookup(cooker, key, null)

    internal mtd lookup(cooker: Cooker, key: Key, profile: maybe *StreamingPhases, coalesceTouch = false, copyShared = true)->Lookup
        where ends profile.entries
    {
        var result = Lookup{key: key}
        let name   = fileName(cooker, key)
        let found  = .find(name, cooker.producer(), key.value64(), profile, coalesceTouch, copyShared)
        if found.tier != Lookup.NoTier
        {
            result.path = #move found.path
            result.tier = found.tier
        }

        .count(found.tier)
        return result
    }

    // A hit from a shared tier uses a local file only when the verified copy succeeded.
    internal mtd lookupUsesLocalFile(lookup: *const Lookup)->bool
    {
        if lookup.tier >= .tiers.count
        {
            return false
        }
        if not .tiers[lookup.tier].shared
        {
            return true
        }
        if let target = .copyTarget()
        {
            return lookup.path == Path.combine(target.path, Path.fileName(lookup.path) orelse "")
        }
        return false
    }

    // Writes `pack`, the result of `cooker` under `key`, to every writable tier.
    //
    // The local tiers are written at once and the shared ones in the background. Read
    // [[Prism.Cook.Cache.stats]] for completed publications and write failures.
    mtd publish(cooker: Cooker, key: Key, pack: [..] const u8)
    {
        discard .put(fileName(cooker, key), pack)
    }

    // Called by a decode worker outside the loader lock. The writer reserves capacity
    // before the final pack allocation. Rendering only polls the returned receipt.
    internal mtd enqueuePublication(cooker: Cooker, key: Key, writer: *Streaming.Pack.Writer, context: maybe *Streaming.DecodeContext = null)->Publication
        where ends .writes.jobs
    {
        for tier in .tiers where tier.access != .Read
        {
            return .writes.enqueue(me, fileName(cooker, key), writer, context)
        }

        return {}
    }

    internal mtd waitPublications() => .writes.wait()

    internal mtd const cookMemoryLimit()->u64 => .options.cookMemoryBudget

    internal mtd reserveCookMemory(bytes: u64)->Shared!{MemoryCharge}
    {
        let shared = not .options.devicePrerequisite
        let limit  = .cookMemoryLimit()
        scope
        {
            Sync.scopedLock(ref .mutex)
            if not bytes or bytes > limit - .counters.cookMemoryReserved or (shared and not claimProcessCookMemory(bytes, limit))
            {
                return {}
            }

            .counters.cookMemoryReserved += bytes
            .counters.cookMemoryPeak = Math.max(.counters.cookMemoryPeak, .counters.cookMemoryReserved)
        }

        return Shared!{MemoryCharge}.create({cache: me, bytes: bytes, processLimit: shared ? limit : 0})
    }

    internal mtd const localPackLimit()->u64
    {
        // A writable shared tier can still preserve a complete result.
        for tier in .tiers where tier.shared and tier.access != .Read
        {
            return 0
        }
        return .canReopenPublication() ? .options.localBudget : 0
    }

    internal mtd noteLimitedTextureCook(cacheSpace: bool)
    {
        Sync.scopedLock(ref .mutex)
        if cacheSpace
        {
            .counters.textureCacheLimited += 1
        }
        else
        {
            .counters.textureCookLimited += 1
        }
    }

    internal mtd noteLimitedCook()
    {
        Sync.scopedLock(ref .mutex)
        .counters.otherCookLimited += 1
    }

    internal mtd noteLimitedMeshCook()
    {
        Sync.scopedLock(ref .mutex)
        .counters.meshCookLimited += 1
    }

    internal mtd releaseCookMemory(bytes: u64)
    {
        Sync.scopedLock(ref .mutex)
        .counters.cookMemoryReserved -= bytes
        discard .cookMemoryRevision.add(1)
        .cookMemoryChange.wakeAll()
    }

    internal mtd const cookMemoryVersion()->u64
        => .options.devicePrerequisite ? .cookMemoryRevision.load() : processCookMemoryVersion()

    internal mtd waitCookMemoryChange(revision: u64)
    {
        if not .options.devicePrerequisite
        {
            waitProcessCookMemoryChange(revision)
            return
        }

        Sync.scopedLock(ref .mutex)
        while .cookMemoryRevision.load() == revision
        {
            .cookMemoryChange.wait(ref .mutex)
        }
    }

    internal mtd const canReopenPublication()->bool
    {
        for tier in .tiers where not tier.shared and tier.access == .ReadWrite
        {
            return true
        }

        return false
    }

    // Removes the result of `cooker` under `key` from the writable local tiers.
    //
    // A reader calls it when it finds a result damaged after the lookup.
    mtd remove(cooker: Cooker, key: Key)
    {
        let name = fileName(cooker, key)
        for tier in .tiers where not tier.shared and tier.access != .Read
        {
            let local = unwrap tier.local
            Sync.scopedLock(ref local.writer)
            let writer = catch local.lockWriter(tier.path) { continue }
            discard writer
            let path = Path.combine(tier.path, name)
            let size = (catch File.info(path) orelse File.FileInfo{}).size
            catch File.delete(path)
            {
                continue
            }

            Streaming.retireCookFile(path)
            local.forgetHit(name)
            local.used -= Math.min(local.used, size)
        }

        .mutex.lock()
        defer .mutex.unlock()
        .counters.damaged += 1
    }

    // Returns the manifest of the result of `cooker` whose source key is `sourceKey`.
    //
    // `found` is false when no tier holds a valid one.
    mtd readManifest(cooker: Cooker, sourceKey: Key)->{found: bool, manifest: Manifest}
    {
        var result: #returntype
        let name  = resultName(cooker.name, sourceKey, ManifestExtension)
        let found = .find(name, 0, 0)
        if found.tier == Lookup.NoTier
        {
            return result
        }

        let bytes = catch File.readAllBytes(found.path) orelse Array!{u8}{}
        result.manifest = catch Manifest.decode(bytes.toSlice()) orelse Manifest{}
        result.found    = result.manifest.sourceKey == sourceKey and result.manifest.cooker == cooker.name
        return result
    }

    // Writes `manifest` beside its result, under its source key.
    mtd writeManifest(manifest: Manifest)
    {
        let name  = resultName(manifest.cooker, manifest.sourceKey, ManifestExtension)
        let bytes = manifest.encode()
        discard .put(name, bytes.toSlice())
    }

    // Returns the manifests of the readable local tiers, for a [[Prism.Cook.ReverseIndex]].
    mtd manifests()->Array!{Manifest}
    {
        var result: #returntype
        for tier in .tiers where not tier.shared and tier.access != .Write
        {
            let files = catch Directory.enumerateFiles(tier.path, ManifestExtension) orelse Array!{File.FileInfo}{}
            for file in files
            {
                let bytes    = catch File.readAllBytes(file.fullName) orelse Array!{u8}{}
                let manifest = catch Manifest.decode(bytes.toSlice()) orelse Manifest{}
                if manifest.cooker.count
                {
                    result.add(manifest)
                }
            }
        }

        return result
    }

    // Lists the results of tier `tier`.
    mtd entries(tier: u32)->Array!{CacheEntry} fail
    {
        var result: #returntype
        let files = try Directory.enumerateFiles(.tiers[tier].path, PackExtension)
        for file in files
        {
            let name = Path.fileNameWithoutExtension(file.fullName) orelse ""
            if name.count < 34 or name[name.count - 33] != '-'
            {
                continue
            }

            let key = catch Key.parse(name[name.count - 32 to]) orelse Key{}
            if key.isEmpty()
            {
                continue
            }

            result.add(CacheEntry{file.fullName, String.from(name[0 until name.count - 33]), key, file.size, file.lastWriteTime})
        }

        return result
    }

    // Evicts results that exceed the space available to the writable local tiers.
    //
    // This restores the free-space reserve when the cache can make room. Quota-only cleanup trims
    // to 90% of the fixed ceiling. Interrupted writes older than an hour are removed.
    mtd evict()
    {
        for tier in .tiers where not tier.shared and tier.access != .Read
        {
            let local = unwrap tier.local
            Sync.scopedLock(ref local.writer)
            let writer = catch local.lockWriter(tier.path) { continue }
            discard writer
            let volume = catch Directory.volumeSpace(tier.path) orelse Directory.VolumeSpace{}
            let reserve = .options.localFreeSpaceReserve
            let reclaim = reserve <= volume.capacity ? reserve - Math.min(reserve, volume.available) : 0
            discard .evictTier(tier, local, reclaim: reclaim)
        }
    }

    // Saves the source index.
    mtd flush() fail
    {
        try .sources.save(.options.localFreeSpaceReserve)
    }

    // Returns the counters of the cache.
    mtd stats()->CacheStats
    {
        var result: CacheStats
        scope
        {
            Sync.scopedLock(ref .mutex)
            result = .counters
        }
        result.sources = .sources.stats()
        for tier in .tiers where tier.shared
        {
            Sync.scopedLock(ref tier.mutex)
            result.sharedPublished += tier.written
            result.sharedWriteFailures += tier.writeFailures
            result.sharedWriteSkipped += tier.skippedWrites
        }
        return result
    }

    // Requests the lookup of `recipe` through `loader`, at `priority`; its data, once ready, is a
    // [[Prism.Cook.Lookup]] ([[Prism.Cook.Lookup.decode]]).
    //
    // The inputs are stamped on the calling thread. Those the source index does not know are read
    // through `source` and hashed on the loader's workers; then a worker computes the key and
    // looks it up, a shared tier within its timeout. The recipe must have no named dependencies.
    // `source` and the cache must outlive the request.
    mtd requestLookup(loader: *Streaming.Loader, source: Streaming.ISource, recipe: Recipe, priority: f32)->Streaming.Request
        where ends loader
            => .requestLookup(loader, source, recipe, priority, "", .Unspecified, coalesceTouch: false)

    internal mtd requestLookup(loader: *Streaming.Loader, source: Streaming.ISource, recipe: Recipe, priority: f32, asset: string, assetType: ProfileAssetType, coalesceTouch = true, includeDigests = false, stamps: maybe *SourceStamps = null, packedResource: string = "")->Streaming.Request
        where ends loader
    {
        Swag.assert(recipe.dependencies.isEmpty(), "a recipe with dependencies is keyed by a graph")
        let cache  = me
        var own: SourceStamps
        let shared = stamps orelse ref own

        // The parameters of the lookup: the cooker, the parameters, then each input's digest or
        // the index of the request that hashes it.
        var parameters: Array!{u8}
        appendValue(ref parameters, recipe.cooker.version)
        appendValue(ref parameters, cast(u32, recipe.cooker.name.count))
        parameters.add(recipe.cooker.name)
        appendValue(ref parameters, cast(u64, recipe.parameters.count))
        parameters.add(recipe.parameters.toSlice())
        appendValue(ref parameters, cast(u32, recipe.inputs.count))

        var hashes: Array!{Streaming.Request}
        let hashedAt = cast(u64, Time.Timestamp.utcNow().ticks)
        let packed   = packedResource.count != 0
        for input in recipe.inputs
        {
            // A pack range addresses decoded resource bytes, so it has no ordinary file stamp.
            let stamp = packed ? SourceStamp{} : shared.stampOf(input.path)
            if not packed and not .options.verifySources
            {
                let known = .sources.find(deref input, stamp)
                if known.found
                {
                    appendValue(ref parameters, cast(u8, 1))
                    appendValue(ref parameters, known.digest)
                    continue
                }
            }

            // A range outside its file, or a file that cannot be read, fails the read and the
            // lookup with it.
            let size = input.size != Swag.U64.Max ? input.size : (stamp.size > input.offset ? stamp.size - input.offset : 0)
            var identity: Array!{u8}
            appendValue(ref identity, stamp)
            appendValue(ref identity, input.offset)
            appendValue(ref identity, input.size)
            appendValue(ref identity, packedResource.count)
            identity.add(packedResource)
            identity.add(input.path.toSlice())

            var job: Array!{u8}
            appendValue(ref job, stamp)
            appendValue(ref job, hashedAt)
            appendValue(ref job, input.offset)
            appendValue(ref job, input.size)
            job.add(input.path.toSlice())
            let hash = func|cache, packed|(context: *Streaming.DecodeContext) fail
            {
                if packed
                {
                    context.output.add(Hash.Md5.compute(context.input))
                    return
                }

                var reader = ByteReader{bytes: context.parameters}
                let stamp  = try reader.value!{SourceStamp}()
                let when   = try reader.value!{u64}()
                var input: Input
                input.offset = try reader.value!{u64}()
                input.size   = try reader.value!{u64}()
                input.path   = String.from(cast(string, context.parameters[reader.offset to]))
                let digest = cache.sources.digestRead(input, stamp, context.input, when)
                context.output.add(digest)
            }

            appendValue(ref parameters, cast(u8, 0))
            appendValue(ref parameters, cast(u32, hashes.count))
            hashes.add(loader.request({source: source,
                                       resource: packed ? packedResource : input.path.toString(),
                                       offset: input.offset,
                                       size: Math.max(size, 1),
                                       priority: priority,
                                       key: Hash.xxHash64(identity.toSlice()),
                                       decode: hash,
                                       parameters: job.toSlice(),
                                       profileAsset: asset,
                                       profileStage: "Hash asset source",
                                       profileType: assetType}))
        }

        let find = func|cache, coalesceTouch, includeDigests|(context: *Streaming.DecodeContext) fail
        {
            try cache.decodeLookup(context, coalesceTouch, includeDigests)
        }

        let result = loader.request({priority: priority, after: hashes.toSlice(), decode: find, parameters: parameters.toSlice(),
                                     profileAsset: asset, profileStage: "Look up cooked asset", profileType: assetType})
        for request in hashes
        {
            loader.release(request)
        }

        return result
    }
}

internal impl Cache
{
    // Returns the name of a file of a cooker, under a key, with an extension.
    func resultName(cooker: string, key: Key, extension: string)->String
    {
        var result = Format.toString("%-%", cooker, key.toString())
        result += extension
        return result
    }

    // Counts a lookup answered by tier `tier`, or missed.
    mtd count(tier: u32)
    {
        .mutex.lock()
        defer .mutex.unlock()
        if tier == Lookup.NoTier
        {
            .counters.misses += 1
        }
        else if .tiers[tier].shared
        {
            .counters.sharedHits += 1
        }
        else
        {
            .counters.localHits += 1
        }
    }

    // Computes the key a lookup request describes and looks it up.
    mtd decodeLookup(context: *Streaming.DecodeContext, coalesceTouch, includeDigests: bool) fail
        where ends context.profile.entries
    {
        let start   = context.profile.now()
        var reader  = ByteReader{bytes: context.parameters}
        let version = try reader.value!{u32}()
        let name    = cast(string, try reader.take(try reader.value!{u32}()))
        var recipe  = Recipe.create({name: name, version: version})
        recipe.parameters.add(try reader.take(try reader.value!{u64}()))

        var digests: Array!{Hash.Md5.Digest}
        for try reader.value!{u32}()
        {
            if try reader.value!{u8}()
            {
                digests.add(try reader.value!{Hash.Md5.Digest}())
                continue
            }

            let hashed = context.dependency(try reader.value!{u32}())
            if hashed.count != #sizeof(Hash.Md5.Digest)
            {
                fail Errors.InvalidFormatError{"an input of the recipe was not hashed"}
            }

            var digest: Hash.Md5.Digest
            Memory.copy(digest.buffer, hashed.buffer, #sizeof(Hash.Md5.Digest))
            digests.add(digest)
        }

        // The recipe carries no inputs: only their digests enter the key.
        for digests.count
        {
            recipe.inputs.add(Input{})
        }

        let key = recipe.sourceKey(digests.toSlice(), [])
        context.profile.finish("Build cooked cache key", start)
        let found = .lookup(recipe.cooker, key, ref context.profile, coalesceTouch)
        if not includeDigests
        {
            context.output = found.encode()
            return
        }

        appendValue(ref context.output, cast(u32, digests.count))
        for digest in digests
        {
            appendValue(ref context.output, digest)
        }

        context.output.add(found.encode().toSlice())
    }

    // Finds the file `name` in the readable tiers, in order; a pack is checked against `producer`
    // and `key` (zero for another kind of file). Copies a file found in a shared tier to the first
    // writable local one when the options ask for it.
    mtd find(name: string, producer, key: u64, profile: maybe *StreamingPhases = null, coalesceTouch = false, copyShared = true)->{tier: u32, path: String}
        where ends profile.entries
    {
        var result: #returntype
        result.tier = Lookup.NoTier
        let copyTo = copyShared ? .copyTarget() : null
        for tier, index in .tiers where tier.access != .Write
        {
            let path = Path.combine(tier.path, name)
            if not tier.shared
            {
                let probing = profile?.now() orelse 0
                let info    = catch File.info(path)
                {
                    profile?.finish("Find cached pack file", probing)
                    continue
                }

                profile?.finish("Find cached pack file", probing)
                if info.isDirectory()
                {
                    continue
                }

                if producer and not .matchesLocalPack(path, producer, key, info.size, profile)
                {
                    .mutex.lock()
                    .counters.damaged += 1
                    .mutex.unlock()
                    continue
                }

                if not coalesceTouch or tier.access == .Read or
                   markLocalHit(unwrap tier.local, name, info.lastWriteTime, profile)
                {
                    let touching = profile?.now() orelse 0
                    catch File.touch(path)
                    profile?.finish("Touch cooked pack", touching)
                }

                result.tier = cast(u32, index)
                result.path = path
                return result
            }

            let copying = copyTo != null
            let waiting = profile?.now() orelse 0
            let job     = .askShared(tier, path, producer, key, copying)
            profile?.finish("Read shared cooked pack", waiting)
            if not job
            {
                continue
            }

            defer Memory.delete(job)
            if not job.found
            {
                continue
            }

            if let target = copyTo where .writeLocal(target, name, job.bytes.toSlice()) == .Committed
            {
                result.path = Path.combine(target.path, name)
            }
            else if job.downloadMemory.hasValue()
            {
                // A compressed file on the share cannot serve pack ranges in place.
                continue
            }
            else
            {
                result.path = path
            }

            result.tier = cast(u32, index)
            return result
        }

        return result
    }

    // Returns the first writable local tier, where results of shared tiers are copied; null when
    // the options read them where they are.
    mtd copyTarget()->maybe *CacheTier
    {
        if not .options.copyShared
        {
            return null
        }

        for tier in .tiers where not tier.shared and tier.access != .Read
        {
            return tier
        }

        return null
    }

    // Returns whether the local pack `path` has a valid index of `producer` and `key`, and the
    // size its index gives.
    func acceptsLocal(path: string, producer, key: u64)->bool
    {
        let index = catch Streaming.Pack.Index.load(path) orelse Streaming.Pack.Index{}
        if index.producer != producer or index.key != key
        {
            return false
        }

        let info = catch File.info(path) orelse File.FileInfo{}
        return info.size == index.fileSize()
    }

    // Checks a pack against the file length and its expected producer and key.
    func matchesLocalPack(path: string, producer, key, length: u64, profile: maybe *StreamingPhases)->bool
    {
        let reading = profile?.now() orelse 0
        let index   = catch Streaming.Pack.Index.load(path)
        {
            profile?.finish("Read cooked pack index", reading)
            return false
        }

        profile?.finish("Read cooked pack index", reading)
        return index.producer == producer and index.key == key and index.fileSize() == length
    }

    // Records every hit for this tier's eviction order. Persisting recency in coarse intervals
    // keeps warm cache hits from opening every pack a second time just to write its timestamp.
    func markLocalHit(local: *LocalCacheDirectory, name: string, modified: Time.DateTime, profile: maybe *StreamingPhases)->bool
        where ends profile.entries
    {
        let now   = Time.DateTime.utcNow()
        let start = profile?.now() orelse 0
        scope
        {
            let key = String.from(name)
            Sync.scopedLock(ref local.hits)
            let hit = local.recentHits.findOrAdd(key)
            if now > hit.value
            {
                hit.value = now
            }
        }

        profile?.finish("Record cooked cache hit", start)
        return not modified.isValid() or Time.Timestamp.fromDateTime(now).ticks >= Time.Timestamp.fromDateTime(modified).ticks + 10 * Time.TicksPerMinute
    }

    // Writes the file `name` to every writable tier.
    mtd put(name: string, bytes: [..] const u8)->bool
    {
        let committed = .putLocal(name, bytes)
        .putShared(name, bytes, false)
        return committed == .Committed
    }

    mtd putLocal(name: string, bytes: [..] const u8)->PublicationState
    {
        var result = PublicationState.Failed
        for tier in .tiers where tier.access != .Read and not tier.shared
        {
            if let before = .beforeLocalWrite
            {
                before(name)
            }

            let state = .writeLocal(tier, name, bytes)
            if tier.access == .ReadWrite and (state == .Committed or (state == .CacheFull and result != .Committed))
            {
                result = state
            }
            if state == .Committed
            {
                Sync.scopedLock(ref .mutex)
                .counters.published += 1
            }
        }

        return result
    }

    // A replacement holds both files until the staged rename. Keep the old
    // destination intact if room cannot be made or the write fails.
    mtd writeLocal(tier: *CacheTier, name: string, bytes: [..] const u8)->PublicationState
    {
        let local = unwrap tier.local
        Sync.scopedLock(ref local.writer)
        let budget = .options.localBudget
        if budget and bytes.count > budget
        {
            .noteWriteFailure(.CacheFull)
            return .CacheFull
        }

        let writer = catch local.lockWriter(tier.path) as error { return .noteLocalWriteError(error) }
        discard writer
        let volume = catch Directory.volumeSpace(tier.path) as error { return .noteLocalWriteError(error) }
        let reserve = .options.localFreeSpaceReserve
        if reserve > volume.capacity or bytes.count > volume.capacity - reserve
        {
            .noteWriteFailure(.CacheFull)
            return .CacheFull
        }

        let path = Path.combine(tier.path, name)
        let old  = catch File.info(path) orelse File.FileInfo{}
        let otherBytes = local.used - Math.min(local.used, old.size)

        // The quota counts published packs. The volume must also hold the staged
        // pack while the old destination is still on disk.
        let needed = bytes.count + reserve
        let reclaim = needed - Math.min(needed, volume.available)
        if reclaim or (budget and otherBytes > budget - bytes.count)
        {
            if not .evictTier(tier, local, bytes.count, name, reclaim) or
               (reclaim and not waitForReclaimedSpace(tier.path, needed))
            {
                .noteWriteFailure(.CacheFull)
                return .CacheFull
            }
        }

        catch writeReplacing(path, bytes, minimumFreeSpace: reserve) as error
        {
            return .noteLocalWriteError(error)
        }

        local.used = local.used - Math.min(local.used, old.size) + bytes.count
        if old.size
        {
            // The staged rename can leave the replaced inode open in a reader.
            Streaming.retireCookFile(path)
        }
        return .Committed
    }

    mtd noteLocalWriteError(error: any)->PublicationState
    {
        var state = PublicationState.Failed
        if error is CacheFreeSpaceError
        {
            state = .CacheFull
        }
        else if error is Swag.SystemError as native
        {
            #static if #os == Swag.TargetOs.Linux
            {
                if native.errorID == cast(u64, Linux.ENOSPC)
                {
                    state = .CacheFull
                }
            }
            else
            {
                // ERROR_HANDLE_DISK_FULL and ERROR_DISK_FULL.
                if native.errorID == 39 or native.errorID == 112
                {
                    state = .CacheFull
                }
            }
        }

        .noteWriteFailure(state)
        return state
    }

    func isBudgetedFile(path: string)->bool
    {
        let extension = Path.extension(path) orelse ""
        return extension == PackExtension or extension == ManifestExtension
    }

    // Let local readers retire their handles before starting the staged write. A read or an
    // external process can keep unlinked files alive longer, so admission stays bounded.
    func waitForReclaimedSpace(path: string, bytes: u64)->bool
    {
        const ReclaimWaitMs = 100_u64
        let started = monotonicMilliseconds()
        for
        {
            let volume = catch Directory.volumeSpace(path) { return false }
            if volume.available >= bytes
            {
                return true
            }
            if monotonicMilliseconds() - started >= ReclaimWaitMs
            {
                return false
            }

            Threading.Thread.sleep(2_ms)
        }
    }

    func isTextureMip0(name: string)->bool => Utf8.startsWith(name, "prism-texture-mip0-")

    func evictMip0First(name: string)->bool
        => Utf8.startsWith(name, "prism-mesh-") or Utf8.startsWith(name, "prism-hlod-")

    func cookEvictionOrder(path: string)->s32
    {
        let name = Path.fileName(path) orelse ""
        if isTextureMip0(name)
        {
            return 0
        }

        // Keep the drawable texture while there is other space a mesh can reclaim.
        return Utf8.startsWith(name, "prism-texture-mips-") ? 2 : 1
    }

    mtd noteWriteFailure(state: PublicationState)
    {
        Sync.scopedLock(ref .mutex)
        .counters.localWriteFailures += 1
        if state == .CacheFull
        {
            .counters.localCacheFull += 1
        }
    }

    // Makes room for a publication and the free-space reserve, and removes stale temporary files.
    mtd evictTier(tier: *CacheTier, local: *LocalCacheDirectory, incoming: u64 = 0, protect: string = "", reclaim: u64 = 0)->bool
    {
        var files = catch Directory.enumerateFiles(tier.path) { return false }
        let now   = Time.Timestamp.utcNow()
        var kept: Array!{File.FileInfo}
        var used  = 0_u64
        var protectedBytes = 0_u64
        for file in files
        {
            let extension = Path.extension(file.fullName) orelse ""
            if extension == ".tmp" and File.isStagedPath(file.fullName)
            {
                if file.lastWriteTime.isValid() and
                   cast(u64, now.ticks) > cast(u64, Time.Timestamp.fromDateTime(file.lastWriteTime).ticks) + 36_000_000_000
                {
                    catch File.delete(file.fullName)
                }

                continue
            }

            if isBudgetedFile(file.fullName)
            {
                used += file.size
                kept.add(deref file)
                if Path.fileName(file.fullName) == protect
                {
                    protectedBytes = file.size
                }
            }
        }

        // The destination is kept until commit, so its blocks cannot satisfy
        // `reclaim`. Its bytes leave the quota when the replacement is published.
        var otherBytes = used - protectedBytes
        let budget = .options.localBudget
        let quotaRoom = budget ? budget - Math.min(budget, incoming) : Swag.U64.Max
        let diskRoom   = reclaim ? otherBytes - Math.min(otherBytes, reclaim) : Swag.U64.Max
        let room       = Math.min(quotaRoom, diskRoom)
        if reclaim > otherBytes
        {
            local.used = used
            return false
        }
        if otherBytes > room
        {
            // Optional detail uses spare space. Rescan first in case another process freed room.
            if isTextureMip0(protect)
            {
                local.used = used
                return false
            }

            scope
            {
                Sync.scopedLock(ref local.hits)
                for ref file in kept
                {
                    let name = String.from(Path.fileName(file.fullName) orelse "")
                    if let hit = local.recentHits.tryFind(name) where hit.value > file.lastWriteTime
                    {
                        file.lastWriteTime = hit.value
                    }
                }
            }

            let detailFirst = reclaim != 0 or evictMip0First(protect)
            kept.sort(func|detailFirst|(a, b: File.FileInfo)->s32
            {
                if detailFirst
                {
                    let order = cookEvictionOrder(a.fullName) <=> cookEvictionOrder(b.fullName)
                    if order
                    {
                        return order
                    }
                }

                return a.lastWriteTime <=> b.lastWriteTime
            })
            let target = not detailFirst and otherBytes > quotaRoom ? Math.min(room, budget / 10 * 9) : room
            for file in kept
            {
                if otherBytes <= target
                {
                    break
                }

                if Path.fileName(file.fullName) == protect
                {
                    continue
                }
                catch File.delete(file.fullName)
                {
                    continue
                }

                let name = Path.fileName(file.fullName) orelse ""
                Streaming.retireCookFile(Path.combine(tier.path, name))
                local.forgetHit(name)
                otherBytes -= file.size
                Sync.scopedLock(ref .mutex)
                .counters.evicted      += 1
                .counters.evictedBytes += file.size
            }
        }

        local.used = otherBytes + protectedBytes
        return otherBytes <= room
    }

    // Asks a shared tier for the file `path` and waits at most the shared timeout; returns the
    // finished job, which the caller deletes, or null when the tier is skipped or did not answer.
    mtd askShared(tier: *CacheTier, path: string, producer, key: u64, whole: bool)->maybe *TierJob
    {
        if tier.isOffline()
        {
            return null
        }

        let job = Memory.new!{TierJob}()
        job.kind     = .Find
        job.path     = path
        job.producer = producer
        job.key      = key
        job.whole    = whole
        job.cache    = me
        tier.post(job)

        var watch: Time.Stopwatch
        watch.start()
        job.mutex.lock()
        while not job.finished
        {
            let spent = watch.elapsedMilliseconds()
            if spent >= .options.sharedTimeout
            {
                break
            }

            discard job.done.waitFor(ref job.mutex, cast(u32, .options.sharedTimeout - spent))
        }

        if job.finished
        {
            job.mutex.unlock()
            return job
        }

        // The tier keeps the job and frees it once it answers.
        job.abandoned = true
        job.mutex.unlock()
        tier.setOffline(.options.sharedRetry)
        .mutex.lock()
        .counters.sharedTimeouts += 1
        .mutex.unlock()
        return null
    }

    mtd putShared(name: string, bytes: [..] const u8, waitForSpace: bool)
    {
        for tier in .tiers where tier.access != .Read and tier.shared
        {
            .postShared(tier, name, bytes, waitForSpace)
        }
    }

    // A best-effort shared tier must not hold cooked deliveries and their
    // memory reservations indefinitely when the network stops making progress.
    mtd postShared(tier: *CacheTier, name: string, bytes: [..] const u8, waitForSpace: bool)
    {
        if not bytes.count
        {
            return
        }
        scope
        {
            Sync.scopedLock(ref tier.mutex)
            let start = monotonicMilliseconds()
            while not canQueuePack(tier.queuedWrites, tier.queuedBytes, bytes.count)
            {
                let spent = monotonicMilliseconds() - start
                if not waitForSpace or spent >= .options.sharedTimeout or tier.closeAt or tier.offlineUntil > monotonicMilliseconds()
                {
                    tier.skippedWrites += 1
                    return
                }
                discard tier.space.waitFor(ref tier.mutex, cast(u32, .options.sharedTimeout - spent))
            }

            if tier.closeAt or tier.offlineUntil > monotonicMilliseconds()
            {
                tier.skippedWrites += 1
                return
            }
            tier.queuedWrites += 1
            tier.queuedBytes  += bytes.count
        }

        let job = Memory.new!{TierJob}()
        job.kind      = .Write
        job.path      = Path.combine(tier.path, name)
        job.abandoned = true
        job.charge    = bytes.count
        // Mip zero can be read from the share without consuming any local cache space.
        if Utf8.endsWith(name, PackExtension) and not isTextureMip0(name)
        {
            job.compression = tier.compression
        }
        job.bytes.add(bytes)
        tier.post(job)
    }
}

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

    // Skips the tier for `milliseconds`.
    mtd setOffline(milliseconds: u32)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .offlineUntil = monotonicMilliseconds() + milliseconds
        .space.wakeAll()
    }

    // Queues a job and wakes the thread of the tier when it sleeps.
    mtd post(job: *TierJob)
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            .jobs.add(job)
            if .running
            {
                return
            }

            .running = true
        }

        // The previous pass ends just after it cleared `running`.
        .work.wait()
        let tier = me
        .work.submit(func|tier|() { tier.drain() }, .Background, ref .executor)
    }

    // Runs the queued jobs until there is none.
    mtd drain()
        where ends any TierJob
    {
        for
        {
            var job: maybe *TierJob
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                if .jobs.isEmpty()
                {
                    .running = false
                    return
                }

                job = .jobs.front()
                .jobs.removeAt(0)
            }

            let current = unwrap job
            if Swag.jit()
            {
                let remote = Directory.isRemote(.path)
                .wasRemote = .wasRemote or remote
                if remote or not .wasRemote
                {
                    current.run(requireRemote: .wasRemote, directory: .path, journal: .sharedJournal)
                }
            }
            else
            {
                catch .runSharedJob(current)
            }
            if current.charge
            {
                current.bytes.free()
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
    mtd run(requireRemote: bool, directory: string = "", journal: string = "")
    {
        if .kind == .Write
        {
            // A cook after a shared miss also repairs a damaged result under the same key.
            if .compression == .None
            {
                catch writeReplacing(.path, .bytes.toSlice(), requireRemote: requireRemote)
                {
                    return
                }
            }
            else
            {
                let bytes = .bytes.toSlice()
                let codec = .compression
                let write = func|bytes, codec|(file: *File.FileStream) fail
                {
                    try writeSharedPackHeader(file, codec, bytes.count)
                    var offset = 0_u64
                    while offset < bytes.count
                    {
                        let end = offset + Math.min(SharedBlockBytes, bytes.count - offset)
                        try writeSharedPackBlock(file, codec, bytes[offset until end])
                        offset = end
                    }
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
            .found = Cache.acceptsLocal(.path, .producer, .key)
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
        if reader.codec != .None and not .reserveSharedDownload(reader.size)
        {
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

// Returns the milliseconds of the monotonic clock.
#[Swag.NoDoc]
func monotonicMilliseconds()->u64 => Time.monotonicMilliseconds()
