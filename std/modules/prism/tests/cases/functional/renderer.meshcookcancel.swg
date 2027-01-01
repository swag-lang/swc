#global private

using Core

enum MeshCookOwner
{
    Replaced
    Released
    Shared
}

// Hold a real cold cook at decode entry. Replacing the scene and releasing its only cell
// must both skip the pack and delivery. A second ticket keeps the same cook alive.
#test
{
    if Swag.jit()
    {
        return
    }

    var files  = documentFiles()
    let path   = writeSpheresDocument(ref files, 1, 4)
    var scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let file   = ref scene.meshes[0].primitives[0].deferred
    let recipe = MeshCook.recipe(file, true)

    for owner in [MeshCookOwner.Replaced, .Released, .Shared]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        let tiers: [1] Cook.Tier = [{path: directory}]
        var cache: Cook.Cache
        cache.open({tiers: tiers, racyWindow: 0})
        let store     = ref cache
        let key       = expect cache.keyOf(recipe)
        let cook      = MeshCook{enabled: true, paged: true, key: key}
        let streaming = MeshStreaming.create(store, true)
        var requests: Array!{Streaming.Request}
        for range in file.ranges
        {
            requests.add(streaming.loader.request({source: streaming.source, resource: range.path.toString(), offset: range.offset, size: range.size}))
        }

        var entered  = Sync.Event.create()
        var resume   = Sync.Event.create()
        var finished = Sync.Event.create()
        let started  = ref entered
        let proceed  = ref resume
        let complete = ref finished
        defer
        {
            resume.signal()
            MeshStreaming.close(streaming)
        }

        var outcome: struct {cancelled: bool, bytes: u64}
        let result  = ref outcome
        let job     = ref cook
        let request = streaming.loader.request({key: 1, after: requests.toSlice(), decode: func|file, job, store, started, proceed, complete, result, owner|(context: *Streaming.DecodeContext) fail
        {
            defer complete.signal()
            started.signal()
            if owner == .Replaced
            {
                Threading.waitUntil("the replaced pack cancels its decode", func|context|()->bool => context.isCancelled())
            }
            else
            {
                proceed.wait()
            }

            result.cancelled = context.isCancelled()
            discard try decodeCookedMesh(context, file, deref job, store)
            result.bytes = context.output.count
        }})

        for dependency in requests
        {
            streaming.loader.release(dependency)
        }

        entered.wait()
        var shared: Streaming.Request
        if owner == .Replaced
        {
            streaming.clear()
        }
        else
        {
            if owner == .Shared
            {
                shared = streaming.loader.request({key: 1})
            }

            streaming.loader.release(request)
            resume.signal()
        }

        finished.wait()
        Swag.check(outcome.cancelled == (owner != .Shared))
        Swag.check((outcome.bytes != 0) == (owner == .Shared))
        cache.waitPublications()
        Swag.check(cache.lookup(MeshCook.cooker(), key).isHit() == (owner == .Shared))
        if owner == .Shared
        {
            streaming.loader.waitFor(shared)
            Swag.check(streaming.loader.state(shared) == .Ready)
        }
    }
}

// Count physical reads below the mounted pack, including reads issued while building the key.
struct PackedMeshStorage
{
    memory: Streaming.MemorySource
    reads:  AtomicValue!{u64}
    bytes:  AtomicValue!{u64}
}

impl Streaming.ISource for PackedMeshStorage
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        discard .reads.add(reads.count)
        for read in reads
        {
            discard .bytes.add(read.size)
        }

        let source: Streaming.ISource = ref .memory
        source.submit(reads, completions)
    }
}

// The cook uses the bytes verified by its mounted index. A replacement has a new
// mount and recipe key. Cancelling a lookup or taking a cache hit releases its staging.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 1, 4)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let input = expect File.readAllBytes(Path.combine(files.directory, "spheres.bin"))
    let file  = Memory.new!{PrimitiveFile}()
    deref file = scene.meshes[0].primitives[0].deferred
    let recipe = MeshCook.recipe(file, true)

    var writer = Streaming.Pack.Writer.create(7, 42)
    let parts: [1] [..] const u8 = [input.toSlice()]
    writer.addRaw(1, WorldPack.Resource, parts, [], 1)
    let stored = writer.finish()
    let layout = expect Streaming.Pack.Index.parse(stored.toSlice())

    var changed = input
    changed[0] ^= 1
    Swag.require(file.ranges.count == 1 and file.indexCount / 3 >= MeshPageCook.MinTriangles)
    let range = file.ranges[0]
    let replacementKey = recipe.sourceKey([Hash.Md5.compute(changed.toSlice()[range.offset until range.offset + range.size])], [])
    var replacementWriter = Streaming.Pack.Writer.create(7, 43)
    let changedParts: [1] [..] const u8 = [changed.toSlice()]
    replacementWriter.addRaw(1, WorldPack.Resource, changedParts, [], 1)
    let replacement = replacementWriter.finish()
    let replacementLayout = expect Streaming.Pack.Index.parse(replacement.toSlice())

    var storage: PackedMeshStorage
    storage.memory.add("world", stored.toSlice())
    var mount, nextMount: Streaming.Pack.Source
    mount.openBorrowed(ref layout, "world", ref storage)
    nextMount.openBorrowed(ref replacementLayout, "world", ref storage)

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    let expected = expect cache.keyOf(recipe)
    let streaming = MeshStreaming.create(ref cache, true)
    defer MeshStreaming.close(streaming)
    streaming.meshes.add({file: file, backing: ref mount, cook: {enabled: true, paged: true}})
    streaming.begin(0)
    let lookup = streaming.meshes[0].head
    streaming.loader.waitFor(lookup)
    Swag.require(streaming.loader.state(lookup) == .Ready, streaming.loader.error(lookup))
    let readsAtLookup = storage.reads.load()
    let bytesAtLookup = storage.bytes.load()
    let held = streaming.meshes[0].lookupRead
    Swag.require(held.isValid() and streaming.loader.state(held) == .Ready)
    Swag.require(expected != replacementKey)
    storage.memory.add("world", replacement.toSlice())
    streaming.deliver(lookup)
    let cook = streaming.meshes[0].request
    streaming.loader.waitFor(cook)
    Swag.require(streaming.loader.state(cook) == .Ready, streaming.loader.error(cook))
    cache.waitPublications()
    Swag.require(cache.lookup(MeshCook.cooker(), expected).isHit())
    Console.printf("Packed mesh cold miss: % ranges, % input bytes; storage reads % -> %, bytes % -> %, peak staging %\n",
                   file.ranges.count, input.count, readsAtLookup, storage.reads.load(), bytesAtLookup, storage.bytes.load(),
                   streaming.loader.stats().peakStagingBytes)
    Swag.require(readsAtLookup == 1 and storage.reads.load() == readsAtLookup)
    Swag.require(storage.bytes.load() == bytesAtLookup and streaming.loader.stats().bytesRead == range.size)
    Swag.require(streaming.loader.state(held) == .Released and streaming.lookupBytes == 0)
    Swag.require(not cache.lookup(MeshCook.cooker(), replacementKey).isHit())
    streaming.stop(0)

    // Cancel a ready lookup before the cook is queued. A new mount must hash its own bytes.
    streaming.meshes[0].backing = ref nextMount
    streaming.begin(0)
    let cancelled = streaming.meshes[0].head
    streaming.loader.waitFor(cancelled)
    let cancelledRead = streaming.meshes[0].lookupRead
    let pending = expect Cook.StreamedLookup.decode(streaming.loader.data(cancelled))
    Swag.require(pending.lookup.key == replacementKey and cancelledRead.isValid())
    streaming.stop(0)
    Swag.require(streaming.loader.state(cancelledRead) == .Released and streaming.lookupBytes == 0)
    Swag.require(not cache.lookup(MeshCook.cooker(), replacementKey).isHit())

    // The entire read cannot fit in the portion reserved for lookups. Keep the
    // bounded block hash and let the normal whole cook schedule a fresh read.
    let wholeBudget = streaming.loader.options.stagingBudget
    streaming.loader.options.stagingBudget = 2 * Streaming.StagingArena.PageSize
    let fallbackReads = storage.reads.load()
    streaming.begin(0)
    let fallback = streaming.meshes[0].head
    streaming.loader.waitFor(fallback)
    Swag.require(streaming.loader.state(fallback) == .Ready and not streaming.meshes[0].lookupRead.isValid())
    streaming.deliver(fallback)
    let fresh = streaming.meshes[0].request
    streaming.loader.waitFor(fresh)
    Swag.require(streaming.loader.state(fresh) == .Ready, streaming.loader.error(fresh))
    cache.waitPublications()
    Swag.require(storage.reads.load() == fallbackReads + 2)
    Swag.require(cache.lookup(MeshCook.cooker(), replacementKey).isHit())
    streaming.stop(0)

    // A hit drops the held range before it opens the cooked mesh's header.
    streaming.loader.options.stagingBudget = wholeBudget
    streaming.begin(0)
    let warm = streaming.meshes[0].head
    streaming.loader.waitFor(warm)
    let warmRead = streaming.meshes[0].lookupRead
    Swag.require(warmRead.isValid())
    streaming.deliver(warm)
    Swag.require(streaming.loader.state(warmRead) == .Released and streaming.lookupBytes == 0)
    Swag.require(not streaming.meshes[0].request.isValid() and streaming.meshes[0].head != warm)
}
