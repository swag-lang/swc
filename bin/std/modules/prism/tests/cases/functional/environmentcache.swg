#global private

using Core, Assets

// Returns a directory of its own under the temporary directory of the test run.
func freshCacheDirectory()->String
{
    let name = Format.toString("prism-environment-cache-%{X016}", Guid64.random().value)
    return Path.combine(Env.getSpecialDirectory(.Temp), name)
}

// Opens `cook` on `directory`, its one tier, which keeps at most `budget` bytes (zero for no bound).
func openCook(cook: *Cook.Cache, directory: string, budget: u64 = 0)
{
    let tiers: [1] Cook.Tier = [{path: directory}]
    cook.open({tiers: tiers, localBudget: budget})
}

// Returns a key that depends on `value`.
func testKey(value: u64)->Cook.Key
{
    var builder = Cook.KeyBuilder.create(EnvironmentCache.cookerFor(.Environment))
    builder.addNumber("value", value)
    return builder.finish()
}

// Returns a payload of `count` bytes that depend on `seed`.
func payloadBytes(count: u64, seed: u8)->Array!{u8}
{
    var result: #returntype
    for i in count
    {
        result.add(cast(u8, (i * 7 + seed) & 0xFF))
    }

    return result
}

// Returns `count` bytes of noise that depend on `seed`, which compression does not shrink: every
// pack of the same count has the same size.
func noiseBytes(count: u64, seed: u32)->Array!{u8}
{
    var result: #returntype
    result.resize(count)
    var state = seed * #wrap 2654435761 + #wrap 1
    for i in count
    {
        state     = state * #wrap 1664525 + #wrap 1013904223
        result[i] = cast(u8, state >> 24)
    }

    return result
}

// Hands a copy of `payload` to `cache`, to write on a worker as the result of `kind` and `key`.
func writeCopy(cache: *EnvironmentCache, kind: BakeKind, key: Cook.Key, payload: [..] const u8)
{
    var bytes: Array!{u8}
    bytes.add(payload)
    cache.write(kind, key, #move bytes)
}

// Writes `payload` under `key` and waits until it is on disk.
func writeNow(cache: *EnvironmentCache, key: Cook.Key, payload: [..] const u8)
{
    writeCopy(cache, .Environment, key, payload)
    cache.wait()
}

// Returns the size of the file `path`.
func fileSize(path: string)->u64
{
    let info = expect File.info(path)
    return info.size
}

// Returns whether the file `path` holds `bytes`.
func sameBytes(path: string, bytes: [..] const u8)->bool
{
    var stream = expect File.open(path, .Open, .Read, .Read | .Delete)
    if (expect stream.size()) != bytes.count
    {
        return false
    }

    var read: Array!{u8}
    read.resize(bytes.count)
    let complete = expect stream.readExact(read.toSlice())
    return complete and read.toSlice() == bytes
}

// Some filesystems round write times to two seconds; wait beyond that before ordering eviction.
func pause() => Threading.Thread.sleep(Time.Duration.fromMilliseconds(2100))

// A payload written under a key reads back from a cooked pack, under that key and kind only, as
// a second cache over the same directory finds it once the write is done. A read of the cache that
// wrote it waits for the write.
#test
{
    let directory = freshCacheDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openCook(ref cook, directory)
    var cache   = EnvironmentCache{cook: ref cook}
    let one     = testKey(1)
    let payload = payloadBytes(200_000, 3)
    Swag.require(cache.read(.Environment, one).isEmpty())
    writeCopy(ref cache, .Environment, one, payload.toSlice())
    Swag.require(cache.stats.writes == 1)
    Swag.require(cache.read(.Environment, one).toSlice() == payload.toSlice())

    var warmCook: Cook.Cache
    openCook(ref warmCook, directory)
    var warm = EnvironmentCache{cook: ref warmCook}
    Swag.require(warm.read(.Environment, one).toSlice() == payload.toSlice())
    Swag.require(warm.read(.BrdfTable, one).isEmpty() and warm.read(.Environment, testKey(2)).isEmpty())
    Swag.require(warm.stats.reads == 1 and cache.stats.reads == 1)

    let index = expect Streaming.Pack.Index.load(cache.path(.Environment, one))
    Swag.require(index.producer == EnvironmentCache.cookerFor(.Environment).producer() and index.key == one.value64())
    Swag.require(index.resourceKind(index.find("environment")) == cast(u32, CookedSection.Environment))
}

// A file of the earlier format, with the `PRISMIBL` header, is a miss; the next write replaces it
// once, and it reads back from then on.
#test
{
    let directory = freshCacheDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openCook(ref cook, directory)
    var cache   = EnvironmentCache{cook: ref cook}
    let nine    = testKey(9)
    let payload = payloadBytes(1000, 5)
    let path    = cache.path(.BrdfTable, nine)

    // The earlier layout: magic, version, kind, key, payload size and hash, then the payload.
    var old:    Array!{u8}
    let header: [5] u64 = [0x4C42494D53495250, 1 | (2_u64 << 32), 9, payload.count, Hash.xxHash64(payload.toSlice())]
    old.add(Swag.makeSlice(cast([*] const u8, header.buffer), #sizeof(header)))
    old.add(payload.toSlice())
    expect Directory.create(directory, true)
    discard expect File.writeAllBytes(path, old.toSlice())

    Swag.require(cache.read(.BrdfTable, nine).isEmpty() and cache.stats.reads == 0)
    writeCopy(ref cache, .BrdfTable, nine, payload.toSlice())
    Swag.require(cache.read(.BrdfTable, nine).toSlice() == payload.toSlice())
    Swag.require(cache.stats.reads == 1 and cache.stats.writes == 1)
}

// A damaged chunk, a file cut short, another format version, or a pack written by another
// producer is a miss.
#test
{
    let directory = freshCacheDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openCook(ref cook, directory)
    var cache   = EnvironmentCache{cook: ref cook}
    let four    = testKey(4)
    let payload = payloadBytes(150_000, 1)
    let path    = cache.path(.Environment, four)

    func rewrite(path: string, change: func||(*Array!{u8}, Streaming.Pack.Index))
    {
        let index = expect Streaming.Pack.Index.load(path)
        var bytes = expect File.readAllBytes(path)
        change(ref bytes, index)
        discard expect File.writeAllBytes(path, bytes.toSlice())
    }

    writeNow(ref cache, four, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, index: Streaming.Pack.Index)
    {
        let chunk = index.chunk(1)
        (deref bytes)[chunk.fileOffset + chunk.storedSize / 2] ^= 0x10
    })
    Swag.require(cache.read(.Environment, four).isEmpty())

    writeNow(ref cache, four, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, _: Streaming.Pack.Index) { bytes.resize(bytes.count - 16) })
    Swag.require(cache.read(.Environment, four).isEmpty())

    writeNow(ref cache, four, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, _: Streaming.Pack.Index) { (deref bytes)[8] += 1 })
    Swag.require(cache.read(.Environment, four).isEmpty())

    var writer = Streaming.Pack.Writer.create(EnvironmentCache.cookerFor(.Environment).producer() + 1, four.value64())
    let parts: [1] [..] const u8 = [payload.toSlice()]
    writer.add(cast(u32, CookedSection.Environment), "environment", parts)
    expect writer.save(path)
    Swag.require(cache.read(.Environment, four).isEmpty())

    writeNow(ref cache, four, payload.toSlice())
    Swag.require(cache.read(.Environment, four).toSlice() == payload.toSlice() and cache.stats.reads == 1)
}

// The local tier keeps its budget by evicting the files used least recently, and a read counts as
// a use: whether the budget is met when the cook cache opens or after a write.
#test
{
    let directory = freshCacheDirectory()
    defer catch Directory.delete(directory, true)
    var keys: [5] Cook.Key
    for i in 5
    {
        keys[i] = testKey(100 + i)
    }

    var unbounded: Cook.Cache
    openCook(ref unbounded, directory)
    var first = EnvironmentCache{cook: ref unbounded}
    for i in 3
    {
        writeNow(ref first, keys[i], noiseBytes(20_000, cast(u32, i)).toSlice())
        pause()
    }

    // The first is read again: the second is now the least recently used.
    Swag.require(first.read(.Environment, keys[0]).count == 20_000)
    pause()
    writeNow(ref first, keys[3], noiseBytes(20_000, 3).toSlice())
    pause()

    let size = fileSize(first.path(.Environment, keys[0]))
    for i in 4
    {
        Swag.require(fileSize(first.path(.Environment, keys[i])) == size)
    }

    // Four files over a budget of three and a half: opening evicts the second.
    var bounded: Cook.Cache
    openCook(ref bounded, directory, size * 7 / 2)
    var second = EnvironmentCache{cook: ref bounded}
    Swag.require(bounded.stats().evicted == 1 and not File.exists(second.path(.Environment, keys[1])))

    // The third is read; a fifth write evicts the least recently used, now the first.
    Swag.require(second.read(.Environment, keys[2]).count == 20_000)
    pause()
    writeNow(ref second, keys[4], noiseBytes(20_000, 4).toSlice())
    Swag.require(bounded.stats().evicted == 2 and bounded.stats().evictedBytes == size * 2)
    Swag.require(second.read(.Environment, keys[0]).isEmpty() and second.read(.Environment, keys[1]).isEmpty())
    for i in 2 to 4
    {
        Swag.require(second.read(.Environment, keys[i]).toSlice() == noiseBytes(20_000, cast(u32, i)).toSlice())
    }
}

// A file of a key no longer computed, as after a driver or shader update, is never read again and
// goes first when the budget is exceeded. The first write removes the files of the format before
// the cook cache, which no key reads, and leaves other files alone.
#test
{
    let directory = freshCacheDirectory()
    defer catch Directory.delete(directory, true)
    expect Directory.create(directory, true)
    let legacy: [2] string = ["environment-0123456789ABCDEF.prismibl", "brdf-FEDCBA9876543210.prismibl"]
    for name in legacy
    {
        discard expect File.writeAllBytes(Path.combine(directory, name), payloadBytes(100, 1).toSlice())
    }

    discard expect File.writeAllBytes(Path.combine(directory, "notes.txt"), payloadBytes(100, 2).toSlice())

    var unbounded: Cook.Cache
    openCook(ref unbounded, directory)
    var cache = EnvironmentCache{cook: ref unbounded}
    let old   = testKey(7)
    writeNow(ref cache, old, noiseBytes(20_000, 7).toSlice())
    for name in legacy
    {
        Swag.require(not File.exists(Path.combine(directory, name)))
    }

    Swag.require(File.exists(Path.combine(directory, "notes.txt")))
    pause()

    // The current keys are written, then used by each run.
    let current: [2] Cook.Key = [testKey(8), testKey(9)]
    for key, i in current
    {
        writeNow(ref cache, key, noiseBytes(20_000, cast(u32, 8 + i)).toSlice())
        pause()
    }

    for key in current
    {
        Swag.require(cache.read(.Environment, key).count == 20_000)
    }

    let size = fileSize(cache.path(.Environment, old))
    var bounded: Cook.Cache
    openCook(ref bounded, directory, size * 5 / 2)
    var later = EnvironmentCache{cook: ref bounded}
    Swag.require(bounded.stats().evicted == 1 and not File.exists(later.path(.Environment, old)))
    for key in current
    {
        Swag.require(later.read(.Environment, key).count == 20_000)
    }
}

// A write happens on a worker, through a temporary file renamed over the final one: a reader that
// polls the file while it is written finds nothing or the whole file, never a part. Dropping the
// cache waits for the writes in flight.
#test
{
    let directory = freshCacheDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openCook(ref cook, directory)
    let key     = testKey(11)
    let payload = noiseBytes(4 * 1024 * 1024, 11)

    var whole: Array!{u8}
    scope
    {
        var cache = EnvironmentCache{cook: ref cook}
        writeNow(ref cache, key, payload.toSlice())
        whole = expect File.readAllBytes(cache.path(.Environment, key))
    }

    var cache = EnvironmentCache{cook: ref cook}
    let path  = cache.path(.Environment, key)
    for 3
    {
        expect File.delete(path)
        writeCopy(ref cache, .Environment, key, payload.toSlice())
        let job = cache.pending.back()
        var waiting: Time.Stopwatch
        waiting.start()
        while job.work.isPending() and waiting.elapsedMilliseconds() < 60_000
        {
            if File.exists(path)
            {
                Swag.require(sameBytes(path, whole.toSlice()), "a reader saw a file partly written")
            }

            Threading.Thread.yield()
        }

        Swag.require(not job.work.isPending(), "the environment cache write did not finish")
        cache.wait()
        Swag.require(sameBytes(path, whole.toSlice()))
    }

    for file in expect Directory.enumerateFilePaths(directory)
    {
        Swag.require((Path.extension(deref file) orelse "") != ".tmp", "a temporary file stayed behind")
    }

    // A write still in flight when the cache drops is on disk once it has.
    expect File.delete(path)
    scope
    {
        var dropped = EnvironmentCache{cook: ref cook}
        writeCopy(ref dropped, .Environment, key, payload.toSlice())
    }

    Swag.require(sameBytes(path, whole.toSlice()))
    Swag.require(cache.stats.writes == 3)
}
