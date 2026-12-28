#global private

using Core

func retirementPackBytes()->Array!{u8}
{
    var writer = Streaming.Pack.Writer.create(7, 45)
    writer.addRaw(7, "payload", ["streamed pack"], [], 1)
    return writer.finish()
}

// Ready packs retire even while another source keeps the image loader busy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let bytes = retirementPackBytes()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    var files: Streaming.MemorySource
    files.add("retire.pack", bytes.toSlice())
    var blocked: FakeSource
    blocked.add("unrelated", "held")
    let images = ImageStreaming.create({}, null, false)
    defer Memory.delete(images)
    let unrelated = images.loader.request({source: ref blocked, resource: "unrelated", size: 4})
    defer
    {
        blocked.flush()
        images.loader.waitFor(unrelated)
        images.loader.release(unrelated)
    }

    for _ in 16
    {
        let pack = Memory.new!{Streaming.Pack.Source}()
        pack.open(index, "retire.pack", ref files)
        images.retiredPacks.add(pack)
        images.collectPacks()
    }

    Console.printf("packs retained behind independent I/O: %\n", images.retiredPacks.count)
    Swag.require(blocked.heldCount() == 1 and not images.loader.isIdle())
    Swag.require(not images.retiredPacks.count)

    let meshes = MeshStreaming.create(null, false)
    defer Memory.delete(meshes)
    let held = Memory.new!{Streaming.Pack.Source}()
    held.open(index, "retire.pack", ref files)
    let idle = Memory.new!{Streaming.Pack.Source}()
    idle.open(index, "retire.pack", ref files)
    meshes.retiredPacks.add(held)
    meshes.retiredPacks.add(idle)
    let retired = unwrap meshes.takeIdleRetiredPack(held)
    defer Memory.delete(retired)
    Swag.require(retired == idle and meshes.retiredPacks.count == 1)
}

// Publishes the inner read before letting the submitter return.
struct PausedPackInput
{
    files:  Streaming.MemorySource
    resume: Sync.Event
}

impl Streaming.ISource for PausedPackInput
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        let source: Streaming.ISource = ref .files
        source.submit(reads, completions)
        .resume.wait()
    }
}

// The pack stays busy both before submission and when an inline completion precedes return.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let bytes = retirementPackBytes()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    var input: PausedPackInput
    input.resume.init()
    input.files.add("retire.pack", bytes.toSlice())
    let pack = Memory.new!{Streaming.Pack.Source}()
    defer Memory.delete(pack)
    pack.open(index, "retire.pack", ref input)
    var loader = Streaming.Loader.create({submitOnWorker: true})
    let dispatcher = unwrap loader.dispatcher
    var gate = Sync.Event.create()
    var blocker: Swag.Work
    blocker.submit(func|ref gate|() { gate.wait() }, executor: ref dispatcher.executor)
    defer
    {
        gate.signal()
        input.resume.signal()
        blocker.wait()
    }

    let read = loader.request({source: pack, resource: "payload", size: 13})
    defer loader.release(read)
    Swag.require(not pack.isIdle() and loader.stats().reading == 1)
    gate.signal()
    blocker.wait()

    loader.waitFor(read)
    Swag.require(loader.data(read) == "streamed pack" and not pack.isIdle())
    input.resume.signal()
    Threading.waitUntil("the pack's callback and submission have left", func|pack|()->bool => pack.isIdle())
}

// Cancelling queued work or failing a dependency returns the pack claim without dispatch.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let bytes = retirementPackBytes()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    var files: Streaming.MemorySource
    files.add("retire.pack", bytes.toSlice())
    var pack: Streaming.Pack.Source
    pack.open(index, "retire.pack", ref files)
    var loader = Streaming.Loader.create({manual: true})

    let queued = loader.request({source: ref pack, resource: "payload", size: 13})
    Swag.require(not pack.isIdle())
    loader.release(queued)
    Swag.require(pack.isIdle())

    let unavailable: Streaming.Request
    let failed = loader.request({source: ref pack, resource: "payload", size: 13, after: [unavailable]})
    Swag.require(loader.state(failed) == .Failed and pack.isIdle())
    loader.release(failed)
}
