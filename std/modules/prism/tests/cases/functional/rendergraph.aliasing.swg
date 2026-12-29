#global private

using Core, Core.Math

// A pass that draws into its target when it has one, and records nothing otherwise.
struct AliasingPass
{
    output: GraphResource
}

impl IRenderPass for AliasingPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if .output.isValid()
        {
            commands.resumePass(graph.target(.output))
            commands.endPass()
        }
    }
}

// The transient textures of one frame of a chain of compute passes, and its passes.
struct AliasingFrame
{
    first:  GraphResource
    second: GraphResource
    third:  GraphResource
    passes: [4] GraphPass
}

// Declares and runs a chain: the first texture feeds the second, the second the third, and the
// third the display. The first and the third are never alive together; `size` is the side of
// the first two.
func aliasingChain(graph: *RenderGraph, gpu: IDevice, display: TargetHandle, size: u32)->AliasingFrame
{
    var result: #returntype
    graph.begin()
    result.first  = graph.createTexture("first", {width: size, height: size, format: .Rgba16Float, mipmaps: false, storage: true})
    result.second = graph.createTexture("second", {width: size, height: size, format: .Rgba16Float, mipmaps: false, storage: true})
    result.third  = graph.createTexture("third", {width: 8, height: 8, format: .Rgba8, mipmaps: false, storage: true})
    let shown = graph.importTarget("display", display)
    let resources: [3] GraphResource = [result.first, result.second, result.third]
    for index in 3
    {
        result.passes[index] = graph.addPass("chain", .Compute)
        if index
        {
            graph.read(result.passes[index], resources[index - 1])
        }

        graph.write(result.passes[index], resources[index])
    }

    result.passes[3] = graph.addPass("show")
    graph.read(result.passes[3], result.third)
    graph.write(result.passes[3], shown)
    var compute:   AliasingPass
    var show = AliasingPass{shown}
    let recorders: [4] IRenderPass = [ref compute, ref compute, ref compute, ref show]
    expect graph.execute(gpu, recorders)
    return result
}

// Returns the barrier of `pass` on `texture`.
func aliasingBarrier(graph: *const RenderGraph, pass: GraphPass, texture: TextureHandle)->Barrier
{
    for barrier in graph.barriersBefore(pass) where barrier.resource == .Texture and barrier.texture.id == texture.id
    {
        return barrier
    }

    Swag.require(false, "no barrier names the texture")
    return {}
}

// Transient resources whose lifetimes do not overlap share the memory of one heap: the third
// texture of the chain takes the range of the first, which the second pass has finished with.
// Its first barrier discards the content and waits for the accesses of the first texture; the
// recording device checks that every placed resource whose range another used starts so, and that
// no command finds its memory taken. The next frames find the same layout and the same placed
// textures, and the first texture in turn waits for the third of the frame before.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 8, height: 8})
    var graph:  RenderGraph
    graph.aliasing = true
    defer graph.release(gpu)

    let large = (expect gpu.textureMemory({width: 16, height: 16, format: .Rgba16Float, mipmaps: false, storage: true})).size
    let small = (expect gpu.textureMemory({width: 8, height: 8, format: .Rgba8, mipmaps: false, storage: true})).size
    for frame in 3
    {
        let chain  = aliasingChain(ref graph, gpu, display, 16)
        let memory = graph.memoryStats()
        Swag.require(memory.resources == 3 and memory.placed == 3)
        Swag.require(memory.resourceBytes == 2 * large + small and memory.peakBytes == 2 * large)
        Swag.require(memory.transientBytes == 2 * large and memory.heapBytes >= memory.transientBytes)

        // The third texture starts each frame over the first one's range.
        let third = aliasingBarrier(ref graph, chain.passes[2], graph.texture(chain.third))
        Swag.require(third.aliased and third.discardContent and third.after == .ShaderWrite)
        Swag.require(third.before == (frame == 0 ? ResourceState.Undefined : .ShaderRead))

        // The first texture waits for the third of the frame before; the second never shares.
        let first = aliasingBarrier(ref graph, chain.passes[0], graph.texture(chain.first))
        Swag.require(first.aliased == (frame > 0) and first.discardContent)
        let second = aliasingBarrier(ref graph, chain.passes[1], graph.texture(chain.second))
        Swag.require(not second.aliased and second.discardContent)
        Swag.require(graph.pooledCount() == 3 and graph.heapCount() == 1)
        Swag.require(device.heaps.count == 1 and device.placements.count == 3)
    }

    // Without aliasing, each texture of the chain keeps memory of its own.
    graph.release(gpu)
    graph.aliasing = false
    discard aliasingChain(ref graph, gpu, display, 16)
    let separate = graph.memoryStats()
    Swag.require(separate.placed == 0 and
                 separate.transientBytes == 2 * large + small and
                 separate.heapBytes == 0)
}

// A short range can reuse a low offset after a larger resource dies, even when
// the resource placed before it is still live at a higher offset. Later ranges
// must see both placements and fit into the remaining gap.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let result = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(result)
    var graph: RenderGraph
    graph.aliasing = true
    defer graph.release(gpu)
    graph.begin()

    let initial = graph.createBuffer("initial", {size: 1536, usage: .Storage})
    let shared  = graph.createBuffer("shared", {size: 1024, usage: .Storage})
    let reused  = graph.createBuffer("reused", {size: 768, usage: .Storage})
    let scratch = graph.createBuffer("scratch", {size: 512, usage: .Storage})
    let final   = graph.createBuffer("final", {size: 256, usage: .Storage})
    let output  = graph.importBuffer("output", result)

    let prepare = graph.addPass("prepare", .Compute)
    graph.write(prepare, initial)
    let derive = graph.addPass("derive", .Compute)
    graph.read(derive, initial)
    graph.write(derive, shared)
    let work = graph.addPass("work", .Compute)
    graph.write(work, reused)
    graph.write(work, scratch)
    let finish = graph.addPass("finish", .Compute)
    graph.read(finish, shared)
    graph.read(finish, scratch)
    graph.write(finish, final)
    let show = graph.addPass("show", .Compute)
    graph.read(show, reused)
    graph.read(show, final)
    graph.write(show, output)

    var recorder: GraphBarrierPass
    let recorders: [5] IRenderPass = [ref recorder, ref recorder, ref recorder, ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    let resources = [initial, shared, reused, scratch, final]
    let offsets: [resources.count] u64 = [0, 1536, 0, 768, 1280]
    for resource, index in resources
    {
        let placed = unwrap device.placementOf(graph.buffer(resource).id)
        Swag.require(placed.offset == offsets[index])
    }
    Swag.require(graph.memoryStats().transientBytes == 2560)
}

// A frame that outgrows the heap gets a larger one, and the old heap goes with the last resource
// placed in it, once frames have stopped using them.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 8, height: 8})
    var graph:  RenderGraph
    graph.aliasing = true
    defer graph.release(gpu)

    discard aliasingChain(ref graph, gpu, display, 16)
    let small = device.heaps[0].id
    Swag.require(graph.heapCount() == 1)
    discard aliasingChain(ref graph, gpu, display, 512)
    Swag.require(graph.heapCount() == 2 and device.heaps.count == 2)
    for _ in 3
    {
        discard aliasingChain(ref graph, gpu, display, 512)
    }

    Swag.require(graph.heapCount() == 1 and
                 not device.owns(small, .Heap) and
                 device.owns(device.heaps[1].id, .Heap))
    Swag.require(graph.pooledCount() == 3 and device.placements.count == 6)
    graph.release(gpu)
    Swag.require(device.liveCount() == 1)
}

// A resource that moves between queues keeps memory of its own; the others of each queue are
// placed in a heap of that queue.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 8, height: 8})
    var graph:  RenderGraph
    graph.aliasing = true
    defer graph.release(gpu)

    graph.begin()
    let local   = graph.createTexture("local", {width: 8, height: 8, format: .Rgba8, mipmaps: false, storage: true})
    let shared  = graph.createTexture("shared", {width: 8, height: 8, format: .Rgba8, mipmaps: false, storage: true})
    let shown   = graph.importTarget("display", display)
    let compute = graph.addPass("compute", .Compute, .Compute)
    graph.write(compute, local)
    let mixed = graph.addPass("mixed", .Compute, .Compute)
    graph.read(mixed, local)
    graph.write(mixed, shared)
    let show = graph.addPass("show")
    graph.read(show, shared)
    graph.write(show, shown)
    var nothing:   AliasingPass
    var output = AliasingPass{shown}
    let recorders: [3] IRenderPass = [ref nothing, ref nothing, ref output]
    expect graph.execute(gpu, recorders)

    let memory = graph.memoryStats()
    Swag.require(memory.resources == 2 and memory.placed == 1 and graph.heapCount() == 1)
    Swag.require(device.placementOf(graph.texture(local).id) != null and device.placementOf(graph.texture(shared).id) == null)
}

// Peak memory spans passes that do not use a resource and includes a transient used just once.
// A culled producer contributes nothing, and repeated accesses in one pass count once.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let outputBuffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(outputBuffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()

    let heldDesc = BufferDesc{size: 256, usage: .Storage}
    let scratchDesc = BufferDesc{size: 512, usage: .Storage}
    let held = graph.createBuffer("held across passes", heldDesc)
    let scratch = graph.createBuffer("scratch for a single pass", scratchDesc)
    let unused = graph.createBuffer("unused", {size: 8192, usage: .Storage})
    let output = graph.importBuffer("result", outputBuffer)
    let prepare = graph.addPass("prepare held state", .Compute)
    graph.write(prepare, held)
    let work = graph.addPass("independent work", .Compute)
    graph.write(work, scratch)
    graph.read(work, scratch)
    graph.write(work, output)
    let dead = graph.addPass("unused work", .Compute)
    graph.write(dead, unused)
    let consume = graph.addPass("consume held state", .Compute)
    graph.read(consume, held)
    graph.write(consume, output)

    var recorder: GraphBarrierPass
    let recorders: [4] IRenderPass = [ref recorder, ref recorder, ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    Swag.require(not graph.isLive(dead))
    let bytes = (expect gpu.bufferMemory(heldDesc)).size + (expect gpu.bufferMemory(scratchDesc)).size
    let memory = graph.memoryStats()
    Swag.require(memory.resources == 2 and memory.resourceBytes == bytes and memory.peakBytes == bytes)
}
