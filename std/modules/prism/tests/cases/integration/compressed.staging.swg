#global private

using Core

// The compressed bytes and the destination coexist while a worker inflates the read.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB = 1024 * 1024_u64
    const Size = 2 * MiB
    const Budget = 3 * MiB
    var payload: Array!{u8}
    payload.resize(Size)
    payload[0] = 0x37
    payload[Size - 1] = 0x79
    let compressed = Compress.Zstd.compress(payload.toSlice())
    var source: Streaming.MemorySource
    source.add("compressed", compressed.toSlice())

    var loader = Streaming.Loader.create({stagingBudget: Budget, submitOnWorker: true}, "Inflation Replay", 1)
    let held = loader.request({source: ref source, resource: "compressed", size: compressed.count, codec: .Zstd, outputSize: Size})
    defer loader.release(held)
    loader.waitFor(held)
    Swag.require(loader.data(held) == payload.toSlice())

    var gate = Sync.Event.create()
    var entered: Swag.AtomicFlag
    defer gate.signal()
    let competing = loader.request({source: ref source, resource: "compressed", size: compressed.count, codec: .Zstd,
                                     outputSize: Size, decode: func|ref gate, ref entered|(context: *Streaming.DecodeContext)
    {
        discard entered.raise()
        gate.wait()
        Swag.require(context.input.count == Size and context.input[0] == 0x37 and context.input[Size - 1] == 0x79)
    }})
    defer loader.release(competing)

    let queued = loader.state(competing) == .Queued
    if not queued
    {
        Threading.waitUntil("the second compressed payload has inflated", func|ref entered|()->bool => entered.isRaised())
    }

    var physical: u64
    scope
    {
        Sync.scopedLock(ref loader.mutex)
        physical = loader.staging.heldBytes - loader.staging.freeBytes
    }

    Console.printf("compressed staging: cap %, resident plus active allocations %, accounted %, second queued %\n",
                   Budget, physical, loader.stats().stagingBytes, queued)
    Swag.require(queued and physical == Size and loader.stats().stagingBytes == Size)
    loader.release(held)
    Threading.waitUntil("the queued inflation has room", func|ref entered|()->bool => entered.isRaised())
    Swag.require(loader.stats().stagingBytes == Size + Streaming.StagingArena.PageSize)
    gate.signal()
    loader.waitFor(competing)
    Swag.require(loader.state(competing) == .Ready and entered.isRaised())
    loader.release(competing)
    Swag.require(not loader.stats().stagingBytes)

    let badLength = loader.request({source: ref source, resource: "compressed", size: compressed.count, codec: .Zstd, outputSize: Size + 1})
    defer loader.release(badLength)
    loader.waitFor(badLength)
    Swag.require(loader.state(badLength) == .Failed and not loader.stats().stagingBytes)
}

// Captures the storage request of a packed range before its bytes can be delivered.
struct HeldPackStorage
{
    source:    Streaming.MemorySource
    gate:      Sync.Event
    heldBytes: Swag.AtomicValue!{u64}
}

impl Streaming.ISource for HeldPackStorage
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        for read in reads
        {
            discard .heldBytes.add(read.destination.count)
        }

        .gate.wait()
        let source: Streaming.ISource = ref .source
        source.submit(reads, completions)
    }
}

// A pack reserves the extra stored bytes before asking its storage backend to fill them.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Size = 1024 * 1024_u64
    const Budget = 2 * Size
    var payload: Array!{u8}
    payload.resize(Size)
    payload[0] = 0x37
    payload[Size - 1] = 0x79

    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.add(7, "data", [payload.toSlice()])
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    var storage: HeldPackStorage
    storage.gate.init()
    storage.source.add("packed", bytes.toSlice())
    var pack: Streaming.Pack.Source
    pack.open(index, "packed", ref storage)

    var ordinary: Streaming.MemorySource
    ordinary.add("resident", payload.toSlice())
    var loader = Streaming.Loader.create({stagingBudget: Budget, submitOnWorker: true})
    let held = loader.request({source: ref ordinary, resource: "resident", size: Size})
    defer loader.release(held)
    defer storage.gate.signal()
    loader.waitFor(held)
    let request = loader.request({source: ref pack, resource: "data", size: Size})
    defer loader.release(request)
    let queued = loader.state(request) == .Queued
    if not queued
    {
        Threading.waitUntil("the packed span reached storage", func|ref storage|()->bool => storage.heldBytes.load() != 0)
    }

    var physical: u64
    scope
    {
        Sync.scopedLock(ref loader.mutex)
        physical = loader.staging.heldBytes - loader.staging.freeBytes + storage.heldBytes.load()
    }

    Console.printf("packed staging: cap %, resident plus active allocations %, accounted %, pack queued %\n",
                   Budget, physical, loader.stats().stagingBytes, queued)
    Swag.require(queued and physical == Size and loader.stats().stagingBytes == Size)
    storage.gate.signal()
    loader.release(held)
    loader.waitFor(request)
    Swag.require(loader.data(request) == payload.toSlice())
}

// Reserve a partial chunk's copy and scratch beside a concurrent CPU inflation and mapped upload.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Size = 512 * 1024_u64 + 4097
    const Budget = 2 * 1024 * 1024_u64
    const MappedSize = 4096_u64
    var payload: Array!{u8}
    payload.resize(Size)
    payload[0] = 0x37
    let compressed = Compress.Zstd.compress(payload.toSlice())
    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.add(7, "data", [payload.toSlice()])
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let chunks = index.resourceChunks(index.find("data"))
    Swag.require(chunks.count >= 2)
    let first = index.chunks[chunks.first]
    let next  = index.chunks[chunks.first + 1]
    let offset = first.outputSize - 17
    Swag.require(Streaming.Pack.Index.codecOf(first.codec) == .Zstd and Streaming.Pack.Index.codecOf(next.codec) == .Zstd)
    Swag.require(offset + MappedSize < first.outputSize + next.outputSize)
    var damaged: Array!{u8}
    damaged.add(bytes.toSlice())
    damaged[next.fileOffset] ^= 0x80

    var storage: HeldPackStorage
    storage.gate.init(manual: true)
    storage.source.add("packed", bytes.toSlice())
    var pack: Streaming.Pack.Source
    pack.open(index, "packed", ref storage)
    var ordinary: Streaming.MemorySource
    ordinary.add("compressed", compressed.toSlice())

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let buffer = expect gpu.createBuffer({size: MappedSize, usage: .CopySource, memory: .Upload}, [])
    defer gpu.destroyBuffer(buffer)
    let mapped = (expect gpu.mapBuffer(buffer))[until MappedSize]

    var loader = Streaming.Loader.create({stagingBudget: Budget, submitOnWorker: true}, "Concurrent Inflation Replay", 2)
    var cpuGate = Sync.Event.create()
    var cpuEntered: Swag.AtomicFlag
    defer
    {
        cpuGate.signal()
        storage.gate.signal()
    }

    let cpu = loader.request({source: ref ordinary, resource: "compressed", size: compressed.count, codec: .Zstd,
                              outputSize: Size, decode: func|ref cpuGate, ref cpuEntered|(_: *Streaming.DecodeContext)
    {
        discard cpuEntered.raise()
        cpuGate.wait()
    }})
    defer loader.release(cpu)
    Threading.waitUntil("the CPU inflation holds its input and result", func|ref cpuEntered|()->bool => cpuEntered.isRaised())
    let cpuCharge = loader.stats().stagingBytes

    var releases: Swag.AtomicValue!{u32}
    let release = func|ref releases|() { discard releases.add(1) }
    let desc = Streaming.RequestDesc{source: ref pack, resource: "data", offset: offset, size: MappedSize}
    let request = loader.requestInto(desc, mapped, release)
    defer loader.release(request)
    Threading.waitUntil("the partial packed span reached storage", func|ref storage|()->bool => storage.heldBytes.load() != 0)

    var physical: u64
    scope
    {
        Sync.scopedLock(ref loader.mutex)
        physical = loader.staging.heldBytes - loader.staging.freeBytes + storage.heldBytes.load() + mapped.count
    }

    let charged = loader.stats().stagingBytes
    Console.printf("overlap staging: cap %, allocated spans %, reservations %, CPU inflation %, mapped destination %\n",
                   Budget, physical, charged, cpuCharge, mapped.count)
    Swag.require(physical <= charged and charged <= Budget)
    Swag.require(charged - cpuCharge >= MappedSize + Math.max(first.outputSize, next.outputSize) + first.storedSize + next.storedSize)
    storage.gate.signal()
    loader.waitFor(request)
    Swag.require(loader.data(request) == payload.toSlice()[offset until offset + MappedSize])
    loader.release(request)
    Swag.require(releases.load() == 1 and loader.stats().stagingBytes == cpuCharge)

    storage.source.add("packed", damaged.toSlice())
    let corrupt = loader.requestInto(desc, mapped, release)
    defer loader.release(corrupt)
    loader.waitFor(corrupt)
    Swag.require(loader.requestFailure(corrupt).kind == .Decode)
    loader.release(corrupt)
    Swag.require(releases.load() == 2 and loader.stats().stagingBytes == cpuCharge)

    storage.source.add("packed", bytes.toSlice())
    storage.gate.reset()
    storage.heldBytes.store(0)
    let cancelled = loader.requestInto(desc, mapped, release)
    defer loader.release(cancelled)
    Threading.waitUntil("the cancelled read owns an I/O block", func|ref storage|()->bool => storage.heldBytes.load() != 0)
    loader.release(cancelled)
    storage.gate.signal()
    Threading.waitUntil("the cancelled mapped read releases its lease", func|ref releases|()->bool => releases.load() == 3)
    Swag.require(loader.stats().stagingBytes == cpuCharge)

    loader.release(cpu)
    cpuGate.signal()
    waitForStreamLoader(ref loader)
    Swag.require(not loader.stats().stagingBytes and releases.load() == 3)
}
