#global private

using Swag, Core

// Section kinds of the packs the tests write.
const TextureKind = 1_u32
const BufferKind  = 2_u32

// Returns `count` bytes that Zstandard compresses well when `compressible`, and noise otherwise,
// each depending on `seed` and its position.
func testBytes(count: u64, seed: u32, compressible: bool)->Array!{u8}
{
    if not compressible
    {
        return testNoiseBytes(count, seed)
    }

    var result: #returntype
    result.resize(count)
    for i in count
    {
        result[i] = cast(u8, (i / 97 + seed) & 0xFF)
    }

    return result
}

// The parts of the test pack: a texture whose levels are stored smallest first, the tail
// sharing a chunk, the large levels spanning several chunks, one of them incompressible; and a
// buffer of two ranges.
struct TestPack
{
    levels: Array!{Array!{u8}}
    ranges: Array!{Array!{u8}}
    bytes:  Array!{u8}
}

func testPack()->TestPack
{
    var result:     #returntype
    let levelSizes: [6] u64 = [16, 64, 256, 1024, 100_000, 300_000]
    for size, i in levelSizes
    {
        result.levels.add(testBytes(size, cast(u32, i), i != 4))
    }

    result.ranges.add(testBytes(70_000, 10, true))
    result.ranges.add(testBytes(5, 11, false))

    var writer = Streaming.Pack.Writer.create(producer: 7, key: 0x1234)
    var levels: Array!{#type [..] const u8}
    for level in result.levels
    {
        levels.add(level.toSlice())
    }

    var ranges: Array!{#type [..] const u8}
    for range in result.ranges
    {
        ranges.add(range.toSlice())
    }

    writer.add(BufferKind, "buffer", ranges.toSlice())
    writer.add(TextureKind, "texture", levels.toSlice(), "RGBA 300x300")
    result.bytes = writer.finish()
    return result
}

// Name lookup follows collisions across the last slot and still stops on a miss.
#test
{
    var names: Array!{String}
    for number in 256_u32
    {
        var name = Format.toString("page-%", number)
        if (Hash.hash32(name.toString()) & 3) == 3
        {
            names.add(#move name)
            if names.count == 3
            {
                break
            }
        }
    }

    Swag.require(names.count == 3)
    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.add(BufferKind, names[0].toString(), [])
    writer.add(BufferKind, names[1].toString(), [])
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    Swag.require(index.find(index.resourceName(0)) == 0)
    Swag.require(index.find(index.resourceName(1)) == 1)
    Swag.require(index.find(names[2].toString()) == Streaming.Pack.NoResource)
}

// Reads `size` bytes of `resource` from `offset` through a manual loader.
func loadRange(source: *Streaming.Pack.Source, resource: string, offset, size: u64)->struct {ok: bool, bytes: Array!{u8}}
{
    var loader  = Streaming.Loader.create({manual: true})
    let request = loader.request({source: source, resource: resource, offset: offset, size: size})
    loader.waitFor(request)
    var bytes: Array!{u8}
    let ok = loader.state(request) == .Ready
    if ok
    {
        bytes.add(loader.data(request))
    }

    loader.release(request)
    return {ok, #move bytes}
}

// Returns the bytes of resource `parts` from `offset`, `size` long.
func expected(parts: [..] const Array!{u8}, offset, size: u64)->Array!{u8}
{
    var whole: Array!{u8}
    for part in parts
    {
        whole.add(part.toSlice())
    }

    var result: #returntype
    result.add(whole.toSlice()[offset until offset + size])
    return result
}

// Returns whether `bytes` start with a pack index that parses.
func parses(bytes: [..] const u8)->bool
{
    var failure: Swag.Error
    discard catch Streaming.Pack.Index.parse(bytes) into failure
    return failure.isEmpty()
}

// A pack holds its producer, key, sections and resources, and every part reads back through a
// loader as it was written.
#test
{
    let pack  = testPack()
    let index = expect Streaming.Pack.Index.parse(pack.bytes.toSlice())
    Swag.require(index.producer == 7 and index.key == 0x1234)
    Swag.require(index.sectionCount() == 2 and
                 index.sectionKind(0) == TextureKind and
                 index.sectionKind(1) == BufferKind)
    Swag.require(index.resourceCount() == 2 and index.find("missing") == Streaming.Pack.NoResource)

    let texture = index.find("texture")
    let buffer  = index.find("buffer")
    Swag.require(index.resourceName(texture) == "texture" and index.resourceKind(texture) == TextureKind)
    Swag.require(index.resourceKind(buffer) == BufferKind and
                 index.partCount(texture) == 6 and
                 index.partCount(buffer) == 2)
    Swag.require(cast(string, index.descriptor(texture)) == "RGBA 300x300" and index.descriptor(buffer).count == 0)
    Swag.require(index.fileSize() == pack.bytes.count)

    var memory: Streaming.MemorySource
    memory.add("pack", pack.bytes.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "pack", ref memory)
    for level, i in pack.levels
    {
        let range = index.part(texture, cast(u32, i))
        Swag.require(range.size == level.count)
        let read = loadRange(ref source, "texture", range.offset, range.size)
        Swag.require(read.ok and read.bytes.toSlice() == level.toSlice())
    }

    let whole = expect source.readResource("buffer")
    Swag.require(whole.toSlice() == expected(pack.ranges.toSlice(), 0, 70_005).toSlice())
}

// Records the staging buffers submitted by pack sources with identical stored spans.
struct PackSpanSource
{
    memory:       Streaming.MemorySource
    destinations: HashSet!{u64}
    capacity:     u64
}

impl Streaming.ISource for PackSpanSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        for read in reads
        {
            discard .destinations.add(cast(u64, read.destination.buffer))
            .capacity = read.destination.count
        }

        let source: Streaming.ISource = ref .memory
        source.submit(reads, completions)
    }
}

// Mounts remain live as the caller visits each one. An idle mount releases its hold on
// the read buffer so that the next mount can reuse it, including on the way back.
#test
{
    const Mounts = 100
    const Burst  = 512 * 1024
    let bytes = testBytes(Burst, 23, true)
    var writer = Streaming.Pack.Writer.create(7, 42)
    let parts: [1] [..] const u8 = [bytes.toSlice()]
    writer.addRaw(BufferKind, "buffer", parts, [], 1)
    let stored = writer.finish()
    let index  = expect Streaming.Pack.Index.parse(stored.toSlice())
    var storage: PackSpanSource
    storage.memory.add("pack", stored.toSlice())
    var packs: [Mounts] Streaming.Pack.Source
    for ref pack in packs
    {
        pack.openBorrowed(ref index, "pack", ref storage)
        let loaded = expect pack.readResource("buffer")
        Swag.require(loaded.toSlice() == bytes.toSlice())
    }

    let revisited = expect packs[0].readResource("buffer")
    Swag.require(revisited.toSlice() == bytes.toSlice())
    Console.printf("pack staging after % mounts: % distinct read buffers, % bytes each\n", Mounts, storage.destinations.count, storage.capacity)
    Swag.require(storage.destinations.count == 1, "idle pack sources held separate staging buffers")
}

// Cancelling a read leaves its block with the source until the inner read completes.
#test
{
    let pack  = testPack()
    let index = expect Streaming.Pack.Index.parse(pack.bytes.toSlice())
    let range = index.part(index.find("texture"), 4)
    var first, second: FakeSource
    first.add("first", cast(string, pack.bytes.toSlice()))
    second.add("second", cast(string, pack.bytes.toSlice()))
    var a, b: Streaming.Pack.Source
    a.openBorrowed(ref index, "first", ref first)
    b.openBorrowed(ref index, "second", ref second)
    var loader = Streaming.Loader.create({manual: true})
    let cancelled = loader.request({source: ref a, resource: "texture", offset: range.offset, size: range.size})
    var delivered: Array!{Streaming.Request}
    loader.pump(ref delivered)
    Swag.require(first.heldCount() == 1)
    loader.release(cancelled)

    let kept = loader.request({source: ref b, resource: "texture", offset: range.offset, size: range.size})
    loader.pump(ref delivered)
    Swag.require(second.heldCount() == 1)
    Swag.require(first.held[0].read.destination.buffer != second.held[0].read.destination.buffer,
                 "a read reused the block of an outstanding cancellation")
    second.flush()
    loader.waitFor(kept)
    Swag.require(loader.state(kept) == .Ready and loader.data(kept) == pack.levels[4].toSlice())

    first.flush()
    loader.waitFor(cancelled)
    Swag.require(loader.state(cancelled) == .Released)
    loader.release(kept)
    Swag.require(a.isIdle() and b.isIdle())
}

// Disjoint ranges of one compressed chunk share a physical read. Releasing the first
// request leaves the other ranges intact. A damaged chunk fails every covering range.
#test
{
    const Slices = 16
    const RangeBytes = 1024
    let bytes = testBytes(Streaming.Pack.ChunkSize, 23, true)
    let control = testBytes(2048, 41, false)
    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.add(BufferKind, "compressed", [bytes.toSlice()])
    writer.add(BufferKind, "control", [control.toSlice()])
    let stored = writer.finish()
    let index = expect Streaming.Pack.Index.parse(stored.toSlice())
    let entry = index.resources[index.find("compressed")]
    let chunk = index.chunks[entry.firstChunk]
    let other = index.chunks[index.resources[index.find("control")].firstChunk]
    Swag.require(entry.chunkCount == 1 and chunk.codec == cast(u32, Streaming.Codec.Zstd))

    for damaged in [false, true]
    {
        var file = stored
        if damaged
        {
            file[chunk.fileOffset] ^= 0x40
        }

        var storage: FakeSource
        storage.add("pack", cast(string, file.toSlice()))
        var source: Streaming.Pack.Source
        source.openBorrowed(ref index, "pack", ref storage)
        var loader = Streaming.Loader.create({manual: true, maxReadsInFlight: Slices + 1})
        var requests: [Slices] Streaming.Request
        for ref request, slice in requests
        {
            deref request = loader.request({source: ref source, resource: "compressed",
                                            offset: 2 * RangeBytes * slice, size: RangeBytes})
        }

        let kept = loader.request({source: ref source, resource: "control", offset: 128, size: RangeBytes})
        var delivered: Array!{Streaming.Request}
        loader.pump(ref delivered)
        var readBytes = 0_u64
        for item in storage.held
        {
            readBytes += item.read.size
        }

        Swag.require(storage.heldCount() == 2 and readBytes == chunk.storedSize + other.storedSize,
                     Format.toString("one chunk and one independent range submitted % reads of % bytes", storage.heldCount(), readBytes))
        loader.release(requests[0])
        storage.flush()

        loader.waitFor(kept)
        Swag.require(loader.state(kept) == .Ready and loader.data(kept) == control.toSlice()[128 until 128 + RangeBytes])
        loader.release(kept)
        Swag.require(loader.state(requests[0]) == .Released)
        for request, slice in requests where slice != 0
        {
            loader.waitFor(request)
            if damaged
            {
                Swag.require(loader.state(request) == .Failed)
            }
            else
            {
                let offset = 2 * RangeBytes * slice
                Swag.require(loader.state(request) == .Ready and loader.data(request) == bytes.toSlice()[offset until offset + RangeBytes])
            }

            loader.release(request)
        }

        Swag.require(source.isIdle())
    }
}

// Whole raw reads can land in different caller-owned destinations even when a staged
// partial read of the same chunk was submitted earlier in the batch.
#test
{
    var bytes = testNoiseBytes(2048, 41)
    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.addRaw(BufferKind, "raw", [bytes.toSlice()], [], 1)
    let stored = writer.finish()
    let index = expect Streaming.Pack.Index.parse(stored.toSlice())
    var storage: FakeSource
    storage.add("pack", cast(string, stored.toSlice()))
    var source: Streaming.Pack.Source
    source.openBorrowed(ref index, "pack", ref storage)

    var a, b: [2048] u8
    var loader = Streaming.Loader.create({manual: true})
    let partial = loader.request({source: ref source, resource: "raw", size: 1024})
    let whole = Streaming.RequestDesc{source: ref source, resource: "raw", size: bytes.count}
    let first  = loader.requestInto(whole, a, func||() {})
    let second = loader.requestInto(whole, b, func||() {})
    var delivered: Array!{Streaming.Request}
    loader.pump(ref delivered)
    Swag.require(storage.heldCount() == 3)
    Swag.require(storage.held[1].read.destination.buffer == ref a[0])
    Swag.require(storage.held[2].read.destination.buffer == ref b[0])
    storage.flush()
    for request in [partial, first, second]
    {
        loader.waitFor(request)
        Swag.require(loader.state(request) == .Ready and loader.data(request) == bytes.toSlice()[0 until loader.data(request).count])
        loader.release(request)
    }

    Swag.require(a[0 to] == bytes.toSlice() and b[0 to] == bytes.toSlice() and source.isIdle())
}

// Two consumers can send the first reads to the same pack concurrently. Each loader
// must get its own completion once, including when the inner source finishes inline.
#test
{
    if Swag.jit()
    {
        return
    }

    let pack  = testPack()
    let index = expect Streaming.Pack.Index.parse(pack.bytes.toSlice())
    let image = index.part(index.find("texture"), 5)
    let mesh  = index.part(index.find("buffer"), 0)
    var memory: Streaming.MemorySource
    memory.add("pack", pack.bytes.toSlice())

    for _ in 8
    {
        var source: Streaming.Pack.Source
        source.open(index, "pack", ref memory)
        var loaders:  [2] Streaming.Loader
        var requests: [2] Streaming.Request
        loaders[0]  = Streaming.Loader.create({manual: true})
        loaders[1]  = Streaming.Loader.create({manual: true})
        requests[0] = loaders[0].request({source: ref source, resource: "texture", offset: image.offset, size: image.size})
        requests[1] = loaders[1].request({source: ref source, resource: "buffer", offset: mesh.offset, size: mesh.size})

        var start:   Core.Sync.Event
        var arrived: AtomicValue!{u32}
        var threads: [2] Core.Threading.Thread
        start.init(manual: true)
        let gate  = ref start
        let ready = ref arrived
        for ref thread, worker in threads
        {
            let loader = ref loaders[worker]
            expect thread.init(func|loader, gate, ready|(_: *const Core.Threading.Thread)
            {
                discard ready.add(1)
                gate.wait()
                var delivered: Array!{Streaming.Request}
                loader.pump(ref delivered)
            })
            expect thread.start()
        }

        Swag.helpUntil(func|ready|()->bool => ready.load() == 2)
        start.signal()
        for ref thread in threads
        {
            thread.wait()
        }

        let bytes = [pack.levels[5].toSlice(), pack.ranges[0].toSlice()]
        for ref loader, worker in loaders
        {
            let request = requests[worker]
            var delivered: Array!{Streaming.Request}
            loader.pump(ref delivered)
            Swag.require(delivered.count == 1 and delivered[0] == request)
            Swag.require(loader.data(request) == bytes[worker])
            delivered.clear()
            loader.pump(ref delivered)
            Swag.require(delivered.isEmpty())
            loader.release(request)
        }

        Swag.require(source.isIdle())
    }
}

// Chunks start on 4 KiB boundaries and hold at most 64 KiB once decompressed; the small levels
// share one chunk, a level that does not fit in the open chunk starts its own, an incompressible
// chunk is stored as it is, and a read that starts and ends inside chunks, or spans several,
// returns exactly its bytes.
#test
{
    let pack      = testPack()
    let index     = expect Streaming.Pack.Index.parse(pack.bytes.toSlice())
    let texture   = index.find("texture")
    let entry     = index.resources[texture]
    var sawStored = false
    var sawPacked = false
    for chunk in entry.firstChunk until entry.firstChunk + entry.chunkCount
    {
        let stored = index.chunks[chunk]
        Swag.require(stored.fileOffset % Streaming.Pack.Alignment == 0 and stored.outputSize <= Streaming.Pack.ChunkSize)
        sawStored = sawStored or stored.codec == cast(u32, Streaming.Codec.None)
        sawPacked = sawPacked or stored.codec == cast(u32, Streaming.Codec.Zstd)
    }

    Swag.require(sawStored and sawPacked)

    // Levels 0 to 3 (1360 bytes) share the first chunk; level 4 starts the next one.
    Swag.require(index.chunkStarts[entry.firstChunk + 1] == index.part(texture, 4).offset)

    var memory: Streaming.MemorySource
    memory.add("pack", pack.bytes.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "pack", ref memory)
    let chunk = cast(u64, Streaming.Pack.ChunkSize)
    let base  = index.part(texture, 4).offset
    let cases: [6] struct {offset: u64, size: u64} = [
        {0,                1},
        {base - 10,        20},
        {base + chunk - 1, 2},
        {base + 3,         3 * chunk},
        {base + chunk,     chunk},
        {0,                index.resourceSize(texture)}]
    for test in cases
    {
        let read = loadRange(ref source, "texture", test.offset, test.size)
        Swag.require(read.ok and read.bytes.toSlice() == expected(pack.levels.toSlice(), test.offset, test.size).toSlice())
    }

    // A range outside the resource, or of a resource the pack does not hold, fails.
    Swag.require(not loadRange(ref source, "texture", index.resourceSize(texture) - 1, 2).ok)
    Swag.require(not loadRange(ref source, "missing", 0, 1).ok)
}

// A damaged chunk fails the reads that cover it and no other; a damaged or truncated index, or
// another format version, is not parsed; a pack cut short fails the reads past its end.
#test
{
    let pack    = testPack()
    let index   = expect Streaming.Pack.Index.parse(pack.bytes.toSlice())
    let texture = index.find("texture")
    let entry   = index.resources[texture]
    let lastId  = entry.firstChunk + entry.chunkCount - 1
    let last    = index.chunks[lastId]

    var damaged: Array!{u8}
    damaged.add(pack.bytes.toSlice())
    damaged[last.fileOffset + 100] ^= 0x10
    var memory: Streaming.MemorySource
    memory.add("pack", damaged.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "pack", ref memory)
    let size = index.resourceSize(texture)
    Swag.require(not loadRange(ref source, "texture", size - 10, 10).ok)
    let boundary = index.chunkStarts[lastId]
    let before   = loadRange(ref source, "texture", boundary - 1, 1)
    Swag.require(before.ok and before.bytes.toSlice() == expected(pack.levels.toSlice(), boundary - 1, 1).toSlice())
    Swag.require(not loadRange(ref source, "texture", boundary, 1).ok)
    Swag.require(not loadRange(ref source, "texture", boundary - 1, 2).ok)

    var cut: Array!{u8}
    cut.add(pack.bytes.toSlice()[0 until last.fileOffset + 10])
    var cutMemory: Streaming.MemorySource
    cutMemory.add("pack", cut.toSlice())
    var cutSource: Streaming.Pack.Source
    cutSource.open(index, "pack", ref cutMemory)
    Swag.require(not loadRange(ref cutSource, "texture", size - 10, 10).ok)
    requireError(try cutSource.readResource("texture"))

    var table: Array!{u8}
    table.add(pack.bytes.toSlice())
    table[Streaming.Pack.HeaderSize + 4] ^= 1
    Swag.require(not parses(table.toSlice()))

    var version: Array!{u8}
    version.add(pack.bytes.toSlice())
    version[8] += 1
    requireError(try Streaming.Pack.Index.indexSize(version.toSlice()), Errors.UnsupportedFormatError)

    Swag.require(not parses(pack.bytes.toSlice()[0 until 100]))
    Swag.require(not parses("not a pack, only text of more than sixty-four bytes in all, nothing else"))
}

// A pack reads back through a file source and can be replaced while the source holds it open.
#test
{
    let pack = testPack()
    var path = makeTestPath("pack")
    path.append(".pack")
    defer catch File.delete(path)

    var writer = Streaming.Pack.Writer.create(producer: 1, key: 2)
    let parts: [1] [..] const u8 = ["first"]
    writer.add(BufferKind, "data", parts)
    expect writer.save(path)
    Swag.require((expect Streaming.Pack.Index.load(path)).key == 2)

    var other = Streaming.Pack.Writer.create(producer: 1, key: 3)
    let levels: [2] [..] const u8 = [pack.levels[4].toSlice(), pack.levels[5].toSlice()]
    other.add(TextureKind, "texture", levels)
    expect other.save(path)

    let index = expect Streaming.Pack.Index.load(path)
    Swag.require(index.key == 3)
    for backend in fileSourceBackends()
    {
        // Pack chunks are aligned for reads past the page cache.
        var files = Streaming.FileSource.create({backend: backend, threads: 1, direct: true})
        var source: Streaming.Pack.Source
        source.open(index, path, ref files)
        let bytes = expect source.readResource("texture")
        Swag.require(bytes.toSlice() == expected(pack.levels.toSlice()[4 to], 0, 400_000).toSlice())
        expect other.save(path)
    }
}

// A read of a codec only a platform storage stack decompresses fails on the CPU.
#test
{
    var memory: Streaming.MemorySource
    memory.add("a", "abcd")
    var loader  = Streaming.Loader.create({manual: true})
    let request = loader.request({source: ref memory, resource: "a", size: 4, codec: .GDeflate, outputSize: 8})
    loader.waitFor(request)
    Swag.require(loader.state(request) == .Failed)
    loader.release(request)
}

// A pack source completes a read with its stored chunks and does not decompress them: the read
// is unpacked afterwards, where its owner chooses, partial chunks at both ends included; a damaged
// chunk fails only then.
#test
{
    let pack    = testPack()
    let index   = expect Streaming.Pack.Index.parse(pack.bytes.toSlice())
    let texture = index.find("texture")
    let size    = index.resourceSize(texture)
    var memory: Streaming.MemorySource
    memory.add("pack", pack.bytes.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "pack", ref memory)

    // From inside the first large level to inside the last one, across every chunk between.
    let offset = 1000_u64
    let count  = size - 2000
    var bytes: Array!{u8}
    bytes.resize(count)
    var read = Streaming.Read{resource: "texture", offset: offset, size: count, outputSize: count, destination: bytes.toSlice()}
    var completions: Streaming.CompletionQueue
    let reads:       [1] *Streaming.Read = [ref read]
    let inner:       Streaming.ISource   = ref source
    inner.submit(reads, ref completions)
    let queue = ref completions
    Swag.helpUntil(func|queue|()->bool
    {
        queue.mutex.lock()
        defer queue.mutex.unlock()
        return queue.reads.count != 0
    })
    Swag.helpUntil(func|queue|()->bool => queue.active.load() == 0)

    Swag.require(not read.failed and read.chunks.count > 2 and read.stored.count != 0)
    Swag.require(read.chunks[0].skip != 0 and read.chunks.back().used < read.chunks.back().outputSize)
    var compressed = false
    for chunk in read.chunks
    {
        compressed = compressed or chunk.codec == .Zstd
    }

    Swag.require(compressed)
    for byte in bytes
    {
        Swag.require(byte == 0, "nothing is written before the read is unpacked")
    }

    var unpacked = read
    expect unpacked.unpackChunks()
    Swag.require(unpacked.chunks.count == 0 and unpacked.stored.count == 0)
    Swag.require(bytes.toSlice() == expected(pack.levels.toSlice(), offset, count).toSlice())

    var damaged = read
    damaged.stored[damaged.chunks[1].storedOffset + 3] ^= 0x40
    requireError(try damaged.unpackChunks(), Errors.InvalidFormatError)
}

// Different resources share a compression batch. Repeated finishes must
// preserve the chunk order and raw bytes, including an empty resource.
#test
{
    var writer = Streaming.Pack.Writer.create(7, 42)
    for i in 12
    {
        let data = testBytes(131_075, cast(u32, i), i % 2 == 0)
        let parts: [1] [..] const u8 = [data.toSlice()]
        writer.add(BufferKind, Format.toString("part-%", i), parts)
    }

    writer.add(TextureKind, "empty", [])
    let first = writer.finish()
    let again = writer.finish()
    Swag.require(first.toSlice() == again.toSlice())

    let index = expect Streaming.Pack.Index.parse(first.toSlice())
    var memory: Streaming.MemorySource
    memory.add("pack", first.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "pack", ref memory)
    for i in 12
    {
        let data = expect source.readResource(Format.toString("part-%", i))
        Swag.require(data.toSlice() == testBytes(131_075, cast(u32, i), i % 2 == 0).toSlice())
    }
}

// A page can reuse slices of the same storage. Preserve their order and
// boundaries even if the caller reuses that storage before finishing.
#test
{
    var writer = Streaming.Pack.Writer.create(7, 42)
    var data   = testBytes(8192, 17, false)
    var parts:    Array!{#type [..] const u8}
    var original: Array!{u8}
    for index in 17_u32
    {
        let part = data.toSlice()[index until data.count - index]
        parts.add(part)
        original.add(part)
    }

    writer.add(BufferKind, "page", parts.toSlice())
    data.clear()
    data.resize(8192)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let page  = index.find("page")
    Swag.require(index.partCount(page) == 17)
    var offset = 0_u64
    for part in 17_u32
    {
        let range = index.part(page, cast(u32, part))
        Swag.require(range.offset == offset and range.size == 8192 - part * 2)
        offset += range.size
    }

    var memory: Streaming.MemorySource
    memory.add("pack", bytes.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "pack", ref memory)
    let read = expect source.readResource("page")
    Swag.require(read.toSlice() == original.toSlice())
}

// A parallel batch has the same replacement order and owned data as
// individual adds, including overlapping parts and empty descriptors.
#test
{
    var serial = Streaming.Pack.Writer.create(7, 42)
    var batch  = Streaming.Pack.Writer.create(7, 42)
    var data   = testBytes(131075, 29, false)
    let parts:  [3] [..] const u8 = [data.toSlice()[0 until 65536], [], data.toSlice()[50000 to]]
    var inputs: Array!{Streaming.Pack.ResourceInput}
    serial.add(BufferKind, "page-0", [])
    batch.add(BufferKind, "page-0", [])
    batch.addBatch([])
    for page in 37
    {
        let name       = Format.toString("page-%", page % 29)
        let descriptor = data.toSlice()[page until page + 7]
        let kind       = page % 3 ? BufferKind : TextureKind
        let slices     = parts[0 until page % 4]
        inputs.add({kind: kind, name: name, parts: slices, descriptor: descriptor})
        serial.add(kind, name.toString(), slices, descriptor)
    }

    batch.addBatch(inputs.toSlice())
    inputs.clear()
    Memory.set(data.storage(), 0, data.count)
    let expected = serial.finish()
    let actual   = batch.finish()
    Swag.require(actual.toSlice() == expected.toSlice())
    let index = expect Streaming.Pack.Index.parse(actual.toSlice())
    Swag.require(index.resourceCount() == 29)
}

// Both sides of the parallel assembly threshold must zero every alignment
// gap, including the first one, and stop at the last payload byte.
#test
{
    for count in [31_u32, 32, 33]
    {
        var writer = Streaming.Pack.Writer.create(9, count)
        for item in count
        {
            let bytes = testBytes(4096 + item, item, item % 2 == 1)
            let parts: [1] [..] const u8 = [bytes.toSlice()]
            writer.add(BufferKind, Format.toString("data-%", item), parts)
        }

        let file  = writer.finish()
        let index = expect Streaming.Pack.Index.parse(file.toSlice())
        expect index.verify(file.toSlice())
        Swag.require(index.chunkCount() == count)
        let header = cast(*const Streaming.Pack.Header, file.storage())
        var end    = cast(u64, header.indexSize)
        for item in count
        {
            let chunk = index.chunk(item)
            for offset in end until chunk.fileOffset
            {
                Swag.require(file[offset] == 0)
            }

            end = chunk.fileOffset + chunk.storedSize
        }

        Swag.require(end == file.count)
    }
}

// Split a large copy across workers at a nonzero destination offset.
// Compare the complete pack against the unsplit per-resource batch path.
#test
{
    const Limit = 1024_u64 * 1024
    var data = testBytes(Limit + 19, 47, false)
    let parts: [5] [..] const u8 = [data.toSlice()[0 until 3], data.toSlice()[0 until Limit - 1],
                                    data.toSlice()[0 until Limit], [], data.toSlice()[1 to]]
    var direct = Streaming.Pack.Writer.create(7, 8)
    var batch  = Streaming.Pack.Writer.create(7, 8)
    direct.add(BufferKind, "levels", parts)
    let inputs: [1] Streaming.Pack.ResourceInput = [{kind: BufferKind, name: String.from("levels"), parts: parts}]
    batch.addBatch(inputs)
    Memory.set(data.storage(), 0, data.count)
    let expected = batch.finish()
    let actual   = direct.finish()
    Swag.require(actual.toSlice() == expected.toSlice())
    let index = expect Streaming.Pack.Index.parse(actual.toSlice())
    Swag.require(index.partCount(0) == 5)
    Swag.require(index.part(0, 4).size == Limit + 18)
}

// Empty tables occupy no bytes, including in an index with many descriptors
// but no payload. The header must describe the exact extent of the file.
#test
{
    var writer = Streaming.Pack.Writer.create(17, 31)
    let empty  = writer.finish()
    Swag.require(empty.count == Streaming.Pack.HeaderSize)
    let initial = expect Streaming.Pack.Index.parse(empty.toSlice())
    Swag.require(initial.resourceCount() == 0 and initial.chunkCount() == 0)
    for item in 1025
    {
        let name = Format.toString("cluster-%", item)
        writer.add(item % 2 == 0 ? TextureKind : BufferKind, name.toString(), [], name.toSlice())
    }

    let file  = writer.finish()
    let index = expect Streaming.Pack.Index.parse(file.toSlice())
    Swag.require(index.resourceCount() == 1025 and index.sectionCount() == 2)
    let size = expect Streaming.Pack.Index.indexSize(file.toSlice())
    Swag.require(index.chunkCount() == 0 and size == file.count)
    for item in 1025
    {
        let name     = Format.toString("cluster-%", item)
        let resource = index.find(name.toString())
        Swag.require(resource != Streaming.Pack.NoResource)
        Swag.require(index.descriptor(resource) == name.toSlice())
    }
}

// Resource order follows final kinds, including after a replacement moves
// a name to a different section. Equal kinds retain insertion order.
#test
{
    var writer = Streaming.Pack.Writer.create(9, 17)
    writer.add(TextureKind, "first", [])
    writer.add(TextureKind, "second", [])
    writer.add(BufferKind, "third", [])
    let sorted  = writer.finish()
    let initial = expect Streaming.Pack.Index.parse(sorted.toSlice())
    Swag.require(initial.resourceName(0) == "first" and initial.resourceName(1) == "second")
    Swag.require(initial.resourceName(2) == "third")

    writer.add(BufferKind, "first", [])
    let changed  = writer.finish()
    let replaced = expect Streaming.Pack.Index.parse(changed.toSlice())
    Swag.require(replaced.resourceCount() == 3 and replaced.sectionCount() == 2)
    Swag.require(replaced.resourceName(0) == "second" and replaced.resourceKind(0) == TextureKind)
    Swag.require(replaced.resourceName(1) == "first" and replaced.resourceKind(1) == BufferKind)
    Swag.require(replaced.resourceName(2) == "third")

    writer.add(TextureKind, "first", [])
    Swag.require(writer.finish().toSlice() == sorted.toSlice())
}

// Local packs check raw chunks in the ordinary host destination as well.
#test
{
    var writer = Streaming.Pack.Writer.create(2, 4)
    let parts: [1] [..] const u8 = ["a raw cluster payload"]
    writer.addRaw(BufferKind, "data", parts, [], prefixParts: 1)
    var bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    bytes[index.chunk(0).fileOffset] += 1
    var memory: Streaming.MemorySource
    memory.add("local.pack", bytes.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "local.pack", ref memory, localCook: true)
    requireError(try source.readResource("data"), Errors.InvalidFormatError)

    var loader = Streaming.Loader.create({manual: true})
    var upload: [64] u8
    for checked in [true, false]
    {
        let request = loader.requestInto({source: ref source, resource: "data", size: parts[0].count,
                                          verifyBorrowedChunks: checked}, upload, func||() {})
        loader.waitFor(request)
        Swag.require(loader.state(request) == (checked ? Streaming.RequestState.Failed : .Ready))
        loader.release(request)
    }
}

// The staged writer preserves the final index order, descriptors, multipart raw ranges and
// padding. More than 32 chunks also exercises the parallel in-memory assembly it must match.
#test
{
    var writer = Streaming.Pack.Writer.create(7, 0x1234)
    const Split = 5 * 1024 * 1024
    let noise = testBytes(Split + 97, 21, false)
    let tail  = testBytes(331, 4, true)
    let parts: [3] ([..] const u8) = [noise[until 34], noise[34 until Split], noise[Split to]]

    writer.add(BufferKind, "replace", [tail.toSlice()])
    writer.addRaw(BufferKind, "raw", parts, "3 raw ranges", 1)
    writer.add(TextureKind, "replace", [tail.toSlice(), tail.toSlice()], "replacement texture")

    let memory = writer.finish()
    let directory = CookDirectory.create("sequential-pack-layout")
    let path = directory.file("layout.pack")
    expect writer.save(path)
    let saved = expect File.readAllBytes(path)
    Swag.require(saved == memory)

    let index = expect Streaming.Pack.Index.load(path)
    let raw = index.find("raw")
    let replacement = index.find("replace")
    Swag.require(index.partCount(raw) == 3 and index.partCount(replacement) == 2)
    Swag.require(index.resourceKind(replacement) == TextureKind)
    Swag.require(cast(string, index.descriptor(raw)) == "3 raw ranges")
}
