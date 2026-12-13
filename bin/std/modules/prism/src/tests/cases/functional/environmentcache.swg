#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Assets

// Returns a directory of its own under the temporary directory of the test run.
func freshCacheDirectory()->String
{
    let name = Format.toString("prism-environment-cache-%{X016}", Guid64.random().value)
    return Path.combine(Env.getSpecialDirectory(.Temp), name)
}

// Opens `cook` on `directory`, its one tier.
func openCook(cook: *Cook.Cache, directory: string)
{
    let tiers: [1] Cook.Tier = [{path: directory}]
    cook.open({tiers: tiers})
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

// A payload written under a key reads back from a cooked pack, under that key and kind only, as
// a second cache over the same directory finds it.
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
    cache.write(.Environment, one, payload.toSlice())
    Swag.require(cache.stats.writes == 1)

    var warmCook: Cook.Cache
    openCook(ref warmCook, directory)
    var warm = EnvironmentCache{cook: ref warmCook}
    Swag.require(warm.read(.Environment, one).toSlice() == payload.toSlice())
    Swag.require(warm.read(.BrdfTable, one).isEmpty() and warm.read(.Environment, testKey(2)).isEmpty())
    Swag.require(warm.stats.reads == 1)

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
    cache.write(.BrdfTable, nine, payload.toSlice())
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

    cache.write(.Environment, four, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, index: Streaming.Pack.Index)
    {
        let chunk = index.chunk(1)
        (deref bytes)[chunk.fileOffset + chunk.storedSize / 2] ^= 0x10
    })
    Swag.require(cache.read(.Environment, four).isEmpty())

    cache.write(.Environment, four, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, _: Streaming.Pack.Index) { bytes.resize(bytes.count - 16) })
    Swag.require(cache.read(.Environment, four).isEmpty())

    cache.write(.Environment, four, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, _: Streaming.Pack.Index) { (deref bytes)[8] += 1 })
    Swag.require(cache.read(.Environment, four).isEmpty())

    var writer = Streaming.Pack.Writer.create(EnvironmentCache.cookerFor(.Environment).producer() + 1, four.value64())
    let parts: [1] [..] const u8 = [payload.toSlice()]
    writer.add(cast(u32, CookedSection.Environment), "environment", parts)
    expect writer.save(path)
    Swag.require(cache.read(.Environment, four).isEmpty())

    cache.write(.Environment, four, payload.toSlice())
    Swag.require(cache.read(.Environment, four).toSlice() == payload.toSlice() and cache.stats.reads == 1)
}
