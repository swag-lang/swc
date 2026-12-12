#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Returns a cache in a directory of its own under the temporary directory of the test run.
func freshCache()->EnvironmentCache
{
    let name = Format.toString("prism-environment-cache-%{X016}", Guid64.random().value)
    return {directory: Path.combine(Env.getSpecialDirectory(.Temp), name)}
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
    var cache = freshCache()
    defer catch Directory.delete(cache.directory, true)
    let payload = payloadBytes(200_000, 3)
    Swag.require(cache.read(.Environment, 1).isEmpty())
    cache.write(.Environment, 1, payload.toSlice())
    Swag.require(cache.stats.writes == 1)

    var warm = EnvironmentCache{directory: cache.directory}
    Swag.require(warm.read(.Environment, 1).toSlice() == payload.toSlice())
    Swag.require(warm.read(.BrdfTable, 1).isEmpty() and warm.read(.Environment, 2).isEmpty())
    Swag.require(warm.stats.reads == 1)

    let index = expect Streaming.PackIndex.load(cache.path(.Environment, 1))
    Swag.require(index.producer == cookedProducer() and index.key == 1)
    Swag.require(index.resourceKind(index.find("environment")) == cast(u32, CookedSection.Environment))
}

// A file of the earlier format, with the `PRISMIBL` header, is a miss; the next write replaces it
// once, and it reads back from then on.
#test
{
    var cache = freshCache()
    defer catch Directory.delete(cache.directory, true)
    let payload = payloadBytes(1000, 5)
    let path    = cache.path(.BrdfTable, 9)

    // The earlier layout: magic, version, kind, key, payload size and hash, then the payload.
    var old: Array!{u8}
    let header: [5] u64 = [0x4C42494D53495250, 1 | (2_u64 << 32), 9, payload.count, Hash.xxHash64(payload.toSlice())]
    old.add(Swag.makeSlice(cast([*] const u8, header.buffer), #sizeof(header)))
    old.add(payload.toSlice())
    expect Directory.create(cache.directory, true)
    discard expect File.writeAllBytes(path, old.toSlice())

    Swag.require(cache.read(.BrdfTable, 9).isEmpty() and cache.stats.reads == 0)
    cache.write(.BrdfTable, 9, payload.toSlice())
    Swag.require(cache.read(.BrdfTable, 9).toSlice() == payload.toSlice())
    Swag.require(cache.stats.reads == 1 and cache.stats.writes == 1)
}

// A damaged chunk, a file cut short, another format version, or a pack written by another
// producer is a miss.
#test
{
    var cache = freshCache()
    defer catch Directory.delete(cache.directory, true)
    let payload = payloadBytes(150_000, 1)
    let path    = cache.path(.Environment, 4)

    func rewrite(path: string, change: func||(*Array!{u8}, Streaming.PackIndex))
    {
        let index = expect Streaming.PackIndex.load(path)
        var bytes = expect File.readAllBytes(path)
        change(ref bytes, index)
        discard expect File.writeAllBytes(path, bytes.toSlice())
    }

    cache.write(.Environment, 4, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, index: Streaming.PackIndex)
    {
        let chunk = index.chunk(1)
        (deref bytes)[chunk.fileOffset + chunk.storedSize / 2] ^= 0x10
    })
    Swag.require(cache.read(.Environment, 4).isEmpty())

    cache.write(.Environment, 4, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, _: Streaming.PackIndex) { bytes.resize(bytes.count - 16) })
    Swag.require(cache.read(.Environment, 4).isEmpty())

    cache.write(.Environment, 4, payload.toSlice())
    rewrite(path, func(bytes: *Array!{u8}, _: Streaming.PackIndex) { (deref bytes)[8] += 1 })
    Swag.require(cache.read(.Environment, 4).isEmpty())

    var writer = Streaming.PackWriter.create(cookedProducer() + 1, 4)
    let parts: [1] [..] const u8 = [payload.toSlice()]
    writer.add(cast(u32, CookedSection.Environment), "environment", parts)
    expect writer.save(path)
    Swag.require(cache.read(.Environment, 4).isEmpty())

    cache.write(.Environment, 4, payload.toSlice())
    Swag.require(cache.read(.Environment, 4).toSlice() == payload.toSlice() and cache.stats.reads == 1)
}
