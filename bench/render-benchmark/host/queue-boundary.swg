#global private

using Core, Core.Threading

const ReplayPayload: [16] u8 = [13, 29, 61, 93, 17, 27, 38, 57, 14, 25, 36, 47, 51, 62, 73, 84]

internal impl RenderGraph
{
    mtd recordReplayPart(pass: u64, recorders: [..] const IRenderPass)
    {
        Swag.require(.passes[pass].listCount == 1)
        .recordPart(pass, 0, recorders, .recordingJob)
    }
}

// Vulkan can expose both logical roles on the same physical queue. That case isolates the
// CPU batch boundary from any benefit of concurrent GPU queues.
struct QueueBoundaryProxy
{
    using base: DeviceProxy
    computeRole: bool
    firstStart, firstReturn, submitTicks, calls: u64
    accept:       u64 = Swag.U64.Max
    lastAccepted: SubmitTicket
}

impl IDevice for QueueBoundaryProxy
{
    mtd impl features()->DeviceFeatures
    {
        var features = .device.features()
        features.asyncCompute = .computeRole
        return features
    }

    mtd impl submit(desc: SubmitDesc)->SubmitTicket fail
    {
        if .calls == .accept
        {
            fail Errors.BadParameterError{"the replay rejected the tail submission"}
        }
        let started = Time.monotonicTicks()
        let ticket = try .device.submit(desc)
        let returned = Time.monotonicTicks()
        if .calls == 0
        {
            .firstStart  = started
            .firstReturn = returned
        }
        .submitTicks += returned - started
        .calls += 1
        .lastAccepted = ticket
        return ticket
    }
}

struct PrefixCopy
{
    source, destination: GraphResource
    sourceOffset:        u64
    query:               Gpu.QueryPoolHandle
    queryStart:          u32
    delay:               bool
    recordWrites:        u32
    thread:              u64
}

impl IRenderPass for PrefixCopy
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        .thread = Env.Process.currentThreadId()
        if .delay
        {
            Threading.Thread.sleep(20_ms)
        }

        for index in .recordWrites
        {
            discard graph.writeRecord(commands, index)
        }

        commands.resetQueries(.query, .queryStart, 2)
        commands.writeTimestamp(.query, .queryStart)
        commands.copyBuffer(graph.buffer(.source), .sourceOffset, graph.buffer(.destination), 0, 4)
        commands.writeTimestamp(.query, .queryStart + 1)
    }
}

enum PrefixEnd
{
    Complete
    Cancel
    RecordOverflow
}

struct PrefixTiming
{
    released, firstReady, tailReady, allSubmitted: u64
}

func runPrefixCase(proxy: *QueueBoundaryProxy, native: IDevice, calibrated: Gpu.ITimestampCalibration, graph: *RenderGraph,
                   source, readback: BufferHandle, query: Gpu.QueryPoolHandle, queue: QueueKind, early, ordered, delayed: bool, mode, tick: u32,
                   ending = PrefixEnd.Complete) fail
{
    Swag.require(ending == .Complete or (early and ordered))
    let records = ending == .RecordOverflow ? 1_u32 : 0_u32
    let gpu: IDevice = proxy
    proxy.calls = 0
    proxy.submitTicks = 0
    graph.begin()
    let input = graph.importBuffer("source", source)
    let middle = graph.createBuffer("intermediate", {size: 4, usage: .CopySource | .CopyDest})
    let output = graph.importBuffer("destination", readback, .CopyDest)
    let first  = graph.addPass("prepare copy", .Copy, queue, recordSlots: records)
    graph.use(first, input, .CopySource)
    graph.use(first, middle, .CopyDest)
    let tail = graph.addPass("finish copy", .Copy, recordSlots: records)
    graph.use(tail, middle, .CopySource)
    graph.use(tail, output, .CopyDest)
    let offset = cast(u64, tick % 4) * 4
    var prefix = PrefixCopy{source: input, destination: middle, sourceOffset: offset, query: query, recordWrites: records}
    var suffix = PrefixCopy{source: middle, destination: output, query: query, queryStart: 2, delay: delayed,
                            recordWrites: 2 * records}
    let entries: [2] IRenderPass = [ref prefix, ref suffix]
    let recorders: [..] const IRenderPass = entries
    let caller = Env.Process.currentThreadId()
    Swag.require(try graph.beginExecution(gpu, recorders) == 2)
    var jobs: TaskGraph
    var timing: PrefixTiming
    // A normal join submits through the graph. The early controls submit the same complete
    // lists at the two caller jobs and wait for every accepted ticket before reuse.
    var firstTicket, finalTicket: SubmitTicket
    defer #fail
    {
        if early
        {
            catch native.wait(firstTicket)
            catch native.wait(finalTicket)
            graph.release(gpu)
        }
    }
    let release = jobs.addCaller(func|ref timing|(_) { timing.released = Time.monotonicTicks() })
    let firstRecord = jobs.add(func|graph, recorders, ref timing|(_)
    {
        graph.recordReplayPart(0, recorders)
        timing.firstReady = Time.monotonicTicks()
    })
    let tailRecord = jobs.add(func|graph, recorders, ref timing|(_)
    {
        graph.recordReplayPart(1, recorders)
        timing.tailReady = Time.monotonicTicks()
    })
    var finish: TaskNode
    if early
    {
        finish = jobs.addCaller(func|graph, gpu, ref firstTicket, ref finalTicket, ref timing, queue, records|(_) fail
        {
            if records
            {
                try graph.records.flush(gpu, graph.passes.toSlice())
            }

            let waits: [1] SubmitTicket = [firstTicket]
            finalTicket = try gpu.submit({lists: [ref graph.lists[1]], waits: queue == .Compute ? waits : []})
            timing.allSubmitted = Time.monotonicTicks()
        })
    }
    else
    {
        finish = jobs.addCaller(func|graph, gpu, ref timing, recorders|(_) fail
        {
            try graph.endExecution(gpu, recorders)
            timing.allSubmitted = Time.monotonicTicks()
        })
    }
    jobs.precede(release, firstRecord)
    if not ordered
    {
        jobs.precede(release, tailRecord)
    }
    jobs.precede(firstRecord, finish)
    jobs.precede(tailRecord, finish)
    if early
    {
        let submit = jobs.addCaller(func|graph, gpu, queue, ref firstTicket, ending, records|(job) fail
        {
            if records
            {
                try graph.records.flush(gpu, graph.passes.toSlice())
            }

            firstTicket = try gpu.submit({queue: queue, lists: [ref graph.lists[0]]})
            if ending != .Complete
            {
                graph.tickets.add(firstTicket)
                if ending == .Cancel
                {
                    job.graph().cancel()
                }
            }
        })
        jobs.precede(firstRecord, submit)
        jobs.precede(submit, finish)
        if ordered
        {
            jobs.precede(submit, tailRecord)
        }
    }
    if ending == .RecordOverflow
    {
        requireError(try jobs.run(), Errors.BadParameterError,
                     message: "render graph pass 'finish copy' exceeded its reservation of 1 records for list 1")
    }
    else
    {
        try jobs.run()
    }

    if ending != .Complete
    {
        Swag.require(proxy.calls == 1 and firstTicket.isValid() and firstTicket.queue == queue)
        Swag.require(not finalTicket.isValid() and (suffix.thread != 0) == (ending == .RecordOverflow))
        Swag.require(graph.submissions() == [firstTicket])
        graph.records.finish(graph.submissions())
        try native.wait(firstTicket)
        Swag.require(native.isComplete(firstTicket))
        graph.release(gpu)
        return
    }

    let submitted: [2] SubmitTicket = [firstTicket, finalTicket]
    let tickets: [..] const SubmitTicket = early ? submitted : graph.submissions()
    Swag.require(proxy.calls == tickets.count)
    Swag.require(tickets.count == (early or queue == .Compute ? 2 : 1))
    Swag.require(tickets[0].queue == queue and tickets[tickets.count - 1].queue == .Graphics)
    for ticket in tickets
    {
        try native.wait(ticket)
    }
    try native.invalidateBuffer(readback, 0, 4)
    let mapped = try native.mapBuffer(readback)
    Swag.require(mapped[0 until 4] == ReplayPayload[offset until offset + 4])
    var timestamps: [4] u64
    try native.readTimestamps(query, 0, timestamps)
    let firstGpu = calibrated.calibrateTimestamp(timestamps[0])
    let lastGpu = calibrated.calibrateTimestamp(timestamps[3])
    Swag.require(firstGpu.isValid() and lastGpu.isValid() and timestamps[3] >= timestamps[0])
    let releaseNs = Gpu.monotonicTicksToNanoseconds(timing.released)
    Console.printf("prefix % % % % % % % % % % % % % % %\n", mode, tick, cast(u32, delayed), tickets.count,
                   timing.firstReady - timing.released, timing.tailReady - timing.released,
                   proxy.firstStart - timing.released, proxy.firstReturn - timing.released,
                   timing.allSubmitted - timing.released, cast(s64, firstGpu.monotonicNs) - cast(s64, releaseNs),
                   cast(s64, lastGpu.monotonicNs) - cast(s64, releaseNs), timestamps[3] - timestamps[0],
                   cast(u32, suffix.thread == caller), cast(u32, prefix.thread == caller), proxy.submitTicks)
}

#test
{
    let vulkan = expect openVulkanDevice({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(vulkan)
    let native: IDevice = vulkan
    let calibrated = expect cast(Gpu.ITimestampCalibration, native)
    let features = native.features()
    Swag.require(features.compute and features.calibratedTimestamps)
    Console.printf("prefix clock % workers % independent-compute %\n", Time.monotonicFrequency(), Swag.workerCount(), features.asyncCompute)
    let input = expect native.createBuffer({size: ReplayPayload.count, usage: .CopySource}, ReplayPayload)
    defer native.destroyBuffer(input)
    let output = expect native.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer native.destroyBuffer(output)
    let query = expect native.createQueryPool(4)
    defer native.destroyQueryPool(query)
    const Warmup = 4_u32
    const Samples = 80_u32
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    for index in 6_u32
    {
        let mode = reverse ? 5 - index : index
        let cross = mode == 2 or mode == 3 or mode == 5
        let early = mode == 1 or mode >= 3
        let ordered = mode >= 4
        var proxy = QueueBoundaryProxy{base: {device: native}, computeRole: cross}
        let gpu: IDevice = ref proxy
        var graph: RenderGraph
        defer graph.release(gpu)
        for tick in Warmup + Samples
        {
            expect runPrefixCase(ref proxy, native, calibrated, ref graph, input, output, query, cross ? .Compute : .Graphics,
                                 early, ordered, tick & 1 != 0, mode, tick)
        }
    }
    // A rejected tail leaves its accepted prefix in flight. The error path waits for it,
    // retires the incomplete graph, and lets the next pair submit on the same device.
    var failure = QueueBoundaryProxy{base: {device: native}, computeRole: true, accept: 1}
    let failing: IDevice = ref failure
    var recovered: RenderGraph
    defer recovered.release(failing)
    var rejected = false
    catch runPrefixCase(ref failure, native, calibrated, ref recovered, input, output, query, .Compute,
                        early: true, ordered: true, delayed: false, mode: 5, tick: 0)
    {
        rejected = true
    }
    Swag.require(rejected and failure.calls == 1 and failure.lastAccepted.isValid())
    Swag.require(native.isComplete(failure.lastAccepted))
    failure.accept = Swag.U64.Max
    expect runPrefixCase(ref failure, native, calibrated, ref recovered, input, output, query, .Compute,
                         early: true, ordered: true, delayed: false, mode: 5, tick: 0)

    // Use real ownership boundaries for the interruption checks, or two graphics batches
    // when the compute and graphics roles share a family.
    let distinctFamilies = features.asyncCompute and vulkan.queueFamily(.Compute) != vulkan.queueFamily(.Graphics)
    let recoveryQueue    = distinctFamilies ? QueueKind.Compute : QueueKind.Graphics
    let recoveryMode     = distinctFamilies ? 5_u32 : 4_u32
    failure.computeRole = distinctFamilies
    let priorMismatches = vulkan.stats().stateMismatches
    for ending, index in [PrefixEnd.Cancel, PrefixEnd.RecordOverflow]
    {
        let tick = cast(u32, index) + 1
        expect runPrefixCase(ref failure, native, calibrated, ref recovered, input, output, query, recoveryQueue,
                             early: true, ordered: true, delayed: false, mode: recoveryMode, tick: tick, ending: ending)
        expect native.invalidateBuffer(output, 0, 4)
        let unchanged    = expect native.mapBuffer(output)
        let priorOffset  = index * 4
        Swag.require(unchanged[until 4] == ReplayPayload[priorOffset until priorOffset + 4])
        expect runPrefixCase(ref failure, native, calibrated, ref recovered, input, output, query, recoveryQueue,
                             early: true, ordered: true, delayed: false, mode: recoveryMode, tick: tick)
    }

    let stats = vulkan.stats()
    Swag.require(not stats.validationMessages and stats.stateMismatches == priorMismatches,
                 Format.toString("queue replay validation messages %, state mismatches before interrupted cases % and after %",
                                 stats.validationMessages, priorMismatches, stats.stateMismatches))
}
