#global private

using Core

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

    Swag.check(cache.stats().sharedPublished == 8)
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
