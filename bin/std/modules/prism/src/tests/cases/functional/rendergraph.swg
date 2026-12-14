#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A pass that clears the target of its resource and notes that it recorded.
struct LoggedPass
{
    resource: GraphResource
    recorded: bool
}

impl IRenderPass for LoggedPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        .recorded = true
        commands.beginPass(graph.target(.resource), {0, 0, 0, 0})
        commands.endPass()
    }
}

// A transient target of 4 by 4 pixels, `width` wide.
func transient(width: u32 = 4)->TargetDesc => {width: width, height: 4, format: .Rgba16Float, sampled: true}

// Passes run in the order declared, a pass whose output nothing reads is dropped, and a pass that
// reads a target no earlier pass writes fails the frame.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    graph.begin()
    let color   = graph.createTarget("color", transient())
    let unused  = graph.createTarget("unused", transient())
    let output  = graph.importTarget("display", display)
    var draw    = LoggedPass{color}
    var orphan  = LoggedPass{unused}
    var present = LoggedPass{output}
    let first   = graph.addPass("draw")
    graph.write(first, color)
    let second = graph.addPass("orphan")
    graph.write(second, unused)
    let third = graph.addPass("present")
    graph.read(third, color)
    graph.write(third, output)

    let recorders: [3] IRenderPass = [ref draw, ref orphan, ref present]
    expect graph.execute(gpu, recorders)
    Swag.require(draw.recorded and not orphan.recorded and present.recorded)
    Swag.require(graph.isLive(first) and not graph.isLive(second) and graph.isLive(third))
    Swag.require(device.submissions.count == 2 and graph.pooledCount() == 1)
    Swag.require(device.submissions[0].commands[0].target.id == graph.target(color).id)
    Swag.require(device.submissions[1].commands[0].target.id == display.id)

    // Reading before any write fails without running anything.
    graph.begin()
    let early  = graph.createTarget("early", transient())
    let shown  = graph.importTarget("display", display)
    var reader = LoggedPass{shown}
    let pass   = graph.addPass("reader")
    graph.read(pass, early)
    graph.write(pass, shown)
    let alone: [1] IRenderPass = [ref reader]
    var error: Swag.Error
    discard catch graph.execute(gpu, alone) into error
    Swag.require(Errors.message(error.value()) == "the render graph reads 'early' before any pass writes it")
    Swag.require(not reader.recorded)
}

// A pass that notes that it recorded, and records nothing.
struct NotedPass
{
    recorded: bool
}

impl IRenderPass for NotedPass
{
    mtd impl record(_: *const RenderGraph, _: *CommandList, _: GraphItems)
    {
        .recorded = true
    }
}

// An imported texture, such as a shadow atlas, is not a result of the frame: the pass that draws
// it runs only when a live pass reads it, and the graph gives the texture back as imported.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    let atlas           = expect gpu.createTexture({width: 4, height: 4, format: .Depth32Float, mipmaps: false, renderable: true}, [])
    var graph:  RenderGraph
    defer graph.release(gpu)

    for read in [true, false]
    {
        graph.begin()
        let shadow  = graph.importTexture("atlas", atlas)
        let output  = graph.importTarget("display", display)
        var draw    = NotedPass{}
        var present = LoggedPass{output}
        let first   = graph.addPass("shadow")
        graph.write(first, shadow)
        let second = graph.addPass("present")
        if read
        {
            graph.read(second, shadow)
        }

        graph.write(second, output)
        let recorders: [2] IRenderPass = [ref draw, ref present]
        expect graph.execute(gpu, recorders)
        Swag.require(graph.texture(shadow).id == atlas.id)
        Swag.require(draw.recorded == read and present.recorded)
        Swag.require(graph.isLive(first) == read and graph.pooledCount() == 0)
    }
}

// Transient targets come from a pool: a frame like the last creates nothing, targets whose
// lifetimes do not overlap share one, and a target no recent frame used is destroyed.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var graph:  RenderGraph
    defer graph.release(gpu)

    // A chain of four passes through three transient targets of `width`.
    func chain(graph: *RenderGraph, gpu: IDevice, display: TargetHandle, width: u32)
    {
        graph.begin()
        let a                            = graph.createTarget("a", transient(width), true)
        let b                            = graph.createTarget("b", transient(width), true)
        let c                            = graph.createTarget("c", transient(width), true)
        let d                            = graph.importTarget("display", display)
        var passes:    [4] LoggedPass    = [{a}, {b}, {c}, {d}]
        let resources: [4] GraphResource = [a, b, c, d]
        for index in 4
        {
            let pass = graph.addPass("chain")
            if index > 0
            {
                graph.read(pass, resources[index - 1])
            }

            graph.write(pass, resources[index])
        }

        // A later read in a culled pass does not extend the first target's lifetime.
        let unused = graph.addPass("unused read")
        graph.read(unused, a)
        var skipped:   NotedPass
        let recorders: [5] IRenderPass = [ref passes[0], ref passes[1], ref passes[2], ref passes[3], ref skipped]
        expect graph.execute(gpu, recorders)
        Swag.require(not graph.isLive(unused))

        // The first target is free once the second pass has read it, so the third reuses it.
        Swag.require(graph.target(a).id == graph.target(c).id)
        Swag.require(graph.target(a).id != graph.target(b).id)

        // The current frame's descriptor indices survive eviction of older pooled entries.
        let first  = graph.colorDescriptor(a, 0)
        let second = graph.colorDescriptor(b, 0)
        Swag.require(first.isValid() and second.isValid() and first.index != second.index)
        Swag.require(graph.colorDescriptor(c, 0).index == first.index)
    }

    chain(ref graph, gpu, display, 4)
    Swag.require(graph.pooledCount() == 2 and device.targetsCreated == 3)
    chain(ref graph, gpu, display, 4)
    Swag.require(graph.pooledCount() == 2 and device.targetsCreated == 3)

    // A new size gets new targets; the old ones go once frames have stopped using them.
    for 3
    {
        chain(ref graph, gpu, display, 8)
    }

    Swag.require(device.targetsCreated == 5 and graph.pooledCount() == 2)
    graph.release(gpu)
    Swag.require(device.liveCount() == 1)
}
