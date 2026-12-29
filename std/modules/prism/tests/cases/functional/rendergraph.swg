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

    // The first invalid read still fails when a later pass writes its input.
    graph.begin()
    let early   = graph.createTarget("early", transient())
    let missing = graph.createTarget("missing", transient())
    let shown   = graph.importTarget("display", display)
    var reader  = LoggedPass{shown}
    let pass    = graph.addPass("reader")
    graph.read(pass, early)
    graph.write(pass, shown)
    let writer = graph.addPass("writer")
    graph.write(writer, early)
    let later = graph.addPass("later reader")
    graph.read(later, missing)
    graph.write(later, shown)
    let before = device.batches.count
    let invalid: [3] IRenderPass = [ref reader, ref reader, ref reader]
    requireError(try graph.execute(gpu, invalid), Errors.BadParameterError, message: "render graph pass 'reader' reads 'early' before any pass writes it")
    Swag.require(not reader.recorded and device.batches.count == before)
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

private enum ReplacementCase
{
    Complete
    Partial
    SamePassRead
    Observed
    ObservedAfter
    UnusedRead
    ExportedHistory
}

private struct ReplacementPass
{
    output: GraphResource
    scenario: ReplacementCase
}

impl IRenderPass for ReplacementPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let output = graph.target(.output)
        switch .scenario
        {
        case .Partial:      commands.beginRegionPass(output, {1, 1, 2, 2}, {0, 1, 0, 1})
        case .SamePassRead: commands.resumePass(output)
        default:           commands.beginPass(output, {0, 1, 0, 1})
        }

        commands.endPass()
    }
}

// A full replacement kills the old producer chain only when no live use still needs it.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4, sampled: true})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)

    for scenario in [ReplacementCase.Complete, .Partial, .SamePassRead, .Observed, .ObservedAfter, .UnusedRead, .ExportedHistory]
    {
        graph.begin()
        let output = graph.importTarget("display", display)
        let input  = graph.createTarget("input to the old version", transient())
        let history = graph.createHistory("history", {width: 4, height: 4, format: .Rgba8, storage: true, mipmaps: false})
        let first = graph.addPass("prepare old version")
        graph.write(first, input)
        let old = graph.addPass("write old version")
        graph.read(old, input)
        graph.write(old, output)
        if scenario == .ExportedHistory
        {
            graph.write(old, history.current)
        }

        let observe = graph.addPass("observe earlier output", scenario == .Observed ? .Barriers : .Graphics)
        if scenario == .Observed or scenario == .UnusedRead
        {
            graph.read(observe, output)
        }

        let last = graph.addPass("show replacement")
        graph.use(last, output, .ColorTarget, replaces: scenario != .Partial)
        if scenario == .SamePassRead
        {
            graph.read(last, output)
        }

        let inspect = graph.addPass("observe replacement", scenario == .ObservedAfter ? .Barriers : .Graphics)
        if scenario == .ObservedAfter
        {
            graph.read(inspect, output)
        }

        var source = LoggedPass{input}
        var previous = LoggedPass{output}
        var diagnostic: NotedPass
        var replacement = ReplacementPass{output, scenario}
        var finalDiagnostic: NotedPass
        let recorders: [5] IRenderPass = [ref source, ref previous, ref diagnostic, ref replacement, ref finalDiagnostic]
        expect graph.execute(gpu, recorders)
        let retainsOld = scenario == .Partial or
                         scenario == .SamePassRead or
                         scenario == .Observed or
                         scenario == .ExportedHistory
        Swag.require(graph.isLive(first) == retainsOld and graph.isLive(old) == retainsOld)
        Swag.require(source.recorded == retainsOld and previous.recorded == retainsOld)
        Swag.require(graph.target(input).isValid() == retainsOld)
        Swag.require(diagnostic.recorded == (scenario == .Observed))
        Swag.require(finalDiagnostic.recorded == (scenario == .ObservedAfter))
        Swag.require(graph.isLive(last))
    }
}

private struct ReplaceTwoOutputs
{
    outputs: [2] GraphResource
}

impl IRenderPass for ReplaceTwoOutputs
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.resumePass(graph.target(.outputs[0]))
        commands.endPass()
        for output in .outputs
        {
            commands.beginPass(graph.target(output), {0, 1, 0, 1})
            commands.endPass()
        }
    }
}

// A read in a pass that replaces two outputs keeps only the producer of the output it reads.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let firstTarget = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(firstTarget)
    let secondTarget = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(secondTarget)
    var graph: RenderGraph
    defer graph.release(gpu)

    for readFirst in [true, false]
    {
        graph.begin()
        let outputs = [graph.importTarget("retained input", firstTarget),
                       graph.importTarget("overwritten input", secondTarget)]
        let previous = [graph.createTarget("first producer input", transient()),
                        graph.createTarget("second producer input", transient())]
        let keptInput = graph.addPass("prepare first output")
        graph.write(keptInput, previous[0])
        let removedInput = graph.addPass("prepare second output")
        graph.write(removedInput, previous[1])
        let kept = graph.addPass("write first output")
        graph.read(kept, previous[0])
        graph.write(kept, outputs[0])
        let removed = graph.addPass("write second output")
        graph.read(removed, previous[1])
        graph.write(removed, outputs[1])

        let replace = graph.addPass("replace both outputs")
        if readFirst
        {
            graph.read(replace, outputs[0])
        }

        for output in outputs
        {
            graph.use(replace, output, .ColorTarget, replaces: true)
        }

        if not readFirst
        {
            graph.read(replace, outputs[0])
        }

        var keptSource = LoggedPass{previous[0]}
        var removedSource = LoggedPass{previous[1]}
        var keptDraw = LoggedPass{outputs[0]}
        var removedDraw = LoggedPass{outputs[1]}
        var replacement = ReplaceTwoOutputs{outputs}
        let recorders: [5] IRenderPass = [ref keptSource, ref removedSource, ref keptDraw, ref removedDraw, ref replacement]
        let before = device.submissions.count
        expect graph.execute(gpu, recorders)
        Swag.require(graph.isLive(keptInput) and graph.isLive(kept) and graph.isLive(replace))
        Swag.require(not graph.isLive(removedInput) and not graph.isLive(removed))
        Swag.require(keptSource.recorded and keptDraw.recorded and not removedSource.recorded and not removedDraw.recorded)
        Swag.require(graph.target(previous[0]).isValid() and not graph.target(previous[1]).isValid())
        Swag.require(device.submissions.count == before + 3)
    }
}

// Writes independent records from each list of a split pass.
struct RecordWriterPass
{
    count: u32
}

impl IRenderPass for RecordWriterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        for index in .count
        {
            discard graph.writeRecord(commands, items.first * 10 + index)
        }
    }
}

// A large pass without records reserves none, and split writers can use a fifth slot.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let desc = BufferDesc{size: 16, usage: .Storage}
    let buffer = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.itemsPerList = 1
    graph.balancing = false
    func declare(graph: *RenderGraph, buffer: BufferHandle, desc: BufferDesc)->GraphPass
    {
        graph.begin()

        let intermediate = graph.createBuffer("intermediate", desc)
        let initialized = graph.createBuffer("initialized", desc)
        let output = graph.importBuffer("output", buffer)
        let first = graph.addPass("many lists without records", .Compute)
        graph.write(first, intermediate)
        graph.splitPass(first, 1024)
        let unused = graph.addPass("unused reservation", .Compute, recordSlots: 2)
        graph.read(unused, intermediate)
        graph.write(unused, initialized)
        let last = graph.addPass("split writer", .Compute, recordSlots: 6)
        graph.read(last, initialized)
        graph.write(last, output)
        graph.splitPass(last, 4)
        return first
    }

    discard declare(ref graph, buffer, desc)
    var idle = RecordWriterPass{}
    var writer = RecordWriterPass{5}
    let recorders: [3] IRenderPass = [ref idle, ref idle, ref writer]
    device.featureSet.maxBindlessBuffers = 26
    requireError(try graph.execute(gpu, recorders), Errors.BadParameterError,
                 message: "render graph pass 'split writer' brings the record reservation to 26 slots, above the limit of 25")
    Swag.require(graph.records.buffers.isEmpty() and device.batches.isEmpty() and device.flushes == 0)

    device.featureSet.maxBindlessBuffers = 27
    let first = declare(ref graph, buffer, desc)
    expect graph.execute(gpu, recorders)
    Swag.require(graph.passes[first.id - 1].listCount == 1024)
    Swag.require(graph.records.buffers.count == 1)
    let records = ref graph.records.buffers[0]
    let slotBytes = GraphRecords.RecordBytes
    Swag.require(records.entries.count == 26 and records.bytes.count == 26 * slotBytes)
    for list in 4
    {
        for index in 5
        {
            let at = (2 + 6 * list + index) * slotBytes
            let record = cast(*const u32, records.bytes.buffer + at)
            Swag.require(deref record == list * 10 + index)
        }
    }

    Swag.require(device.flushes == 1 and device.lastFlush.offset == 2 * slotBytes)
    Swag.require(device.lastFlush.size == 23 * slotBytes)
}

// An undeclared or excess write rejects the frame before flushing or submitting any commands.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    var prepareWriter = RecordWriterPass{1}
    var writer        = RecordWriterPass{2}
    let recorders: [2] IRenderPass = [ref prepareWriter, ref writer]
    for slots in [0_u32, 1, 2]
    {
        graph.begin()
        let output  = graph.importBuffer("output", buffer)
        let prepare = graph.addPass("prepare", .Compute, recordSlots: 1)
        graph.write(prepare, output)
        let pass = graph.addPass("writer", .Compute, recordSlots: slots)
        graph.write(pass, output)
        if slots < 2
        {
            let message = Format.toString("render graph pass 'writer' exceeded its reservation of % records for list 1", slots)
            requireError(try graph.execute(gpu, recorders), Errors.BadParameterError, message: message.toString())
            Swag.require(device.flushes == 0 and device.batches.isEmpty() and graph.records.current == 0)
        }
        else
        {
            expect graph.execute(gpu, recorders)
            Swag.require(device.flushes == 1 and device.batches.count == 1)
        }
    }
}

// A later submission failure must keep the upload records read by an accepted batch alive.
#test
{
    var device = RecordingDevice{holdQueues: true, submissionQuota: 1}
    let gpu: IDevice = ref device
    let desc = BufferDesc{size: 16, usage: .Storage}
    let input = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(input)
    let buffer = expect gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(buffer)
    var graph: RenderGraph
    defer graph.release(gpu)
    graph.begin()

    let intermediate = graph.importBuffer("intermediate", input)
    let output = graph.importBuffer("output", buffer)
    let produce = graph.addPass("prepare", .Compute, .Compute, recordSlots: 1)
    graph.write(produce, intermediate)
    let consume = graph.addPass("consume", .Compute, recordSlots: 1)
    graph.read(consume, intermediate)
    graph.write(consume, output)
    var pass = RecordWriterPass{1}
    let recorders: [2] IRenderPass = [ref pass, ref pass]

    requireError(try graph.execute(gpu, recorders), Swag.SystemError)
    Swag.require(graph.submissions().count == 1 and graph.records.current == 0)
    let partial = graph.submissions()[0]
    Swag.require(partial.queue == .Compute and not gpu.isComplete(partial))
    Swag.require(graph.records.buffers.count == 1 and graph.records.buffers[0].tickets.count == 1)
    Swag.require(graph.records.buffers[0].tickets[0].value == partial.value)
    expect graph.records.begin(gpu, graph.passes.toSlice(), 2)
    Swag.require(graph.records.current == 2)
    graph.records.finish([])
    expect gpu.wait(partial)
    expect graph.records.begin(gpu, graph.passes.toSlice(), 2)
    Swag.require(graph.records.current == 1)
    graph.records.finish([])
}

// A failed graphics submission leaves the accepted compute prefix holding the transient
// buffer and history texture. The next frame can record with fresh storage before it retires.
#test
{
    var device = RecordingDevice{holdQueues: true, submissionQuota: 1, lenient: true}
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    defer device.completeAll()

    var issued: SubmitTicket
    var failedHistory: TextureHandle
    for attempt in 2
    {
        graph.begin()
        let shown = graph.importTarget("display", display)
        let scratch = graph.createBuffer("scratch", {size: 16, usage: .Storage})
        let history = graph.createHistory("temporal", {width: 4, height: 4, format: .Rgba16Float, mipmaps: false, storage: true})
        Swag.require(not graph.isHistoryValid(history.previous))
        let build = graph.addPass("build", .Compute, .Compute)
        graph.write(build, scratch)
        graph.write(build, history.current)
        let draw = graph.addPass("draw")
        graph.read(draw, scratch)
        graph.read(draw, history.current)
        graph.write(draw, shown)

        var empty = RecordWriterPass{}
        var present = LoggedPass{shown}
        let recorders: [2] IRenderPass = [ref empty, ref present]
        if attempt == 0
        {
            requireError(try graph.execute(gpu, recorders), Swag.SystemError)
            Swag.require(graph.submissions().count == 1)
            issued = graph.submissions()[0]
            failedHistory = graph.texture(history.current)
            Swag.require(issued.queue == .Compute)
            device.submissionQuota = Swag.U64.Max
        }
        else
        {
            expect graph.execute(gpu, recorders)
            Swag.require(graph.texture(history.current) != failedHistory, "retry reused a history from the partial frame")
            Swag.require(device.violations.isEmpty(), "retry used the state of a pass the device rejected")
            Swag.require(not gpu.isComplete(issued) and device.waited == 0)
        }
    }
}

internal impl RenderGraph
{
    // Records a known batch boundary for the early-submission control.
    mtd recordPrefixControl(pass: u64, recorders: [..] const IRenderPass)
    {
        Swag.require(.passes[pass].listCount == 1)
        .recordPart(pass, 0, recorders, .recordingJob)
    }
}

// Exercise an early caller submission while the tail still has a recording job. Keep its
// accepted ticket through tail overflow and explicit cancellation, and retry without a wait.
#test
{
    for cancel in [false, true]
    {
        var device = RecordingDevice{holdQueues: true}
        let gpu: IDevice = ref device
        let desc = BufferDesc{size: 16, usage: .Storage}
        let middle = expect gpu.createBuffer(desc, [])
        defer gpu.destroyBuffer(middle)
        let result = expect gpu.createBuffer(desc, [])
        defer gpu.destroyBuffer(result)

        var graph: RenderGraph
        defer graph.release(gpu)
        defer device.completeAll()
        graph.begin()
        let input = graph.importBuffer("prefix output", middle)
        let output = graph.importBuffer("frame output", result)
        let prefix = graph.addPass("prefix", .Compute, .Compute, recordSlots: 2)
        graph.write(prefix, input)
        let tail = graph.addPass("tail", .Compute, recordSlots: 1)
        graph.read(tail, input)
        graph.write(tail, output)
        var writer = RecordWriterPass{2}
        let recorders: [2] IRenderPass = [ref writer, ref writer]
        let passes: [..] const IRenderPass = recorders
        Swag.require(expect graph.beginExecution(gpu, passes) == 2)

        var jobs: Threading.TaskGraph
        let current = ref graph
        let submitPrefix = jobs.addCaller(func|current, passes, gpu, cancel|(job) fail
        {
            current.recordPrefixControl(0, passes)
            try current.records.flush(gpu, current.passes.toSlice())
            let ticket = try gpu.submit({queue: .Compute, lists: [ref current.lists[0]]})
            current.tickets.add(ticket)
            if cancel
            {
                job.graph().cancel()
            }
        })
        var tailRecorded = false
        let recordTail = jobs.add(func|current, passes, ref tailRecorded|(_)
        {
            current.recordPrefixControl(1, passes)
            tailRecorded = true
        })
        let submitTail = jobs.addCaller(func|current, gpu|(_) fail
        {
            try current.records.flush(gpu, current.passes.toSlice())
            let ticket = try gpu.submit({lists: [ref current.lists[1]], waits: current.submissions()})
            current.tickets.add(ticket)
        })
        let cleanup = jobs.addCaller(func|current, gpu|(job)
        {
            Swag.require(job.isCancelled())
            current.records.finish(current.submissions())
            current.releaseFrameStorage(gpu)
        })
        jobs.precede(submitPrefix, recordTail)
        jobs.precede(recordTail, submitTail)
        jobs.precede(submitTail, cleanup)
        jobs.keepOnCancel(cleanup)
        if cancel
        {
            expect jobs.run()
        }
        else
        {
            requireError(try jobs.run(), Errors.BadParameterError,
                         message: "render graph pass 'tail' exceeded its reservation of 1 records for list 1")
        }

        Swag.require(tailRecorded != cancel)
        Swag.require(device.batches.count == 1 and device.flushes == 1)
        Swag.require(graph.submissions().count == 1 and graph.records.current == 0)
        let ticket = graph.submissions()[0]
        let original = graph.records.buffers[0].buffer
        Swag.require(ticket.queue == .Compute and not gpu.isComplete(ticket))
        Swag.require(graph.records.buffers[0].tickets.toSlice() == [ticket])

        expect graph.records.begin(gpu, graph.passes.toSlice(), 2)
        Swag.require(graph.records.current == 2 and device.waited == 0)
        discard graph.records.write(0, 0x42_u32)
        graph.records.finish([])
        let retained = expect gpu.mapBuffer(original)
        Swag.require(deref cast(*const u32, retained.buffer + GraphRecords.RecordBytes) == 1)

        device.completeAll()
        expect graph.records.begin(gpu, graph.passes.toSlice(), 2)
        Swag.require(graph.records.current == 1 and graph.records.buffers[0].buffer == original)
        graph.records.finish([])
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
    for _ in 3
    {
        chain(ref graph, gpu, display, 8)
    }

    Swag.require(device.targetsCreated == 5 and graph.pooledCount() == 2)
    graph.release(gpu)
    Swag.require(device.liveCount() == 1)
}
