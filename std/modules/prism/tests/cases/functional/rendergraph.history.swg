#global private

using Core, Core.Math

// A pass that records nothing, or draws into its target when it has one.
struct HistoryPass
{
    output: GraphResource
}

impl IRenderPass for HistoryPass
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

// One frame of a temporal resolve: a compute pass reads the previous image of the history and
// writes the current one, and the output samples the current one into the display. Returns the
// textures of the current and previous images, and the barriers before the resolve.
func temporalFrame(graph: *RenderGraph, gpu: IDevice, display: TargetHandle, desc: TextureDesc, valid: bool, reproject = false, queue = QueueKind.Graphics)->struct {current: TextureHandle, previous: TextureHandle, barriers: Array!{Barrier}}
{
    graph.begin()
    let shown   = graph.importTarget("display", display)
    let history = reproject ? graph.createReprojectedHistory("temporal", desc) : graph.createHistory("temporal", desc)
    Swag.require(graph.isHistoryValid(history.previous) == valid)
    let resolve = graph.addPass("resolve", .Compute, queue)
    graph.read(resolve, history.previous)
    graph.write(resolve, history.current)
    let output = graph.addPass("output")
    graph.read(output, history.current)
    graph.write(output, shown)

    var compute = HistoryPass{}
    var draw    = HistoryPass{shown}
    let recorders: [2] IRenderPass = [ref compute, ref draw]
    expect graph.execute(gpu, recorders)
    Swag.require(graph.isLive(resolve) and graph.textureDescriptor(history.previous).isValid())
    Swag.require(graph.storageDescriptor(history.current, 0).kind == .StorageTexture)

    var result: #returntype
    result.current  = graph.texture(history.current)
    result.previous = graph.texture(history.previous)
    result.barriers.add(graph.barriersBefore(resolve))
    return result
}

// Reprojection reads the original image until the new render size has produced a replacement.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    let small = TextureDesc{width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true}
    var large = small
    large.width  = 8
    large.height = 8

    let first  = temporalFrame(ref graph, gpu, display, small, false, reproject: true)
    let larger = temporalFrame(ref graph, gpu, display, large, true, reproject: true)
    Swag.require(larger.previous == first.current and device.texture(larger.previous.id).width == 4)
    Swag.require(device.texture(larger.current.id).width == 8)

    let smaller = temporalFrame(ref graph, gpu, display, small, true, reproject: true)
    Swag.require(smaller.previous == larger.current and smaller.current == first.current)
    graph.resetHistories()
    discard temporalFrame(ref graph, gpu, display, small, false, reproject: true)
}

// The visibility samples and receiver names stay paired at their old size.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var graph: RenderGraph
    defer graph.release(gpu)
    let pipeline = expect gpu.createComputePipeline(TransparentVisibilityPass.filterDesc())
    defer gpu.destroyPipeline(pipeline)
    var previousSignal, previousPlacements: TextureHandle
    for width, frame in [3_u32, 6, 3, 5]
    {
        graph.begin()
        if frame == 3
        {
            graph.resetHistories()
        }

        let height = width - 1
        let samples = graph.createTexture("visibility samples", {width: width * 2, height: height, format: .Rgba32Float, storage: true})
        let raw     = graph.addPass("trace", .Compute)
        graph.write(raw, samples)
        var filter = TransparentVisibilityPass{output: samples, constants: {size: [width, height]}}
        var dispatch: ScreenDispatch
        let output = filter.filter(ref graph, pipeline, {reach: 0.3}, true, frame != 0, ref dispatch)
        var trace: HistoryPass
        let recorders: [2] IRenderPass = [ref trace, ref dispatch]
        expect graph.execute(gpu, recorders)

        var oldSignal, oldPlacements, placements: TextureHandle
        for binding in dispatch.bindings[0 until dispatch.bindingCount]
        {
            switch binding.word * 4
            {
            case #offsetof(Shading.TransparentFilterPush.previous):
                oldSignal = graph.texture(binding.resource)
            case #offsetof(Shading.TransparentFilterPush.previousPlacements):
                oldPlacements = graph.texture(binding.resource)
            case #offsetof(Shading.TransparentFilterPush.placements):
                placements = graph.texture(binding.resource)
            }
        }

        if frame == 1 or frame == 2
        {
            Swag.require(oldSignal == previousSignal and oldPlacements == previousPlacements)
            Swag.require(device.texture(oldSignal.id).width != width)
            Swag.require(device.texture(oldPlacements.id).width == device.texture(oldSignal.id).width)
        }
        else
        {
            Swag.require(not oldSignal.isValid() and not oldPlacements.isValid())
        }

        previousSignal     = graph.texture(output)
        previousPlacements = placements
        Swag.require(previousSignal.isValid() and previousPlacements.isValid())
    }
}

// Returns the barrier of `barriers` on `texture`.
func historyBarrier(barriers: [..] const Barrier, texture: TextureHandle)->Barrier
{
    for barrier in barriers where barrier.texture.id == texture.id
    {
        return barrier
    }

    Swag.require(false, "no barrier names the texture")
    return {}
}

// The two textures of a history swap every frame: what one frame writes, the next reads as its
// previous image. The previous image is invalid on the first frame, after a reset and after a
// resize, and its content is discarded only then; the current image is always discarded. The
// textures survive between frames, and go once no frame declares the history.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)
    let desc = TextureDesc{width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true}

    let first = temporalFrame(ref graph, gpu, display, desc, false)
    Swag.require(first.current.id != first.previous.id)
    let write = historyBarrier(first.barriers.toSlice(), first.current)
    Swag.require(write.discardContent and write.after == .ShaderWrite)

    let second = temporalFrame(ref graph, gpu, display, desc, true)
    Swag.require(second.previous.id == first.current.id and second.current.id == first.previous.id)
    let read = historyBarrier(second.barriers.toSlice(), second.previous)
    Swag.require(not read.discardContent and
                 read.before == .ShaderRead and
                 read.after == .ShaderRead and
                 read.afterStages == .Compute)
    Swag.require(historyBarrier(second.barriers.toSlice(), second.current).discardContent)

    let third = temporalFrame(ref graph, gpu, display, desc, true)
    Swag.require(third.previous.id == second.current.id)
    Swag.require(graph.historyCount() == 1 and graph.pooledCount() == 0)

    // A cut of the camera forgets what the history holds.
    graph.resetHistories()
    let cut = temporalFrame(ref graph, gpu, display, desc, false)
    Swag.require(historyBarrier(cut.barriers.toSlice(), cut.previous).discardContent)

    // A resize replaces both textures; the old ones go once no frame in flight reads them.
    let textures = device.liveCount()
    var resized  = desc
    resized.width = 8
    let larger = temporalFrame(ref graph, gpu, display, resized, false)
    Swag.require(larger.current.id != cut.current.id and larger.current.id != cut.previous.id)
    Swag.require(device.liveCount() == textures, "the completed size should retire during the resize")
    for _ in 3
    {
        discard temporalFrame(ref graph, gpu, display, resized, true)
    }

    Swag.require(device.liveCount() == textures)

    // A history no frame declares is destroyed with its textures.
    for _ in 3
    {
        graph.begin()
        let shown  = graph.importTarget("display", display)
        let output = graph.addPass("output")
        graph.write(output, shown)
        var draw = HistoryPass{shown}
        let recorders: [1] IRenderPass = [ref draw]
        expect graph.execute(gpu, recorders)
    }

    Swag.require(graph.historyCount() == 0 and device.liveCount() == textures - 2)
    Swag.require(device.liveEntries(.Texture) == 0 and device.liveEntries(.StorageTexture) == 0)
}

// A resize can submit several more frames without completing the queues that used the old
// size. Keep its images through that gap, then release them without waiting for newer work.
#test
{
    var device = RecordingDevice{holdQueues: true}
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    defer device.completeAll()

    let small = TextureDesc{width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true}
    var large = small
    large.width = 8
    discard temporalFrame(ref graph, gpu, display, small, false, queue: .Compute)
    var previous: Array!{SubmitTicket}
    previous.add(graph.submissions())
    Swag.require(previous.count >= 2)
    let before = device.liveCount()

    discard temporalFrame(ref graph, gpu, display, large, false)
    for _ in 4
    {
        discard temporalFrame(ref graph, gpu, display, large, true)
    }

    Swag.require(device.liveCount() == before + 2, "submitted work still needs both old textures")
    expect gpu.wait(previous[0])
    discard temporalFrame(ref graph, gpu, display, large, true)
    Swag.require(device.liveCount() == before + 2, "the other queue still uses the old size")

    for ticket in previous.toSlice()[1 until previous.count]
    {
        expect gpu.wait(ticket)
    }

    let waits = device.waited
    discard temporalFrame(ref graph, gpu, display, large, true)
    Swag.require(device.liveCount() == before and device.waited == waits)
    Swag.require(not gpu.isComplete(graph.submissions()[0]))
}

// A frame that only reads the previous image cannot carry it forward.
// The storage survives for reuse, but the next writer starts from scratch.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    let desc  = TextureDesc{width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true}
    let first = temporalFrame(ref graph, gpu, display, desc, false)

    graph.begin()
    let shown   = graph.importTarget("display", display)
    let history = graph.createHistory("temporal", desc)
    let pass    = graph.addPass("display previous")
    graph.read(pass, history.previous)
    graph.write(pass, shown)
    var draw = HistoryPass{shown}
    let recorders: [1] IRenderPass = [ref draw]
    expect graph.execute(gpu, recorders)

    let resumed = temporalFrame(ref graph, gpu, display, desc, false)
    Swag.require(resumed.previous.id == first.current.id)
    Swag.require(historyBarrier(resumed.barriers.toSlice(), resumed.previous).discardContent)
    discard temporalFrame(ref graph, gpu, display, desc, true)

    // The current image is undefined until the first write, even on a warm history.
    graph.begin()
    let next   = graph.createHistory("temporal", desc)
    let output = graph.importTarget("display", display)
    let early  = graph.addPass("early")
    graph.read(early, next.current)
    graph.write(early, output)
    requireError(try graph.execute(gpu, recorders), message: "render graph pass 'early' reads 'temporal' before any pass writes it")
}
