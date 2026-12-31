#global private

using Core

#test
{
    var sample = Swag.WorkPressure{memoryValid: true, physicalBytes: 16000, availableBytes: 5000}
    Swag.require(Cook.hostCookBudget(sample, 0) == 3000)
    sample.commitBytes = 32000
    sample.availableCommitBytes = 5000
    Swag.require(Cook.hostCookBudget(sample, 200) == 1350)

    // A cook alone takes more of the free memory than the reserve leaves to several.
    sample.availableBytes = 2400
    Swag.require(Cook.soloCookBudget(sample) == 1800 and Cook.hostCookBudget(sample, 0) < 1800)
    sample.availableBytes = 400
    Swag.require(Cook.hostCookBudget(sample, 0) == 100)
    sample.memoryValid = false
    Swag.require(Cook.soloCookBudget(sample) == Swag.U64.Max)
    Swag.require(Cook.hostCookBudget(sample, 0) == Swag.U64.Max)
}

// Local caches use the volume's live headroom unless an explicit cap is set.
#test
{
    const Reserve = 256 * 1024 * 1024_u64
    let cache = Cook.CacheOptions{}
    let renderer = Prism.CookOptions{}
    Swag.check(cache.localBudget == 0 and cache.localFreeSpaceReserve == Reserve)
    Swag.check(renderer.localBudget == 0 and renderer.localFreeSpaceReserve == Reserve)
}

// An impossible reserve cannot evict useful results or replace a retained pack.
#test
{
    const Name = "prism-mesh-retained.swagpack"
    let directory = CookDirectory.create("local-free-space-reserve")
    let path = directory.file(Name)
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    var before, underPressure: Cook.Cache
    before.open({tiers: tiers, localFreeSpaceReserve: 0})
    Swag.require(before.putLocal(Name, "retained") == .Committed)

    underPressure.open({tiers: tiers, localFreeSpaceReserve: Swag.U64.Max})
    Swag.check(underPressure.putLocal(Name, "replacement") == .CacheFull)
    Swag.check(underPressure.putLocal("prism-mesh-new.swagpack", "new") == .CacheFull)
    Swag.check(underPressure.stats().evicted == 0 and underPressure.stats().localCacheFull == 2)

    var rejected = false
    catch Cook.writeReplacing(path, "replacement", minimumFreeSpace: Swag.U64.Max) as error
    {
        rejected = error is Cook.CacheFreeSpaceError
    }
    Swag.check(rejected)
    Swag.check((expect File.readAllText(path)) == "retained")
    Swag.check(countCookFiles(directory.path, ".tmp") == 0)
}

// Assembly must fit alongside the write in flight. One oversized file can still make progress.
#test
{
    const Limit = 128 * 1024 * 1024_u64
    Swag.check(Cook.canQueuePack(1, Limit - 1, 1))
    Swag.check(not Cook.canQueuePack(1, Limit - 1, 2))
    Swag.check(not Cook.canQueuePack(8, 8, 1))
    Swag.check(Cook.canQueuePack(0, 0, Limit + 1))
    Swag.check(not Cook.canQueuePack(1, Limit + 1, 1))
}

// Hold the writer across a burst larger than the queue. The ninth producer waits outside
// the cache lock and resumes without another submit or a new scene activation.
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = CookDirectory.create("publication-queue")
    let shared    = directory.file("shared")
    let tiers:   [2] Cook.Tier = [{path: directory.path.toString()}, {path: shared, shared: true}]
    var gate:    CookWriteGate
    var network: CookWriteGate
    var blocker: Swag.Work
    var cache:   Cook.Cache
    cache.open({tiers: tiers, sharedTimeout: PatientTimeout})
    let tier = cache.tiers[1]
    blocker.submit(func|ref network|() { network.hold(Cook.Cache.PackExtension) }, executor: ref tier.executor)
    cache.beforeLocalWrite = func|ref gate|(name: string) { gate.hold(name) }
    var burst: CookWriteBurst
    defer network.release()
    defer gate.release()
    burst.saturate(ref cache)
    let writes       = ref cache.writes
    let cooker       = CookWriteBurst.Cooker
    let expectedSize = cookPack(cooker, burst.keys[0], "payload").count
    writes.mutex.lock()
    let bytesInUse = writes.bytes
    writes.mutex.unlock()
    Swag.check(bytesInUse == 8 * expectedSize)
    gate.release()

    // The ninth pack must reach local storage before it waits for the shared tier.
    Threading.waitUntil("the ninth pack reaches local storage", func|cache = ref cache|()->bool => cache.stats().published >= 9)

    Swag.check(cache.stats().sharedPublished == 0)
    scope
    {
        Sync.scopedLock(ref tier.mutex)
        Swag.check(tier.queuedWrites == 8)
    }
    network.release()
    blocker.wait()
    burst.finish()
    cache.waitPublications()
    tier.work.wait()
    Swag.require(burst.receipts.count == burst.keys.count and cache.stats().published == burst.keys.count)
    Swag.require(cache.stats().sharedPublished == burst.keys.count)
    Swag.check(tier.queuedWrites == 0 and tier.queuedBytes == 0)
    Swag.check(writes.pending == 0 and writes.bytes == 0)
    for receipt, index in burst.receipts
    {
        Swag.require(receipt.state() == .Committed)
        let bytes    = expect File.readAllBytes(cache.localPath(cooker, burst.keys[index]).toString())
        let expected = cookPack(cooker, burst.keys[index], "payload")
        Swag.require(bytes.toSlice() == expected.toSlice())
        let copy = expect File.readAllBytes(Path.combine(shared, Cook.Cache.fileName(cooker, burst.keys[index])))
        Swag.require(copy.toSlice() == expected.toSlice())
    }
}

// A decode hands its receipt to the load, and each reader of the load takes its own reference. The
// receipt then lives for its last holder, whichever of the load and its readers leaves first.
#test
{
    let receipt = Cook.Publication.create()
    let outcome = receipt.outcome.get()
    let source  = ref receipt
    var loader  = Streaming.Loader.create({manual: true})
    let request = loader.request({decode: func|source|(context: *Streaming.DecodeContext)
    {
        context.output.add("mesh")
        context.publication = deref source
    }})

    Swag.require(loader.publication(request).state() == .Unqueued)
    loader.waitFor(request)
    Swag.require(receipt.outcome.ownerCount() == 2)
    scope
    {
        let first  = loader.publication(request)
        let second = loader.publication(request)
        Swag.require(receipt.outcome.ownerCount() == 4 and
                     first.outcome.get() == outcome and
                     second.state() == .Pending)
    }

    Swag.require(receipt.outcome.ownerCount() == 2)
    let kept = loader.publication(request)
    loader.release(request)
    Swag.require(receipt.outcome.ownerCount() == 2 and kept.state() == .Pending)
    receipt.finish(true)
    Swag.require(kept.state() == .Committed)
}

// A second cache must respect the lower limit of an active reservation. A
// retained owner keeps its claim until the last reference is released.
#test
{
    var first, second: Cook.Cache
    first.open({cookMemoryBudget: 10})
    second.open({cookMemoryBudget: 20})
    var a = first.reserveCookMemory(6)
    var owner = a
    Swag.require(a.hasValue() and not second.reserveCookMemory(5).hasValue())
    var b = second.reserveCookMemory(4)
    Swag.require(b.hasValue())
    a = {}
    Swag.require(not second.reserveCookMemory(1).hasValue())
    owner = {}
    Swag.require(not first.reserveCookMemory(7).hasValue())
    Swag.require(second.reserveCookMemory(16).hasValue())
    b = {}
    Swag.require(first.reserveCookMemory(10).hasValue())
}

// Caches opened before any publication share the directory's byte count. Optional detail
// cannot use apparent space left over in the new cache object's original snapshot.
#test
{
    const Size = 16 * 1024_u64
    let directory = CookDirectory.create("shared-local-quota")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    let options = Cook.CacheOptions{tiers: tiers, localBudget: Size + Size / 2}
    var first, second, third: Cook.Cache
    first.open(options)
    second.open(options)
    third.open(options)

    const Older = "prism-mesh-old.swagpack"
    const Current = "prism-mesh-current.swagpack"
    const Optional = "prism-texture-mip0-detail.swagpack"
    var bytes: Array!{u8}
    bytes.resize(Size)
    let a = first.putLocal(Older, bytes.toSlice())
    let b = second.putLocal(Current, bytes.toSlice())
    let c = third.putLocal(Optional, bytes.toSlice())
    Swag.require(a == .Committed and b == .Committed and c == .CacheFull)
    Swag.require(second.stats().evictedBytes == Size and third.stats().localCacheFull == 1)
    Swag.require(not File.exists(directory.file(Older)) and File.exists(directory.file(Current)))
    Swag.require(countCookFiles(directory.path, Cook.Cache.PackExtension) == 1)
}

// An atomic replacement needs space for staging, but only its final size counts against
// the cache quota. It can replace a full-sized pack without evicting an unrelated result.
#test
{
    const Size = 16 * 1024_u64
    const Replaced = "prism-mesh-replaced.swagpack"
    const Neighbor = "prism-mesh-neighbor.swagpack"
    let directory = CookDirectory.create("replacement-quota")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, localBudget: 3 * Size})

    var bytes: Array!{u8}
    bytes.resize(2 * Size)
    let first = cache.putLocal(Replaced, bytes.toSlice()[until Size])
    let neighbor = cache.putLocal(Neighbor, bytes.toSlice()[until Size])
    Swag.require(first == .Committed and neighbor == .Committed)
    bytes[0] = 17
    let growing = cache.putLocal(Replaced, bytes.toSlice())
    Swag.check(growing == .Committed and File.exists(directory.file(Neighbor)))

    bytes[0] = 23
    let replacing = cache.putLocal(Replaced, bytes.toSlice())
    Swag.require(replacing == .Committed)
    let stored = expect File.readAllBytes(directory.file(Replaced))
    Swag.check(stored.toSlice() == bytes.toSlice())
    Swag.check(File.exists(directory.file(Neighbor)) and cache.stats().evicted == 0)
}

// A process may have opened its cache before another writer published anything. After a
// handoff it must count the other writer's results before admitting its own pack.
#test
{
    const Size = 16 * 1024_u64
    let directory = CookDirectory.create("local-writer-handoff")
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory.path.toString()}], localBudget: Size + Size / 2})
    const Older = "prism-mesh-first-process.swagpack"
    const Newer = "prism-mesh-next-process.swagpack"
    var bytes: Array!{u8}
    bytes.resize(Size)
    scope
    {
        let path = directory.file(".prism-cook.lock")
        var writer = expect Cook.tryLockLocalWriter(path)
        Swag.require(writer.isOpen())
        let busy = expect Cook.tryLockLocalWriter(path)
        Swag.require(not busy.isOpen())
        let owner = Guid128.random()
        expect writer.writeAll(Slice.asBytes(owner.words))
        discard expect File.writeAllBytes(directory.file(Older), bytes.toSlice())
    }

    let committed = cache.putLocal(Newer, bytes.toSlice())
    Swag.require(committed == .Committed and cache.stats().evictedBytes == Size)
    Swag.require(not File.exists(directory.file(Older)) and File.exists(directory.file(Newer)))
}

// Driver pipeline data contributes to the same directory quota as shader packs.
#test
{
    let directory = CookDirectory.create("cook-pipeline-quota")
    let name = "vulkan-1-2-3.cache"
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory.path.toString()}], localBudget: 8, localFreeSpaceReserve: 0})
    let first = cache.putLocal(name, "abcd")
    let second = cache.putLocal(name, "uvwxyz")
    Swag.require(first == .Committed and second == .Committed)
    Swag.require(cache.putLocal(name, "too large") == .CacheFull)
    let data = expect File.readAllBytes(directory.file(name))
    Swag.require(data.toSlice() == cast([..] const u8, "uvwxyz"))
    Swag.check(cache.tiers[0].local!.used == 6)
}

// A large pack is written from its layout, without its bytes in one buffer, and reads the parts
// where their owner holds them: the file is the one [[Prism.Streaming.Pack.Writer.finish]] returns.
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = CookDirectory.create("direct-pack")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    var cache: Cook.Cache
    cache.open({tiers: tiers})

    let cooker = Cook.Cooker{name: "test", version: 1}
    let key    = expect cache.keyOf(Cook.Recipe{cooker: cooker})
    var large  = testNoiseBytes(70 * 1024 * 1024, 1)
    var tail   = testNoiseBytes(100_000, 2)
    let parts: [3] [..] const u8 = [large[0 until 1000], large[1000 until large.count], tail.toSlice()]

    var borrowed = Streaming.Pack.Writer.create(1, 2)
    borrowed.addBorrowed(1, "resource", parts)
    borrowed.addRawBorrowed(1, "raw", parts, [], 2)
    var copied = Streaming.Pack.Writer.create(1, 2)
    copied.add(1, "resource", parts)
    copied.addRaw(1, "raw", parts, [], 2)
    let expected = copied.finish()

    let publication = cache.enqueuePublication(cooker, key, ref borrowed)
    Swag.require(publication.state() == .Committed)
    let written = expect File.readAllBytes(Path.combine(directory.path.toString(), Cook.Cache.fileName(cooker, key)))
    Swag.require(written.count == expected.count)
    Swag.require(Memory.compare(unwrap written.buffer, unwrap expected.buffer, expected.count) == 0)
}
