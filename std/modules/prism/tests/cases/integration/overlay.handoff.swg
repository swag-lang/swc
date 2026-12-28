#global private

using Core

private struct ReadHostBuffer
{
    source, destination: GraphResource
    size: u64
}

impl IRenderPass for ReadHostBuffer
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.copyBuffer(graph.buffer(.source), 0, graph.buffer(.destination), 0, .size)
    }
}

// A host copy releases a buffer to graphics. The graph waits on the transfer ticket,
// acquires the buffer and copies its exact contents to a readback allocation.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let values = [107_u32, 29, 0xA02355AF, 0x5237]
    let bytes = Swag.makeSlice(cast([*] const u8, ref values), #sizeof(values))
    let source = expect gpu.createBuffer({size: bytes.count, usage: .CopySource, memory: .Upload}, bytes)
    defer gpu.destroyBuffer(source)
    let input = expect gpu.createBuffer({size: bytes.count, usage: .Storage | .CopySource | .CopyDest}, [])
    defer gpu.destroyBuffer(input)
    let output = expect gpu.createBuffer({size: bytes.count, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(output)

    var copy: CommandList
    copy.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
    copy.barrier(Barrier.ofBuffer(input, .AnyRead, .CopyDest))
    copy.copyBuffer(source, 0, input, 0, bytes.count)
    var release = Barrier.ofBuffer(input, .CopyDest, .CopyDest)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    copy.barrier(release)
    let lists: [1] *const CommandList = [ref copy]
    let ready = expect gpu.submit({queue: .Transfer, lists: lists})

    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    var overlays: Array!{OverlayRecorder}
    var outputDraws, screenDraws: OverlayLatePasses
    var overlay = OverlayGraph{graph: ref graph, recorders: ref overlays, output: ref outputDraws, screen: ref screenDraws}
    let imported = overlay.importBufferAfter("host upload", input, ready, .CopyDest).id
    let duplicate = overlay.importBufferAfter("same upload", input, ready, .CopyDest).id
    Swag.require(imported.id == duplicate.id)
    let readback = graph.importBuffer("readback", output, .CopyDest)
    let pass = graph.addPass("read the host upload", .Copy)
    graph.use(pass, imported, .CopySource)
    graph.use(pass, readback, .CopyDest)
    var recorder = ReadHostBuffer{imported, readback, bytes.count}
    let recorders: [1] IRenderPass = [ref recorder]
    expect graph.execute(gpu, recorders)
    expect gpu.wait(graph.tickets.back())
    Swag.require(Slice.equals(expect gpu.mapBuffer(output), bytes))
    Swag.require(device.stats().stateMismatches == 0)

    let other = openStageDevice()
    defer CpuDevice.close(other)
    let cpu: IDevice = other
    let foreign = expect cpu.submit({queue: .Transfer, lists: []})
    graph.begin()
    recorder.source = overlay.importBufferAfter("foreign upload", input, foreign).id
    recorder.destination = graph.importBuffer("readback", output, .CopyDest)
    let invalid = graph.addPass("reject a foreign ticket", .Copy)
    graph.use(invalid, recorder.source, .CopySource)
    graph.use(invalid, recorder.destination, .CopyDest)
    requireError(try graph.execute(gpu, recorders), message: "the producer ticket of 'foreign upload' names no usable submission on this device")
    Swag.require(graph.tickets.isEmpty())
}
