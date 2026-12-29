#global private

using Core, Core.Math

// A pass that draws into its target, or records nothing for a buffer or a compute pass.
struct BarrierPass
{
    resource: GraphResource
    draws:    bool
}

impl IRenderPass for BarrierPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if .draws
        {
            commands.resumePass(graph.target(.resource))
            commands.endPass()
        }
    }
}

// Requires `barrier` to move the image `aspect` of target `target` from `before` to `after`.
func requireTargetBarrier(barrier: Barrier, target: TargetHandle, aspect: TargetAspect, before, after: ResourceState)
{
    Swag.require(barrier.resource == .Target and barrier.target.id == target.id and barrier.aspect == aspect)
    Swag.require(barrier.before == before and barrier.after == after)
}

// The frame of the renderer: the forward pass draws the scene color, overlays draw over it, and
// the output pass samples it into the display. Each pass finds its targets in the states it
// needs, the recording device checks every state of the lists, and the state a frame
// leaves a pooled target in starts the next frame.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    for frame in 2
    {
        graph.begin()
        let scene   = graph.createTarget("scene", {width: 4, height: 4, format: .Rgba16Float, sampled: true})
        let shown   = graph.importTarget("display", display)
        var draw    = BarrierPass{scene, true}
        var over    = BarrierPass{scene, true}
        var output  = BarrierPass{shown, true}
        let forward = graph.addPass("forward")
        graph.write(forward, scene)
        let overlays = graph.addPass("overlays")
        graph.read(overlays, scene)
        graph.write(overlays, scene)
        let present = graph.addPass("output")
        graph.read(present, scene)
        graph.write(present, shown)
        let recorders: [3] IRenderPass = [ref draw, ref over, ref output]
        expect graph.execute(gpu, recorders)
        let sceneTarget = graph.target(scene)

        // The first use of the transient target discards what the previous frame left in it,
        // after waiting for it: a sample on the second frame.
        let first = graph.barriersBefore(forward)
        Swag.require(first.count == 2 and first[0].discardContent and first[1].discardContent)
        requireTargetBarrier(first[0], sceneTarget, .Color, frame == 0 ? .ColorTarget : .ShaderRead, .ColorTarget)
        requireTargetBarrier(first[1], sceneTarget, .Depth, .DepthWrite, .DepthWrite)

        // Drawing over the scene orders the two passes without a change of state; the load is
        // not a sample.
        let second = graph.barriersBefore(overlays)
        Swag.require(second.count == 2 and not second[0].discardContent)
        requireTargetBarrier(second[0], sceneTarget, .Color, .ColorTarget, .ColorTarget)
        requireTargetBarrier(second[1], sceneTarget, .Depth, .DepthWrite, .DepthWrite)

        // The output samples the scene from its shaders and draws into the display, which leaves
        // the frame in the state it entered it in, so no barrier follows the last pass.
        let third = graph.barriersBefore(present)
        Swag.require(third.count == 3)
        requireTargetBarrier(third[0], sceneTarget, .Color, .ColorTarget, .ShaderRead)
        Swag.require(third[0].afterStages == (.Vertex | .Fragment))
        requireTargetBarrier(third[1], display, .Color, .ColorTarget, .ColorTarget)
        requireTargetBarrier(third[2], display, .Depth, .DepthWrite, .DepthWrite)
        Swag.require(device.stateOf(display.id) == .ColorTarget and device.stateOf(sceneTarget.id) == .ShaderRead)

        // One submission runs the three lists on the graphics queue.
        let batch = device.batches.back()
        Swag.require(batch.queue == .Graphics and batch.count == 3 and batch.waits.isEmpty())
        Swag.require(device.submissions.back().barriers.count == 3)
        Swag.require(graph.submissions().count == 1 and graph.submissions()[0].value == cast(u64, frame + 1))
    }
}

// A buffer written on the compute queue and read by a graphics pass moves between queues: the
// compute list releases it, the graphics list acquires it, and the graphics submission waits for
// the compute one. A later compute pass on the graphics queue widens the stages that see it, and
// the imported buffer leaves the frame in the state it entered it in.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    let particles       = expect gpu.createBuffer(BufferDesc{size: 256, usage: .Storage | .Vertex}, [])
    let bounds          = expect gpu.createBuffer(BufferDesc{size: 256, usage: .Storage}, [])
    defer gpu.destroyBuffer(bounds)
    var graph: RenderGraph
    defer graph.release(gpu)

    graph.begin()
    let data     = graph.importBuffer("particles", particles)
    let boxes    = graph.importBuffer("bounds", bounds)
    let shown    = graph.importTarget("display", display)
    var simulate = BarrierPass{data, false}
    var draw     = BarrierPass{shown, true}
    var count    = BarrierPass{data, false}
    let update   = graph.addPass("simulate", .Compute, .Compute)
    graph.write(update, data)
    graph.write(update, boxes)
    let render = graph.addPass("draw")
    graph.read(render, data)
    graph.read(render, boxes)
    graph.write(render, shown)
    let tally = graph.addPass("count", .Compute)
    graph.read(tally, data)
    graph.write(tally, shown)
    let recorders: [3] IRenderPass = [ref simulate, ref draw, ref count]
    expect graph.execute(gpu, recorders)

    // The compute pass makes the buffer writable by its shaders.
    let first = graph.barriersBefore(update)
    Swag.require(first.count == 2 and first[0].resource == .Buffer and first[0].buffer.id == particles.id)
    Swag.require(first[0].before == .AnyRead and
                 first[0].after == .ShaderWrite and
                 first[0].afterStages == .Compute)
    Swag.require(not first[0].isQueueTransfer())

    // The graphics pass acquires it from the compute queue, readable by its shaders.
    let second = graph.barriersBefore(render)
    Swag.require(second[0].before == .ShaderWrite and second[0].after == .ShaderRead)
    Swag.require(second[0].fromQueue == .Compute and second[0].toQueue == .Graphics)
    Swag.require(second[0].afterStages == (.Vertex | .Fragment))

    // Both releases follow the compute work, in the same order as the acquires.
    Swag.require(device.submissions.count == 3)
    let simulated = ref device.submissions[0]
    Swag.require(simulated.queue == .Compute and simulated.barriers.count == 4)
    for index in 2
    {
        let released = simulated.barriers[index + 2].barrier
        Swag.require(released.isQueueTransfer() and released.toQueue == .Graphics)
        Swag.require(released.buffer.id == second[index].buffer.id)
    }

    // Both buffers cross queues. The graphics submission waits once and runs both lists.
    Swag.require(device.batches.count == 2)
    Swag.require(device.batches[0].queue == .Compute and
                 device.batches[1].queue == .Graphics and
                 device.batches[1].count == 2)
    Swag.require(device.batches[1].waits.count == 1 and device.batches[1].waits[0].queue == .Compute)
    Swag.require(device.batches[1].waits[0].value == device.batches[0].ticket.value)

    // A compute read after the graphics read needs the content visible to one more stage, and the
    // buffer goes back to its resting state after the last pass.
    let third = graph.barriersBefore(tally)
    Swag.require(third[0].before == .ShaderRead and
                 third[0].after == .ShaderRead and
                 third[0].afterStages == .Compute)
    let last = device.submissions[2].barriers.back().barrier
    Swag.require(last.before == .ShaderRead and last.after == .AnyRead)
    Swag.require(last.beforeStages == (.Vertex | .Fragment | .Compute))
    Swag.require(device.stateOf(particles.id) == .AnyRead)
}

// Independent graphics work can start while compute is still running. Its transient storage
// must remain distinct from storage compute can still be writing, even across frames.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let desc   = BufferDesc{size: 256, usage: .Storage}
    let result = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(result)
    var graph: RenderGraph
    defer graph.release(gpu)
    var empty:     BarrierPass
    let recorders: [4] IRenderPass = [ref empty, ref empty, ref empty, ref empty]
    for _ in 2
    {
        let signal = expect gpu.createBuffer(desc, [])
        defer gpu.destroyBuffer(signal)
        graph.begin()
        let scratch = graph.createBuffer("compute scratch", desc)
        let tiles   = graph.createBuffer("graphics tiles", desc)
        let ready   = graph.importBuffer("compute result", signal)
        let output  = graph.importBuffer("output", result)
        let prepare = graph.addPass("prepare", .Compute, .Compute)
        graph.write(prepare, scratch)
        let finish = graph.addPass("finish", .Compute, .Compute)
        graph.read(finish, scratch)
        graph.write(finish, ready)
        let independent = graph.addPass("tiles", .Compute)
        graph.write(independent, tiles)
        let combine = graph.addPass("combine", .Compute)
        graph.read(combine, tiles)
        graph.read(combine, ready)
        graph.write(combine, output)
        let first = device.batches.count
        expect graph.execute(gpu, recorders)

        Swag.require(graph.buffer(scratch).id != graph.buffer(tiles).id and graph.pooledCount() == 2)
        Swag.require(device.batches.count == first + 3)
        let compute          = device.batches[first]
        let independentBatch = device.batches[first + 1]
        let dependentBatch   = device.batches[first + 2]
        Swag.require(compute.queue == .Compute and compute.count == 2)
        Swag.require(independentBatch.queue == .Graphics and
                     independentBatch.count == 1 and
                     independentBatch.waits.isEmpty())
        Swag.require(dependentBatch.queue == .Graphics and
                     dependentBatch.count == 1 and
                     dependentBatch.waits.count == 1)
        Swag.require(dependentBatch.waits[0].queue == .Compute and dependentBatch.waits[0].value == compute.ticket.value)
    }
}

// Release graphics after the last compute result it needs, while independent compute continues.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let desc  = BufferDesc{size: 256, usage: .Storage}
    let saved = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(saved)
    let shown = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(shown)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    let a      = graph.createBuffer("first result", desc)
    let b      = graph.createBuffer("second result", desc)
    let other  = graph.importBuffer("independent result", saved)
    let output = graph.importBuffer("output", shown)
    let first  = graph.addPass("first", .Compute, .Compute)
    graph.write(first, a)
    let second = graph.addPass("second", .Compute, .Compute)
    graph.write(second, b)
    let tail = graph.addPass("independent", .Compute, .Compute)
    graph.write(tail, other)
    let draw = graph.addPass("draw")
    graph.read(draw, b)
    graph.read(draw, a)
    graph.write(draw, output)

    var empty:     BarrierPass
    let recorders: [4] IRenderPass = [ref empty, ref empty, ref empty, ref empty]
    expect graph.execute(gpu, recorders)
    Swag.require(device.batches.count == 3)
    let ready       = device.batches[0]
    let independent = device.batches[1]
    let graphics    = device.batches[2]
    Swag.require(ready.queue == .Compute and ready.count == 2 and ready.waits.isEmpty())
    Swag.require(independent.queue == .Compute and independent.count == 1 and independent.waits.isEmpty())
    Swag.require(graphics.queue == .Graphics and graphics.count == 1 and graphics.waits.count == 1)
    Swag.require(graphics.waits[0].queue == .Compute and graphics.waits[0].value == ready.ticket.value)
}

// Reusing the graph alternates one graphics submission and two submissions joined by a wait.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let data         = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(data)
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)

    for asyncCompute in [false, true, false, true]
    {
        device.featureSet.asyncCompute = asyncCompute
        let first = device.batches.count
        graph.begin()
        let buffer  = graph.importBuffer("data", data)
        let target  = graph.importTarget("display", display)
        let compute = graph.addPass("prepare", .Compute, .Compute)
        graph.write(compute, buffer)
        let draw = graph.addPass("draw")
        graph.read(draw, buffer)
        graph.write(draw, target)
        var prepare = BarrierPass{buffer, false}
        var render  = BarrierPass{target, true}
        let recorders: [2] IRenderPass = [ref prepare, ref render]
        expect graph.execute(gpu, recorders)

        let batch = device.batches.back()
        let barrier = graph.barriersBefore(draw)[0]
        let tickets = graph.submissions()
        Swag.require(batch.queue == .Graphics and tickets.count and tickets[tickets.count - 1] == batch.ticket)
        Swag.require(barrier.before == .ShaderWrite and barrier.after == .ShaderRead)
        if asyncCompute
        {
            Swag.require(device.batches.count == first + 2 and tickets.count == 2)
            let producer = device.batches[first]
            Swag.require(producer.queue == .Compute and producer.count == 1 and producer.waits.isEmpty())
            Swag.require(batch.count == 1 and batch.waits.toSlice() == [producer.ticket] and barrier.isQueueTransfer())
        }
        else
        {
            Swag.require(device.batches.count == first + 1 and tickets.count == 1)
            Swag.require(batch.count == 2 and batch.waits.isEmpty() and not barrier.isQueueTransfer())
        }
    }
}

// Two transient targets that share one pooled target hand it over with a barrier that waits for
// the reads of the first and discards its content for the second.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    graph.begin()
    let desc                         = TargetDesc{width: 4, height: 4, format: .Rgba16Float, sampled: true}
    let a                            = graph.createTarget("a", desc)
    let b                            = graph.createTarget("b", desc)
    let c                            = graph.createTarget("c", desc)
    let d                            = graph.importTarget("display", display)
    var passes:    [4] BarrierPass   = [{a, true}, {b, true}, {c, true}, {d, true}]
    let resources: [4] GraphResource = [a, b, c, d]
    var declared:  [4] GraphPass
    for index in 4
    {
        declared[index] = graph.addPass("chain")
        if index > 0
        {
            graph.read(declared[index], resources[index - 1])
        }

        graph.write(declared[index], resources[index])
    }

    let recorders: [4] IRenderPass = [ref passes[0], ref passes[1], ref passes[2], ref passes[3]]
    expect graph.execute(gpu, recorders)
    Swag.require(graph.target(a).id == graph.target(c).id)

    // `c` takes over the target `a` left sampled by the second pass.
    var handover: Barrier
    for barrier in graph.barriersBefore(declared[2]) where barrier.target.id == graph.target(c).id and barrier.aspect == .Color
    {
        handover = barrier
    }

    Swag.require(handover.before == .ShaderRead and handover.after == .ColorTarget and handover.discardContent)
}

// A pass that draws into the texture of its resource.
struct TextureDrawPass
{
    resource: GraphResource
}

impl IRenderPass for TextureDrawPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginTexturePass({graph.texture(.resource)}, {})
        commands.endPass()
    }
}

// A texture of the caller handed from the pass that draws it to the pass that samples it: the
// writer discards what the texture held and finds it as a color image without a depth image, and
// the reader samples it. A frame where nothing reads the texture drops its writer.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let copy = expect gpu.createTexture({width: 4, height: 4, format: .Rgba16Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(copy)
    let display = expect gpu.createTarget({width: 4, height: 4})
    var graph: RenderGraph
    defer graph.release(gpu)

    for read in [false, true]
    {
        graph.begin()
        let texture = graph.importTexture("copy", copy)
        let shown   = graph.importTarget("display", display)
        var copier  = TextureDrawPass{texture}
        var reader  = BarrierPass{shown, true}
        let written = graph.addPass("copy")
        graph.write(written, texture)
        let sampling = graph.addPass("sample")
        if read
        {
            graph.read(sampling, texture)
        }

        graph.write(sampling, shown)
        let recorders: [2] IRenderPass = [ref copier, ref reader]
        expect graph.execute(gpu, recorders)
        Swag.require(graph.isLive(written) == read and graph.texture(texture).id == copy.id)
        if not read
        {
            continue
        }

        let drawn = graph.barriersBefore(written)
        Swag.require(drawn.count == 1 and drawn[0].resource == .Texture and drawn[0].texture.id == copy.id)
        Swag.require(drawn[0].after == .ColorTarget and drawn[0].discardContent)

        let sampled = graph.barriersBefore(sampling)
        Swag.require(sampled[0].resource == .Texture and
                     sampled[0].before == .ColorTarget and
                     sampled[0].after == .ShaderRead)
        Swag.require(device.stateOf(copy.id) == .ShaderRead)
    }
}

// Non-adjacent reads of the same buffer widen its state once. Neither the
// intervening buffer nor the next pass inherits that combined state.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let vertices        = expect gpu.createBuffer(BufferDesc{size: 256, usage: .Storage | .Vertex}, [])
    defer gpu.destroyBuffer(vertices)
    let other = expect gpu.createBuffer(BufferDesc{size: 256, usage: .Storage}, [])
    defer gpu.destroyBuffer(other)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    let data   = graph.importBuffer("vertices", vertices)
    let output = graph.importBuffer("output", other)
    let draw   = graph.addPass("draw")
    graph.use(draw, data, .VertexInput)
    graph.write(draw, output)
    graph.use(draw, data, .StorageRead)
    let next = graph.addPass("consume")
    graph.read(next, data)
    graph.write(next, output)

    var recorder:  BarrierPass
    let recorders: [2] IRenderPass = [ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    let first = graph.barriersBefore(draw)
    Swag.require(first.count == 1 and first[0].buffer.id == other.id)
    let second = graph.barriersBefore(next)
    Swag.require(second.count == 2 and second[0].before == .AnyRead and second[0].after == .ShaderRead)
}

// Importing the same buffer for two passes must still carry its producer to the consuming queue.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let desc = BufferDesc{size: 16, usage: .Storage}
    let buffer = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(buffer)
    let outputBuffer = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(outputBuffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()

    let producerBuffer = graph.importBuffer("positions to update", buffer)
    let consumerBuffer = graph.importBuffer("positions to read", buffer)
    let output = graph.importBuffer("output", outputBuffer)
    let produce = graph.addPass("prepare", .Compute, .Compute)
    graph.write(produce, producerBuffer)
    let consume = graph.addPass("consume", .Compute)
    graph.read(consume, consumerBuffer)
    graph.write(consume, output)

    var pass: BarrierPass
    let recorders: [2] IRenderPass = [ref pass, ref pass]
    expect graph.execute(gpu, recorders)
    Swag.require(device.batches.count >= 2)
    let first = ref device.batches[0]
    let second = ref device.batches[1]
    Swag.require(first.queue == .Compute and second.queue == .Graphics)
    Swag.require(second.waits.count == 1, "the second import lost its producer's queue dependency")
    Swag.require(second.waits[0].queue == first.queue and second.waits[0].value == first.ticket.value)
    Swag.require(producerBuffer.id == consumerBuffer.id)
    Swag.require(device.stateOf(buffer.id) == .AnyRead)
}

// A physical resource cannot have two initial states in one graph execution.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()

    let first = graph.importBuffer("positions", buffer, .AnyRead)
    let second = graph.importBuffer("same positions", buffer, .ShaderRead)
    let pass = graph.addPass("update", .Compute)
    graph.read(pass, first)
    graph.write(pass, second)
    var recorder: BarrierPass
    let recorders: [1] IRenderPass = [ref recorder]
    requireError(try graph.execute(gpu, recorders), Errors.BadParameterError, message: "the render graph imports 'positions' with conflicting states or lifetimes")
    Swag.require(device.batches.isEmpty())
}

// A color-only consumer on compute must leave the depth image on graphics.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 4, height: 4, sampled: true, sampledDepth: true})
    defer gpu.destroyTarget(target)
    let desc = BufferDesc{size: 16, usage: .Storage}
    let colorResult = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(colorResult)
    let depthResult = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(depthResult)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()

    let surface = graph.importTarget("surface", target)
    let draw = graph.addPass("draw surface")
    graph.write(draw, surface)
    let color = graph.addPass("read color", .Compute, .Compute)
    graph.read(color, surface)
    graph.write(color, graph.importBuffer("color result", colorResult))
    let depth = graph.addPass("read depth", .Compute)
    graph.use(depth, surface, .DepthRead)
    graph.write(depth, graph.importBuffer("depth result", depthResult))

    var recorder: BarrierPass
    let recorders: [3] IRenderPass = [ref recorder, ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    Swag.require(device.batches.count == 3)
    let drawing = ref device.batches[0]
    let colors = ref device.batches[1]
    let depths = ref device.batches[2]
    Swag.require(drawing.queue == .Graphics and colors.queue == .Compute and depths.queue == .Graphics)
    Swag.require(colors.waits.count == 1 and colors.waits[0].value == drawing.ticket.value)
    Swag.require(depths.waits.isEmpty(), "reading depth waited for a color-only pass on compute")
    let depthBarrier = graph.barriersBefore(depth)[0]
    requireTargetBarrier(depthBarrier, target, .Depth, .DepthWrite, .DepthRead)
    Swag.require(not depthBarrier.isQueueTransfer())

    let colorBarriers = ref device.submissions[1].barriers
    let depthBarriers = ref device.submissions[2].barriers
    Swag.require(colorBarriers.count == 4 and depthBarriers.count == 4)
    let restoredColor = colorBarriers[2].barrier
    requireTargetBarrier(restoredColor, target, .Color, .ShaderRead, .ColorTarget)
    Swag.require(restoredColor.fromQueue == .Compute and restoredColor.toQueue == .Compute)
    let restoredDepth = depthBarriers[2].barrier
    requireTargetBarrier(restoredDepth, target, .Depth, .DepthRead, .DepthWrite)
    Swag.require(restoredDepth.fromQueue == .Graphics and restoredDepth.toQueue == .Graphics)
}

// A pooled target stays unavailable while one of its images is still read by another queue.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let colorResult = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(colorResult)
    let depthResult = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(depthResult)
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.aliasing = false
    graph.begin()

    let desc = TargetDesc{width: 4, height: 4, sampled: true, sampledDepth: true}
    let first = graph.createTarget("first surface", desc)
    let second = graph.createTarget("second surface", desc)
    let draw = graph.addPass("draw first surface")
    graph.write(draw, first)
    let color = graph.addPass("read color", .Compute, .Compute)
    graph.read(color, first)
    graph.write(color, graph.importBuffer("color result", colorResult))
    let depth = graph.addPass("read depth", .Compute)
    graph.use(depth, first, .DepthRead)
    graph.write(depth, graph.importBuffer("depth result", depthResult))
    let redraw = graph.addPass("draw second surface")
    graph.write(redraw, second)
    let show = graph.addPass("show second surface")
    graph.read(show, second)
    graph.write(show, graph.importTarget("display", display))

    var recorder: BarrierPass
    let recorders: [5] IRenderPass = [ref recorder, ref recorder, ref recorder, ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    Swag.require(graph.target(first).id != graph.target(second).id, "a pooled target still read on compute was reused on graphics")
    Swag.require(device.batches.back().waits.isEmpty())
}

// Moving both images to one compute pass needs two releases and just one submission wait.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 4, height: 4, sampled: true, sampledDepth: true})
    defer gpu.destroyTarget(target)
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()

    let surface = graph.importTarget("surface", target)
    let draw = graph.addPass("draw surface")
    graph.write(draw, surface)
    let read = graph.addPass("read both images", .Compute, .Compute)
    graph.read(read, surface)
    graph.use(read, surface, .DepthRead)
    graph.write(read, graph.importBuffer("result", buffer))

    var recorder: BarrierPass
    let recorders: [2] IRenderPass = [ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    let releases = ref device.submissions[0].barriers
    let acquires = graph.barriersBefore(read)
    Swag.require(releases.count == 4 and acquires.count == 3)
    let color = releases[2].barrier
    let depth = releases[3].barrier
    requireTargetBarrier(color, target, .Color, .ColorTarget, .ShaderRead)
    requireTargetBarrier(depth, target, .Depth, .DepthWrite, .DepthRead)
    Swag.require(color.fromQueue == .Graphics and color.toQueue == .Compute)
    Swag.require(depth.fromQueue == .Graphics and depth.toQueue == .Compute)
    requireTargetBarrier(acquires[0], target, .Color, .ColorTarget, .ShaderRead)
    requireTargetBarrier(acquires[1], target, .Depth, .DepthWrite, .DepthRead)
    Swag.require(acquires[0].isQueueTransfer() and acquires[1].isQueueTransfer())
    Swag.require(device.batches.count == 2 and device.batches[1].waits.count == 1)
    Swag.require(device.batches[1].waits[0].value == device.batches[0].ticket.value)
}

// A host transfer is waited on at the overlay's first consumer. The unrelated graphics
// prefix can start while the producer is still running.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    let output = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(output)
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)

    var release = Barrier.ofBuffer(buffer, .AnyRead, .AnyRead)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    var producer: CommandList
    producer.barrier(release)
    let lists: [1] *const CommandList = [ref producer]
    let ready = expect gpu.submit({queue: .Transfer, lists: lists})

    graph.begin()
    var overlayRecorders: Array!{OverlayRecorder}
    var outputDraws, screenDraws: OverlayLatePasses
    var overlay = OverlayGraph{graph: ref graph, recorders: ref overlayRecorders, output: ref outputDraws, screen: ref screenDraws}
    let input = overlay.importBufferAfter("host data", buffer, ready).id
    let result = graph.importBuffer("result", output)
    let prefix = graph.addPass("independent prefix", .Compute)
    graph.write(prefix, result)
    let consumer = graph.addPass("overlay reads host data", .Compute)
    graph.read(consumer, input)
    graph.write(consumer, result)
    var recorder: BarrierPass
    let recorders: [2] IRenderPass = [ref recorder, ref recorder]
    expect graph.execute(gpu, recorders)
    Swag.require(device.batches.count == 3 and device.waited == 0)
    Swag.require(graph.passTickets.capacity == 0)
    Swag.require(device.batches[1].waits.isEmpty())
    let waits = device.batches[2].waits.toSlice()
    Swag.require(waits.count == 1 and waits[0].queue == .Transfer and waits[0].value == ready.value)
    let barriers = graph.barriersBefore(consumer)
    let acquire = barriers[0]
    Swag.require(acquire.buffer.id == buffer.id and acquire.fromQueue == .Transfer and acquire.toQueue == .Graphics)
    Swag.require(acquire.before == .AnyRead and acquire.after == .AnyRead)
    let transition = barriers[1]
    Swag.require(transition.buffer.id == buffer.id and not transition.isQueueTransfer())
    Swag.require(transition.before == .AnyRead and transition.after == .ShaderRead)
    let commands = graph.lists[graph.passes[consumer.id - 1].firstList].commands.toSlice()
    Swag.require(commands[0].kind == .Barrier and commands[0].count == 1 and commands[1].kind == .Barrier,
                 "the ownership acquire must complete before the state transition")

    // A resource the graph never reads creates no wait, and an unissued ticket
    // on a live import is rejected before recording or submitting the graph.
    graph.begin()
    discard overlay.importBufferAfter("host data", buffer, ready)
    discard overlay.importBuffer("duplicate without producer", buffer)
    let submitted = device.batches.count
    requireError(try graph.execute(gpu, []), message: "the render graph imports 'host data' with conflicting producer tickets")
    Swag.require(device.batches.count == submitted)

    graph.begin()
    let future = SubmitTicket{.Transfer, ready.value + 1}
    discard overlay.importBufferAfter("unused upload", buffer, future)
    let pass = graph.addPass("unrelated graphics", .Compute)
    graph.write(pass, graph.importBuffer("result", output))
    let single: [1] IRenderPass = [ref recorder]
    expect graph.execute(gpu, single)
    Swag.require(device.batches.back().waits.isEmpty())

    graph.begin()
    let invalid = overlay.importBufferAfter("future upload", buffer, future).id
    let reader = graph.addPass("reads unissued upload", .Compute)
    graph.read(reader, invalid)
    graph.write(reader, graph.importBuffer("result", output))
    let beforeInvalid = device.batches.count
    requireError(try graph.execute(gpu, single), message: "the producer ticket of 'future upload' names no usable submission on this device")
    Swag.require(device.batches.count == beforeInvalid)

    graph.begin()
    let released   = overlay.importBufferAfter("released host data", buffer, ready).id
    let wrongQueue = graph.addPass("compute before graphics acquires", .Compute, .Compute)
    graph.read(wrongQueue, released)
    graph.write(wrongQueue, graph.importBuffer("result", output))
    requireError(try graph.execute(gpu, single), message: "the producer of 'released host data' released it to graphics")
    Swag.require(graph.tickets.isEmpty() and device.batches.count == beforeInvalid and device.waited == 0)
}

// A complete overwrite prunes the earlier writer but still acquires the host's queue release.
#test
{
    for replaces in [false, true]
    {
        var device = RecordingDevice{holdQueues: true}
        let gpu: IDevice = ref device
        let desc = BufferDesc{size: 16, usage: .Storage}
        let host = expect gpu.createBuffer(desc, [])
        defer gpu.destroyBuffer(host)
        var graph: RenderGraph
        defer graph.release(gpu)
        defer device.completeAll()

        var release = Barrier.ofBuffer(host, .AnyRead, .AnyRead)
        release.fromQueue = .Transfer
        release.toQueue   = .Graphics
        var upload: CommandList
        upload.barrier(release)
        let ready = expect gpu.submit({queue: .Transfer, lists: [ref upload]})
        Swag.require(not gpu.isComplete(ready))

        graph.begin()
        let output = graph.importBuffer("host output", host, ready: ready)
        let intermediate = graph.createBuffer("earlier writer input", desc)
        let prepare = graph.addPass("prepare the earlier writer", .Compute)
        graph.write(prepare, intermediate)
        let earlier = graph.addPass("write the earlier output", .Compute)
        graph.read(earlier, intermediate)
        graph.write(earlier, output)
        let latest = graph.addPass("write the latest output", .Compute)
        graph.use(latest, output, .StorageWrite, replaces: replaces)

        var recorder: BarrierPass
        let recorders: [3] IRenderPass = [ref recorder, ref recorder, ref recorder]
        expect graph.execute(gpu, recorders)
        let keepEarlier = not replaces
        Swag.require(graph.passes[0].live == keepEarlier and graph.passes[1].live == keepEarlier and graph.passes[2].live)
        Swag.require(graph.buffer(intermediate).isValid() == keepEarlier)
        Swag.require(device.batches.count == (replaces ? 2 : 3) and device.waited == 0)
        if not replaces
        {
            Swag.require(device.batches[1].waits.isEmpty())
        }

        Swag.require(device.batches.back().waits.toSlice() == [ready])
        let acquire = graph.barriersBefore(replaces ? latest : earlier)[0]
        Swag.require(acquire.buffer.id == host.id and acquire.fromQueue == .Transfer and acquire.toQueue == .Graphics)
        Swag.require(acquire.before == .AnyRead and acquire.after == .AnyRead)
    }
}

// A device intermediary can expose the polling service without exposing the separate
// ownership check.
struct PollingDeviceProxy
{
    using base: DeviceProxy
    pollFails:  bool
    polls:      u32
}

impl IDevice for PollingDeviceProxy {}

impl Gpu.ISubmissionTicketPolling for PollingDeviceProxy
{
    mtd impl pollSubmissionTicket(ticket: SubmitTicket)->bool fail
    {
        .polls += 1
        if .pollFails
        {
            fail Swag.SystemError{"the host timeline cannot be queried"}
        }

        let validation = expect cast(Gpu.ISubmissionTicketValidation, .device)
        if not validation.ownsSubmissionTicket(ticket)
        {
            fail Errors.BadParameterError{"the producer was never submitted"}
        }

        return .device.isComplete(ticket)
    }
}

// The graph can validate a pending producer without a CPU wait even when its device only
// forwards the fallible polling service. Several buffers can share one pending ticket.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let direct: IDevice = ref device
    var wrapped         = PollingDeviceProxy{base: {device: direct}}
    let gpu:    IDevice = ref wrapped
    Swag.require(gpu is Gpu.ISubmissionTicketPolling)
    Swag.require(not (gpu is Gpu.ISubmissionTicketValidation))

    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    let paired = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    let output = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(output)
    defer gpu.destroyBuffer(paired)
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    var recorder:  BarrierPass
    let recorders: [2] IRenderPass = [ref recorder, ref recorder]

    var release = Barrier.ofBuffer(buffer, .AnyRead, .AnyRead)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    var producer: CommandList
    producer.barrier(release)
    release.buffer = paired
    producer.barrier(release)
    let ready = expect direct.submit({queue: .Transfer, lists: [ref producer]})
    Swag.require(not gpu.isComplete(ready))
    let tickets:  [3] SubmitTicket = [ready, {.Transfer, ready.value + 1}, ready]
    for ticket, run in tickets
    {
        graph.begin()
        let input = graph.importBuffer("host data", buffer, ready: ready)
        let other = graph.importBuffer("paired host data", paired, ready: ticket)
        let result = graph.importBuffer("result", output)
        let first = graph.addPass("reads host data", .Compute)
        graph.read(first, input)
        graph.write(first, result)
        let second = graph.addPass("reads paired host data", .Compute)
        graph.read(second, other)
        graph.write(second, result)

        let before = device.batches.count
        wrapped.polls = 0
        switch run
        {
        case 0:
            expect graph.execute(gpu, recorders)
            Swag.require(device.batches.count == before + 1)
            Swag.require(device.batches.back().count == 2 and device.batches.back().waits.toSlice() == [ready])
            Swag.require(device.waited == 0 and wrapped.polls == 1)

        case 1:
            requireError(try graph.execute(gpu, recorders), message: "the producer ticket of 'paired host data' names no usable submission on this device")
            Swag.require(device.batches.count == before and wrapped.polls == 2)

        default:
            wrapped.pollFails = true
            requireError(try graph.execute(gpu, recorders), message: "the host timeline cannot be queried")
            Swag.require(device.batches.count == before and wrapped.polls == 1)
        }
    }
}

// An explicitly returned buffer makes the round trip even if the only consumer was
// pruned. A live compute reader gives the buffer back to graphics before the host release.
#test
{
    for reads in [false, true]
    {
        var device: RecordingDevice
        device.holdQueues = true
        let gpu: IDevice = ref device
        let buffer = expect gpu.createBuffer({size: 16, usage: .Storage | .CopyDest}, [])
        let output = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
        defer gpu.destroyBuffer(output)
        defer gpu.destroyBuffer(buffer)

        var producer: CommandList
        var upload = Barrier.ofBuffer(buffer, .AnyRead, .CopyDest)
        upload.fromQueue = .Transfer
        upload.toQueue   = .Transfer
        producer.barrier(upload)
        var incoming = Barrier.ofBuffer(buffer, .CopyDest, .CopyDest)
        incoming.fromQueue = .Transfer
        producer.barriers([incoming], separate: true)
        let ready = expect gpu.submit({queue: .Transfer, lists: [ref producer]})

        var graph: RenderGraph
        defer graph.release(gpu)
        graph.begin()
        var overlayRecorders: Array!{OverlayRecorder}
        var outputDraws, screenDraws: OverlayLatePasses
        var overlay = OverlayGraph{graph: ref graph, recorders: ref overlayRecorders, output: ref outputDraws, screen: ref screenDraws}
        let input = overlay.importBufferAfter("return upload", buffer, ready, .CopyDest, returnToProducer: true).id
        let again = overlay.importBufferAfter("same upload", buffer, ready, .CopyDest, returnToProducer: true).id
        Swag.require(input.id == again.id)
        let result = graph.importBuffer("result", output)
        let initial = graph.addPass("first reader", .Compute)
        graph.read(initial, input)
        if reads
        {
            graph.write(initial, result)
        }

        let next = graph.addPass("compute reader", .Compute, .Compute)
        graph.read(next, input)
        if reads
        {
            graph.write(next, result)
        }

        var recorder: BarrierPass
        let recorders: [2] IRenderPass = [ref recorder, ref recorder]
        expect graph.execute(gpu, recorders)
        Swag.require(graph.isLive(initial) == reads and graph.isLive(next) == reads)
        Swag.require(device.waited == 0)
        let release = device.batches.back().ticket
        Swag.require(release.queue == .Graphics)
        let wait = device.batches.back().waits.back()
        Swag.require(wait.queue == (reads ? QueueKind.Compute : QueueKind.Transfer))
        let commands = device.submissions.back()
        let returned = commands.barriers.back().barrier
        Swag.require(returned.buffer.id == buffer.id and returned.fromQueue == .Graphics and returned.toQueue == .Transfer)
        Swag.require(returned.before == .CopyDest and returned.after == .CopyDest)
        let recorded = ref graph.lists[graph.passes.back().firstList].commands
        Swag.require(recorded.count >= 2 and recorded.back().kind == .Barrier and recorded.back().count == 1)

        var acquire: CommandList
        acquire.barrier(returned)
        let reused = expect gpu.submit({queue: .Transfer, lists: [ref acquire], waits: [release]})
        Swag.require(reused.value == ready.value + 1 and device.waited == 0)
    }
}

// A requested return without an issued producer cannot leave graphics with an unmatched release.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    var overlayRecorders: Array!{OverlayRecorder}
    var outputDraws, screenDraws: OverlayLatePasses
    var overlay = OverlayGraph{graph: ref graph, recorders: ref overlayRecorders, output: ref outputDraws, screen: ref screenDraws}
    discard overlay.importBufferAfter("missing producer", buffer, {}, returnToProducer: true)
    requireError(try graph.execute(gpu, []), message: "returning 'missing producer' needs a producer ticket and a defined state")
    Swag.require(device.batches.isEmpty())
}

struct ReturnBufferOverlay
{
    buffer: BufferHandle
    ready:  SubmitTicket
}

impl IRenderOverlay for ReturnBufferOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let input = graph.importBufferAfter("return from the view", .buffer, .ready, returnToProducer: true)
        let pass = graph.addScreenDraw("read host buffer", me)
        graph.use(pass, input, .StorageRead)
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for ReturnBufferOverlay
{
    mtd impl record(_: *CommandList) {}
}

// A host can use the graphics ticket reported by the normal view submission for its acquire.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    var outgoing = Barrier.ofBuffer(buffer, .AnyRead, .AnyRead)
    outgoing.fromQueue = .Transfer
    var upload: CommandList
    upload.barrier(outgoing)
    let ready = expect gpu.submit({queue: .Transfer, lists: [ref upload]})

    var overlay = ReturnBufferOverlay{buffer, ready}
    let overlays: [1] IRenderOverlay = [ref overlay]
    let settings = RenderSettings{neutralLighting: true, samples: 1}
    let views: [1] RenderView = [{view: renderer.createView(), camera, target, settings, overlays}]
    var reports: [1] ViewSubmission
    expect renderer.renderViews(ref world, views, reports)
    let returned = reports[0].tickets[cast(u32, QueueKind.Graphics)]
    Swag.require(reports[0].status == .Submitted and returned.isValid() and returned == device.batches.back().ticket)
    let transfer = device.submissions.back().barriers.back().barrier
    Swag.require(transfer.buffer.id == buffer.id and transfer.fromQueue == .Graphics and transfer.toQueue == .Transfer)
    var acquire: CommandList
    acquire.barrier(transfer)
    discard expect gpu.submit({queue: .Transfer, lists: [ref acquire], waits: [returned]})
}

struct TextureReadOverlay
{
}

impl IOverlayRecorder for TextureReadOverlay
{
    mtd impl record(_: *CommandList) {}
}

// A screen draw waits on its sampled texture and acquires all its subresources. The
// preceding graphics work can be submitted while the texture upload stays incomplete.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    let texture = expect gpu.createTexture({width: 4, height: 4, levels: 3}, [])
    defer gpu.destroyTexture(texture)
    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)
    var release = Barrier.ofTexture(texture, .CopyDest, .CopyDest)
    release.fromQueue = .Transfer
    release.toQueue   = .Graphics
    var producer: CommandList
    producer.barrier(Barrier.ofTexture(texture, .ShaderRead, .CopyDest))
    producer.barrier(release)
    let lists: [1] *const CommandList = [ref producer]
    let ready = expect gpu.submit({queue: .Transfer, lists: lists})

    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    var overlayRecorders: Array!{OverlayRecorder}
    var outputDraws, screenDraws: OverlayLatePasses
    var overlay = OverlayGraph{graph: ref graph, recorders: ref overlayRecorders, output: ref outputDraws, screen: ref screenDraws}
    let input = overlay.importTextureAfter("host texture", texture, ready, .CopyDest, returnToProducer: true)
    let duplicate = overlay.importTextureAfter("same texture", texture, ready, .CopyDest, returnToProducer: true)
    Swag.require(input.id.id == duplicate.id.id)
    let result = graph.importTarget("result", target)
    let prefix = graph.addPass("independent prefix")
    graph.write(prefix, result)
    var recorder: BarrierPass
    var recorders: Array!{IRenderPass}
    recorders.add(ref recorder)
    var sample: TextureReadOverlay
    let pass = overlay.addScreenDraw("sample host texture", ref sample)
    overlay.sample(pass, duplicate)
    screenDraws.declare(ref graph, result, ref recorders)

    expect graph.execute(gpu, recorders.toSlice())
    Swag.require(device.batches.count == 3 and device.waited == 0)
    Swag.require(device.batches[1].waits.isEmpty())
    let waits = device.batches[2].waits.toSlice()
    Swag.require(waits.count == 1 and waits[0].queue == .Transfer and waits[0].value == ready.value)
    let barriers = graph.barriersBefore({2})
    let acquire = barriers[0]
    Swag.require(acquire.resource == .Texture and acquire.texture.id == texture.id)
    Swag.require(acquire.fromQueue == .Transfer and acquire.toQueue == .Graphics)
    Swag.require(acquire.before == .CopyDest and acquire.after == .CopyDest)
    Swag.require(acquire.level == 0 and acquire.levelCount == 0 and acquire.face == 0 and acquire.faceCount == 0)

    var transitioned = false
    for barrier in barriers[1 until barriers.count] where barrier.texture.id == texture.id
    {
        Swag.require(not barrier.isQueueTransfer() and barrier.before == .CopyDest and barrier.after == .ShaderRead)
        transitioned = true
    }

    Swag.require(transitioned, "the texture did not transition to shader-readable")
    let returned = device.submissions.back().barriers.back().barrier
    Swag.require(returned.resource == .Texture and returned.texture.id == texture.id)
    Swag.require(returned.fromQueue == .Graphics and returned.toQueue == .Transfer)
    Swag.require(returned.before == .CopyDest and returned.after == .CopyDest)
    Swag.require(returned.level == 0 and returned.levelCount == 0 and returned.face == 0 and returned.faceCount == 0)
}

private impl RenderGraph
{
    mtd compileMipBarriers(device: IDevice) fail
    {
        .selectQueues(device.features())
        try .cullPasses()
        try .compile(device)
    }
}

// A producer ticket on one mip does not delay a pass using a sibling mip.
// A whole-texture import cannot overlap an independently scheduled mip.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    let texture = expect gpu.createTexture({width: 4, height: 4, levels: 3}, [])
    defer gpu.destroyTexture(texture)
    let ready = expect gpu.submit({queue: .Transfer, lists: []})
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()
    let independent = graph.importTextureMip("resident mip", texture, 1, .ShaderRead)
    let input = graph.importTextureMip("pending mip", texture, 0, .CopyDest, ready)
    let again = graph.importTextureMip("same resident mip", texture, 1, .ShaderRead)
    Swag.require(input.id != independent.id and again.id == independent.id)
    let prefix = graph.addPass("write resident mip", .Copy)
    graph.use(prefix, independent, .CopyDest)
    let consumer = graph.addPass("write pending mip", .Copy)
    graph.use(consumer, input, .CopyDest)
    expect graph.compileMipBarriers(gpu)
    Swag.require(graph.waits.count == 1 and graph.waits[0].pass == consumer.id - 1 and graph.waits[0].external == ready)
    let before = graph.barriersBefore(prefix)
    Swag.require(before.count == 1 and before[0].level == 1 and before[0].levelCount == 1)
    let acquire = graph.barriersBefore(consumer)[0]
    Swag.require(acquire.fromQueue == .Transfer and acquire.toQueue == .Graphics)
    Swag.require(acquire.level == 0 and acquire.levelCount == 1)
    Swag.require(not gpu.isComplete(ready))

    for wholeFirst in [false, true]
    {
        graph.begin()
        for whole in [wholeFirst, not wholeFirst]
        {
            if whole
            {
                discard graph.importTexture("overlap", texture, .ShaderRead)
            }
            else
            {
                discard graph.importTextureMip("overlap", texture, 0, .ShaderRead)
            }
        }

        requireError(try graph.execute(gpu, []), Errors.BadParameterError,
                     message: "the render graph imports 'overlap' both as a whole texture and by mip")
        Swag.require(graph.tickets.isEmpty() and device.batches.count == 1)
    }
}
