#global #[Swag.StrictSafety]
#global private

using Core, Swag

#test
{
    const Baker = Cook.Cooker{name: "adaptive-mesh", version: 1}
    let directory = CookDirectory.create("adaptive-representations")
    let local = directory.path.toString()
    var keyBuilder = Cook.KeyBuilder.create(Baker)
    let key = keyBuilder.finish()
    let name = Cook.Cache.fileName(Baker, key)
    let standard = directory.file(name)
    let compact = directory.file(Cook.compactPackName(name))

    var payload: Array!{u8}
    payload.resize(8 * Streaming.Pack.ChunkSize)
    for i in payload.count
    {
        payload[i] = cast(u8, i % 23)
    }

    var writer = Streaming.Pack.Writer.create(Baker.producer(), key.value64())
    let parts: [2] [..] const u8 = [payload.toSlice()[until 4 * Streaming.Pack.ChunkSize],
                                   payload.toSlice()[4 * Streaming.Pack.ChunkSize to]]
    writer.addRaw(1, "mesh", parts, [], prefixParts: 1)
    writer.add(1, "metadata", [cast([..] const u8, "existing compression")])
    let pack = writer.finish()
    var cache: Cook.Cache
    cache.open({tiers: [{path: local}], adaptiveLocal: true, localFreeSpaceReserve: 0})
    let published = cache.putLocal(name, pack.toSlice())
    Swag.require(published == .Committed)
    cache.options.localBudget = pack.count / 2
    let future = Time.Timestamp.fromTicks(Time.Timestamp.utcNow().ticks + 2 * Time.TicksPerMinute)

    var files = Streaming.FileSource.create({direct: true})
    scope
    {
        var source: Streaming.Pack.Source
        let index = expect Streaming.Pack.Index.load(standard)
        source.open(index, standard, ref files, localCook: true)
        cache.evictAt(future)
        Swag.require(File.exists(standard) and not File.exists(compact))
    }

    cache.evictAt(future)
    Swag.require(not File.exists(standard) and File.exists(compact))
    let compactHit = cache.lookup(Baker, key)
    Swag.require(compactHit.path == compact and cache.stats().compacted == 1)
    let kept = expect cache.entries(0)
    Swag.require(kept.count == 1 and kept[0].key == key and kept[0].size < pack.count / 2)

    scope
    {
        var source: Streaming.Pack.Source
        let index = expect Streaming.Pack.Index.load(compact)
        Swag.require(index.chunk(0).codec == .Zstd)
        source.open(index, compact, ref files, localCook: true)
        let recovered = expect source.readResource("mesh")
        Swag.check(recovered.toSlice() == payload.toSlice())
        cache.options.localBudget = pack.count * 2
        let stillOpen = cache.lookup(Baker, key)
        Swag.require(stillOpen.path == compact and not File.exists(standard))
    }

    let visible = cache.lookup(Baker, key, null, coalesceTouch: true)
    Swag.require(visible.path == compact and not File.exists(standard))
    cache.serviceLocalPromotion()
    let revived = cache.lookup(Baker, key)
    Swag.require(revived.path == standard and not File.exists(compact))
    let raw = expect File.readAllBytes(standard)
    Swag.check(raw.toSlice() == pack.toSlice() and cache.stats().promoted == 1)

    cache.options.localBudget = pack.count / 2
    cache.evictAt(future)
    let compactAgain = cache.lookup(Baker, key)
    Swag.require(compactAgain.path == compact)
    let compactSize = expect File.info(compact)
    Swag.check(compactSize.size == kept[0].size)
    cache.options.localBudget = pack.count * 2
    let promotedAgain = cache.lookup(Baker, key)
    Swag.require(promotedAgain.path == standard)
    let again = expect File.readAllBytes(standard)
    Swag.check(again.toSlice() == pack.toSlice())
    Swag.check(cache.stats().cookMemoryReserved == 0)
}

#test
{
    const Baker = Cook.Cooker{name: "adaptive-sharing", version: 1}
    let directory = CookDirectory.create("adaptive-shared-eviction")
    let local = directory.file("local")
    let shared = directory.file("shared")
    var keyBuilder = Cook.KeyBuilder.create(Baker)
    keyBuilder.addNumber("scene", 1)
    let onlyLocal = keyBuilder.finish()
    keyBuilder = Cook.KeyBuilder.create(Baker)
    keyBuilder.addNumber("scene", 2)
    let copied = keyBuilder.finish()
    let a = cookPack(Baker, onlyLocal, testNoiseBytes(20_000, 1).toSlice())
    let b = cookPack(Baker, copied, testNoiseBytes(20_000, 2).toSlice())

    var cache: Cook.Cache
    cache.open({tiers: [{path: local}, {path: shared, shared: true}], adaptiveLocal: true,
                localFreeSpaceReserve: 0, sharedTimeout: PatientTimeout})
    let localWrite = cache.putLocal(Cook.Cache.fileName(Baker, onlyLocal), a.toSlice())
    Swag.require(localWrite == .Committed)
    cache.publish(Baker, copied, b.toSlice())
    cache.tiers[1].work.wait()
    Swag.require(cache.stats().sharedPublished == 1)

    cache.options.localBudget = Math.max(a.count, b.count) + 4096
    cache.evict()
    Swag.require(File.exists(cache.localPath(Baker, onlyLocal)))
    Swag.check(not File.exists(cache.localPath(Baker, copied)))
    Swag.check(cache.stats().sharedBackedEvicted == 1)

    cache.options.copyShared = false
    let recovered = cache.lookup(Baker, copied)
    Swag.check(recovered.tier == 1 and not cache.lookupUsesLocalFile(ref recovered))
}

// Two content keys that originally shared a stripe can now be evicted separately.
#test
{
    const Baker = Cook.Cooker{name: "adaptive-distinct", version: 1}
    var keys: HashTable!{u64, Cook.Key}
    var first, second: Cook.Key
    for seed in 257
    {
        var builder: Cook.KeyBuilder
        builder.addNumber("seed", seed)
        let key = builder.finish()
        let stripe = Hash.xxHash64(Cook.Cache.fileName(Baker, key).toSlice()) % 256
        if let match = keys.tryFind(stripe)
        {
            first = match.value
            second = key
            break
        }
        keys.add(stripe, key)
    }
    Swag.require(not first.isEmpty() and not second.isEmpty())

    let directory = CookDirectory.create("cook-independent-leases")
    let local = directory.file("local")
    var cache: Cook.Cache
    cache.open({tiers: [{path: local}], adaptiveLocal: true, localFreeSpaceReserve: 0})
    let one = cookPack(Baker, first, "first")
    let two = cookPack(Baker, second, "second")
    cache.publish(Baker, first, one.toSlice())
    cache.publish(Baker, second, two.toSlice())
    let firstPath = cache.localPath(Baker, first)
    let secondPath = cache.localPath(Baker, second)
    let lease = expect Cook.PackLease.pin(firstPath)
    Swag.require(lease.slot != null)
    cache.options.localBudget = one.count
    cache.evict()
    Swag.require(File.exists(firstPath) and not File.exists(secondPath))
}
