#global private

using Core, Swag

private func sampleCompactPack(path, resource: string, offset: u64, output: [..] u8, compact: bool)
{
    let index = expect Streaming.Pack.Index.load(path)
    var files = Streaming.FileSource.create({direct: true})
    var source: Streaming.Pack.Source
    source.open(index, path, ref files, localCook: true)
    var loader = Streaming.Loader.create({manual: true})
    let request = loader.requestInto({source: ref source, resource: resource, offset: offset, size: output.count}, output, func||() {})
    loader.waitFor(request)
    let bytes = loader.data(request)
    Swag.require(loader.state(request) == .Ready and bytes.buffer == output.buffer and bytes.count == output.count)
    Console.println(Format.toString("PACK compact=% backend=% caller-bytes=%", compact, files.backend(), bytes.count))
    loader.release(request)
}

#test
{
    let local = Env.variable("PRISM_ADAPTIVE_DIRECTORY")
    if local.isEmpty()
    {
        return
    }

    let cooker = MeshCook.cooker()
    let key = expect Cook.Key.parse(Env.variable("PRISM_ADAPTIVE_KEY"))
    let name = Cook.Cache.fileName(cooker, key)
    let path = Path.combine(local, name)
    let index = expect Streaming.Pack.Index.load(path)
    let initial = index.fileSize()
    Swag.require(initial > 512 * 1024)
    var resource: String
    var offset = 0_u64
    for entry in index.resourceCount()
    {
        let chunks = index.resourceChunks(cast(u32, entry))
        for chunk in chunks.first until chunks.first + chunks.count
        {
            let item = index.chunk(chunk)
            if item.codec == .None and item.outputSize >= 4096
            {
                resource = index.resourceName(cast(u32, entry))
                offset = item.start
                break
            }
        }
        if not resource.isEmpty()
        {
            break
        }
    }
    Swag.require(not resource.isEmpty())
    var arena: Streaming.StagingArena
    let baseline = arena.take(4096)
    let sample = arena.take(4096)
    defer arena.give(baseline)
    defer arena.give(sample)
    sampleCompactPack(path, resource, offset, baseline.bytes(4096), false)

    var cache: Cook.Cache
    cache.open({tiers: [{path: local}], adaptiveLocal: true, localFreeSpaceReserve: 0})
    cache.options.localBudget = initial * 9 / 10
    var time: Time.Stopwatch
    time.start()
    cache.evictAt(Time.Timestamp.fromTicks(Time.Timestamp.utcNow().ticks + 2 * Time.TicksPerMinute))
    let compactMs = time.elapsedMilliseconds()
    let cold = cache.lookup(cooker, key)
    Swag.require(cold.isHit() and Cook.isCompactPack(cold.path))
    sampleCompactPack(cold.path, resource, offset, sample.bytes(4096), true)
    Swag.check(baseline.bytes(4096) == sample.bytes(4096))

    cache.options.localBudget = initial * 2
    time.start()
    let ready = cache.lookup(cooker, key)
    let promoteMs = time.elapsedMilliseconds()
    Swag.require(ready.path == path)
    sampleCompactPack(ready.path, resource, offset, sample.bytes(4096), false)
    Swag.check(baseline.bytes(4096) == sample.bytes(4096))
    let stats = cache.stats()
    Console.println(Format.toString("PACK raw-bytes=% compact-bytes=% compact-ms=% promote-ms=% cook-memory-peak=%",
                                    initial, initial - stats.compactedBytes, compactMs, promoteMs, stats.cookMemoryPeak))
}
