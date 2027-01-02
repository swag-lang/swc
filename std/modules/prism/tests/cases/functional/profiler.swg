#global private

using Core, Core.Math

// Nanoseconds in a millisecond, to move a test clock.
const Millisecond = 1_000_000_u64

// A pass that clears the target of its resource.
struct ClearingPass
{
    resource: GraphResource
}

impl IRenderPass for ClearingPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.resource), {0, 0, 0, 0})
        commands.endPass()
    }
}

// Declares and runs one frame of a draw pass, an orphan pass and a present pass on `graph`,
// measured by `profiler` in frame slot `slot`.
func runFrame(gpu: IDevice, graph: *RenderGraph, profiler: *FrameProfiler, display: TargetHandle, slot: u32,
              submissionSerial = 0_u64, frameRequest = 0_u64, originRevision = 0_u64,
              extraTickets: [..] const SubmitTicket = [])
{
    profiler.beginFrame(gpu, slot)
    graph.profiler = profiler
    graph.begin()
    let color   = graph.createTarget("color", {width: 4, height: 4, format: .Rgba16Float, sampled: true})
    let unused  = graph.createTarget("unused", {width: 4, height: 4, format: .Rgba16Float, sampled: true})
    let output  = graph.importTarget("display", display)
    var draw    = ClearingPass{color}
    var orphan  = ClearingPass{unused}
    var present = ClearingPass{output}
    graph.write(graph.addPass("draw"), color)
    graph.write(graph.addPass("orphan"), unused)
    let last = graph.addPass("present")
    graph.read(last, color)
    graph.write(last, output)

    let recorders: [3] IRenderPass = [ref draw, ref orphan, ref present]
    expect graph.execute(gpu, recorders)
    var tickets: Array!{SubmitTicket}
    tickets.add(graph.submissions())
    tickets.add(extraTickets)
    profiler.endFrame(gpu, tickets.toSlice(), submissionSerial, frameRequest: frameRequest, originRevision: originRevision)
}

// Returns a scene of one triangle facing the camera.
func triangleScene()->Scene
{
    var result:    #returntype
    var primitive: Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)

    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Material{})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Renders `scene` `frames` times with `renderer` into a new target of `device`.
func renderFrames(device: *RecordingDevice, renderer: *Renderer, scene: *const Scene, frames: u32)
{
    let gpu: IDevice = device
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    for _ in frames
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }
}

// Parallel work occupies a shared interval on the CPU path, with idle time between groups.
#test
{
    var now:    u64
    var device: RecordingDevice
    device.featureSet.timestamps = false
    let gpu: IDevice = ref device
    var observed: Array!{u64}
    var profiler     = FrameProfiler.create(func|ref now|()->u64 => now)
    defer profiler.release(gpu)
    profiler.setFrameObserver(func|ref observed|(stats: *const FrameStats)
    {
        observed.add(stats.frameIndex)
    })

    let first = profiler.beginJob("first")
    now = 2 * Millisecond
    let second = profiler.beginJob("second")
    now = 4 * Millisecond
    profiler.endJob(first)
    let waiting = profiler.beginWait("wait")
    now = 6 * Millisecond
    profiler.endJob(second)
    profiler.endJob(waiting)
    now = 8 * Millisecond
    let last = profiler.beginJob("last")
    now = 9 * Millisecond
    profiler.endJob(last)
    let graphics = expect gpu.submit({queue: .Graphics, lists: []})
    let compute = expect gpu.submit({queue: .Compute, lists: []})
    let latestGraphics = expect gpu.submit({queue: .Graphics, lists: []})
    profiler.beginFrame(gpu, 0)
    profiler.endFrame(gpu, [latestGraphics, compute, graphics], submissionSerial: 9, simulationTick: {value: 0, known: true})

    let stats = profiler.frameStats()
    Swag.require(stats.submissionSerial == 9 and stats.simulationTick.known and stats.simulationTick.value == 0)
    Swag.require(stats.tickets[cast(u32, QueueKind.Graphics)] == latestGraphics)
    Swag.require(stats.tickets[cast(u32, QueueKind.Compute)] == compute)
    Swag.require(not stats.tickets[cast(u32, QueueKind.Transfer)].isValid())
    Swag.require(stats.jobsMs == 9 and stats.waitMs == 2 and stats.cpuMs == 9)
    Swag.require(stats.criticalPathMs == 7)
    Swag.require(observed.count == 1 and observed[0] == 0)
    profiler.setFrameObserver(null)
    profiler.beginFrame(gpu, 0)
    profiler.endFrame(gpu, [])
    Swag.require(observed.count == 1)
    Swag.require(not profiler.frameStats().simulationTick.known and not profiler.frameStats().tickets[0].isValid())
}

// Converting individual nanosecond intervals to milliseconds before summing can
// round their total below the critical path, even when no CPU work overlaps.
#test
{
    var now:    u64
    var device: RecordingDevice
    device.featureSet.timestamps = false
    let gpu: IDevice = ref device
    var profiler     = FrameProfiler.create(func|ref now|()->u64 => now)
    defer profiler.release(gpu)

    let first = profiler.beginJob("first")
    now = 1
    profiler.endJob(first)
    let second = profiler.beginJob("second")
    now = 5
    profiler.endJob(second)
    profiler.beginFrame(gpu, 0)
    profiler.endFrame(gpu, [])

    let stats = profiler.frameStats()
    Swag.require(stats.jobsMs == 0.000005 and stats.jobsMs == stats.criticalPathMs)
}

// Jobs measured with a controlled clock report their times, their parents, the critical path
// through the longest child without the waits, and summaries of the recent frames.
#test
{
    var now:    u64
    var device: RecordingDevice
    device.featureSet.timestamps = false
    let gpu: IDevice = ref device

    var profiler = FrameProfiler.create(func|ref now|()->u64 => now)
    defer profiler.release(gpu)
    Swag.require(not profiler.hasFrameStats())

    // Frame 0: extract, then record two passes, then submit.
    let extract = profiler.beginJob("extract")
    now = 2 * Millisecond
    profiler.endJob(extract)
    let record = profiler.beginJob("record")
    let depth  = profiler.beginJob("depth", record)
    now = 3 * Millisecond
    profiler.endJob(depth)
    let forward = profiler.beginJob("forward", record)
    now = 6 * Millisecond
    profiler.endJob(forward)
    profiler.endJob(record)
    let submit = profiler.beginJob("submit")
    now = 7 * Millisecond
    profiler.endJob(submit)
    let readback = profiler.beginWait("readback")
    now = 8 * Millisecond
    profiler.endJob(readback)
    profiler.beginFrame(gpu, 0)
    profiler.endFrame(gpu, [])

    // A device without timestamps publishes the frame at once.
    Swag.require(profiler.hasFrameStats())
    let first = profiler.frameStats()
    Swag.require(first.frameIndex == 0 and first.frameMs == 0 and not first.gpuTimed)
    Swag.require(not FrameMeasure.of(ref profiler).valid, "CPU work cannot lower dynamic resolution")
    Swag.require(first.jobs.count == 6 and first.passes.count == 0 and first.droppedJobs == 0)
    Swag.require(first.jobs[2].name == "depth" and first.jobs[2].parent == 2 and first.jobs[2].startMs == 2)
    Swag.require(first.jobs[3].name == "forward" and first.jobs[3].cpuMs == 3 and first.jobs[3].endMs == 6)
    Swag.require(first.jobsMs == 7 and first.waitMs == 1 and first.cpuMs == 8 and first.criticalPathMs == 7)
    Swag.require(first.jobs[5].waits and not first.jobs[4].waits)
    Swag.require(first.jobMs("record") == 4 and first.jobMs("missing") == 0)
    for job in first.jobs
    {
        Swag.require(job.critical == (job.name != "depth" and job.name != "readback"))
        Swag.require(job.thread == Env.Process.currentThreadId())
    }

    // Frame 1 starts where frame 0 ended.
    let again = profiler.beginJob("extract")
    now = 9 * Millisecond
    profiler.endJob(again)
    profiler.beginFrame(gpu, 1)
    now = 10 * Millisecond
    profiler.endFrame(gpu, [])
    let second = profiler.frameStats()
    Swag.require(second.frameIndex == 1 and second.frameMs == 2 and second.jobs[0].startMs == 0)
    Swag.require(second.recentFrame.samples == 1 and second.recentFrame.median == 2)
    let recent = second.jobs[0].recent
    Swag.require(recent.samples == 2 and recent.minimum == 1 and recent.maximum == 2)
    Swag.require(recent.median == 1.5 and recent.mean == 1.5 and recent.p95 == 2)

    // Off, marks name nothing and frames are not published.
    profiler.setEnabled(false)
    Swag.require(not profiler.beginJob("ignored").isValid())
    profiler.beginFrame(gpu, 0)
    now = 11 * Millisecond
    profiler.endFrame(gpu, [])
    Swag.require(profiler.frameStats().frameIndex == 1)

    // Jobs past the capacity of a frame are counted, not recorded.
    profiler.setEnabled(true)
    for _ in FrameProfiler.MaxJobs + 3
    {
        profiler.endJob(profiler.beginJob("many"))
    }

    profiler.beginFrame(gpu, 1)
    now = 13 * Millisecond
    profiler.endFrame(gpu, [])
    let crowded = profiler.frameStats()
    Swag.require(crowded.frameIndex == 3 and crowded.frameMs == 2)
    Swag.require(crowded.jobs.count == FrameProfiler.MaxJobs and crowded.droppedJobs == 3)
}

struct CalibratedDevice
{
    using base: DeviceProxy
    sample:     CalibratedTimestamp
}

impl IDevice for CalibratedDevice
{
}

impl ITimestampCalibration for CalibratedDevice
{
    mtd impl calibrateTimestamp(_: u64)->CalibratedTimestamp => .sample
}

// A wide calibration window can overlap the frame even when its endpoints exceed u64.
#test
{
    var recording: RecordingDevice
    var device = CalibratedDevice{base: {device: ref recording}}
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var profiler = FrameProfiler.create()
    defer profiler.release(gpu)
    var graph: RenderGraph
    defer graph.release(gpu)

    device.sample = {monotonicNs: 1, maxDeviationNs: Swag.U64.Max}
    runFrame(gpu, ref graph, ref profiler, display, 0)
    let wide = profiler.frameStats()
    Swag.require(wide.gpuTimed and wide.gpuStart.isValid(), "the wide sample overlaps the frame")
    Swag.require(wide.gpuStart.monotonicNs == 1 and wide.gpuStart.maxDeviationNs == Swag.U64.Max)

    device.sample = {monotonicNs: Swag.U64.Max, maxDeviationNs: 1}
    runFrame(gpu, ref graph, ref profiler, display, 0)
    let future = profiler.frameStats()
    Swag.require(future.gpuTimed and not future.gpuStart.isValid(), "the future sample lies outside the frame")
}

// The render graph times every live pass between two timestamps around its barriers, and the
// frame reports each pass and their sum within the GPU time.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var profiler        = FrameProfiler.create()
    defer profiler.release(gpu)
    var graph: RenderGraph
    defer graph.release(gpu)

    runFrame(gpu, ref graph, ref profiler, display, 0)
    Swag.require(device.submissions.count == 2)
    for submission, index in device.submissions
    {
        // Reset both queries, start before the barriers, end after everything.
        let queries = submission.queries
        Swag.require(queries.count == 3)
        Swag.require(queries[0].command.kind == .ResetQueries and
                     queries[0].command.first == index * 2 and
                     queries[0].command.count == 2)
        Swag.require(queries[1].command.kind == .WriteTimestamp and queries[1].command.first == index * 2)
        Swag.require(queries[1].before == 0 and queries[1].barriers == 0)
        Swag.require(queries[2].command.kind == .WriteTimestamp and queries[2].command.first == index * 2 + 1)
        Swag.require(queries[2].before == submission.commands.count and queries[2].barriers == submission.barriers.count)
    }

    // The recording device completes every submission: the frame is published at its end.
    let stats = profiler.frameStats()
    Swag.require(stats.gpuTimed and stats.passes.count == 2)
    let measure = FrameMeasure.of(ref profiler)
    Swag.require(measure.valid and measure.frameMs == cast(f32, stats.gpuMs))
    Swag.require(stats.passes[0].name == "draw" and stats.passes[1].name == "present")
    var sum: f64 = 0
    for pass, index in stats.passes
    {
        let queries = device.submissions[index].queries
        let elapsed = queries[2].time - queries[1].time
        Swag.require(pass.queue == .Graphics and
                     pass.gpuMs == cast(f64, elapsed) / 1_000_000.0 and
                     pass.gpuMs > 0)
        sum += pass.gpuMs
    }

    let span = device.submissions[1].queries[2].time - device.submissions[0].queries[1].time
    Swag.require(stats.passesMs == sum and stats.passesMs <= stats.gpuMs)
    Swag.require(stats.gpuMs == cast(f64, span) / 1_000_000.0)
    Swag.require(stats.passes[1].endMs == stats.gpuMs and stats.passes[0].startMs == 0)
    Swag.require(Math.abs(stats.criticalPathMs - (stats.jobsMs + stats.gpuMs)) < 1e-9)

    // The graph marks its phases, and the recording of each live pass as a job of the recording.
    let compile = stats.jobs[0]
    Swag.require(compile.name == "compile graph" and not compile.parent)
    let phases = ["select graph queues", "prune graph passes", "find transient lifetimes",
                  "bind graph and build barriers", "lay out command lists"]
    var previousEnd = compile.startMs
    for name, index in phases
    {
        let phase = stats.jobs[index + 1]
        Swag.require(phase.name == name and phase.parent == 1)
        Swag.require(phase.startMs >= previousEnd and phase.endMs <= compile.endMs)
        previousEnd = phase.endMs
    }

    let recording = phases.count + 1
    let record    = stats.jobs[recording]
    Swag.require(record.name == "record" and not record.parent)
    Swag.require(stats.jobs[recording + 1].parent == recording + 1 and
                 stats.jobs[recording + 2].parent == recording + 1)
    let submit = recording + 3
    Swag.require(stats.jobs[submit].name == "submit" and not stats.jobs[submit].parent)
    Swag.require(stats.jobs[submit + 1].name == "flush graph records" and stats.jobs[submit + 1].parent == submit + 1)
    Swag.require(stats.jobs[submit + 2].name == "submit graph queues" and stats.jobs[submit + 2].parent == submit + 1)
    gpu.destroyTarget(display)
}

// An untimed pass and a measured zero-duration pass have different query results.
#test
{
    var stats: FrameStats
    stats.passes.add(PassTiming{name: "fast", gpuMs: 0})
    stats.passes.add(PassTiming{name: "draw", gpuMs: 0.25})
    stats.passes.add(PassTiming{name: "draw", gpuMs: 0.5})

    let missing = stats.timedPassMs("copy")
    let zero    = stats.timedPassMs("fast")
    let total   = stats.timedPassMs("draw")
    Swag.require(not missing.valid and stats.passMs("copy") == 0)
    Swag.require(zero.valid and zero.milliseconds == 0)
    Swag.require(total.valid and total.milliseconds == 0.75 and stats.passMs("draw") == 0.75)
}

// Trace events use the calibrated GPU origin and fall back to submission when no sample exists.
#test
{
    var stats = FrameStats{submissionSerial: 43, frameRequest: 19, originRevision: 7, startNs: 1_000_000, submitNs: 2_000_000,
                           gpuTimed: true, gpuStart: {monotonicNs: 3_000_000, maxDeviationNs: 50}, simulationTick: {known: true}}
    stats.tickets[cast(u32, QueueKind.Graphics)] = {queue: .Graphics, value: 32}
    stats.tickets[cast(u32, QueueKind.Transfer)] = {queue: .Transfer, value: 51}
    stats.passes.add(PassTiming{name: "aligned", startMs: 0.125, gpuMs: 0.25})
    var trace: FrameTrace
    trace.add(ref stats)

    stats.frameIndex       = 1
    stats.submissionSerial = 0
    stats.frameRequest     = 0
    stats.originRevision   = 0
    stats.simulationTick   = {value: 99}
    Swag.init(ref stats.tickets, 1)
    stats.submitNs         = 4_000_000
    stats.gpuStart         = {}
    stats.passes[0].name   = "estimated"
    trace.add(ref stats)

    stats.frameIndex = 2
    stats.submitNs   = 5_000_000
    stats.gpuTimed   = false
    stats.passes.clear()
    trace.add(ref stats)

    let json = trace.toJson()
    Swag.require(Utf8.contains(json, #raw """"frame_index":0,"gpu_timed":true,"gpu_calibrated":true"""))
    Swag.require(Utf8.contains(json, #raw """"frame_index":1,"gpu_timed":true,"gpu_calibrated":false"""))
    Swag.require(Utf8.contains(json, #raw """"frame_index":2,"gpu_timed":false,"gpu_calibrated":false"""))
    Swag.require(Utf8.contains(json, #raw """"name":"aligned","cat":"gpu","ph":"X","pid":2,"tid":1,"ts":2125.000"""))
    Swag.require(Utf8.contains(json, #raw """"name":"estimated","cat":"gpu","ph":"X","pid":2,"tid":1,"ts":3125.000"""))
    Swag.require(Utf8.contains(json, #raw """"submission_serial":43"""))
    Swag.require(not Utf8.contains(json, #raw """"submission_serial":0"""))
    Swag.require(Utf8.contains(json, #raw """"frame_request":19,"simulation_tick":0,"origin_revision":7,"graphics_ticket":32,"transfer_ticket":51"""))
    Swag.require(not Utf8.contains(json, #raw """"frame_request":0"""))
    Swag.require(not Utf8.contains(json, #raw """"origin_revision":0"""))
    Swag.require(not Utf8.contains(json, #raw """"simulation_tick":99"""))
    Swag.require(not Utf8.contains(json, #raw """"compute_ticket":"""))
    Swag.require(not Utf8.contains(json, #raw """"graphics_ticket":0"""))
}

// Results come back only once the GPU completed the frame, without the profiler waiting for it,
// and frames are published in order.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    let display      = expect gpu.createTarget({width: 4, height: 4})
    var profiler     = FrameProfiler.create()
    defer profiler.release(gpu)
    var graph: RenderGraph
    defer graph.release(gpu)

    runFrame(gpu, ref graph, ref profiler, display, 0, submissionSerial: 101)
    runFrame(gpu, ref graph, ref profiler, display, 1, submissionSerial: 102)
    Swag.require(not profiler.hasFrameStats() and device.waited == 0)

    device.completeAll()
    runFrame(gpu, ref graph, ref profiler, display, 0, submissionSerial: 103)
    Swag.require(profiler.frameStats().frameIndex == 1 and profiler.frameStats().gpuTimed)
    Swag.require(profiler.frameStats().submissionSerial == 102)
    Swag.require(profiler.frameStats().recentGpu.samples == 2 and device.waited == 0)

    // A frame slot the GPU has not finished in time loses its GPU results, not the frame.
    runFrame(gpu, ref graph, ref profiler, display, 0)
    Swag.require(profiler.frameStats().frameIndex == 2 and not profiler.frameStats().gpuTimed)
    Swag.require(profiler.frameStats().submissionSerial == 103)
    Swag.require(profiler.frameStats().jobs.count > 0 and device.waited == 0)
    gpu.destroyTarget(display)
}

// The renderer measures its own jobs and times every pass of its frame.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let scene    = triangleScene()
    renderFrames(ref device, ref renderer, ref scene, 2)

    let stats = renderer.frameStats()
    Swag.require(stats.frameIndex == 1 and stats.gpuTimed and stats.frameMs > 0)
    for name in ["depth prepass", "forward", "output"]
    {
        Swag.require(stats.passMs(name) > 0)
    }

    for name in ["Build frame task graph", "Prepare camera and lighting", "Prepare frame environment",
                 "Request visible assets", "cull", "sort", "lights", "frame wait", "declare passes",
                 "compile graph", "record", "submit"]
    {
        var found = false
        for job in stats.jobs where job.name == name and not job.parent
        {
            found = true
        }

        Swag.require(found)
    }

    // Every pass list of the last frame starts and ends with a timestamp.
    for index in device.submissions.count - stats.passes.count until device.submissions.count
    {
        Swag.require(device.submissions[index].queries.count == 3)
    }

    var sum: f64 = 0
    for pass in stats.passes
    {
        sum += pass.gpuMs
    }

    Swag.require(stats.passesMs == sum and sum <= stats.gpuMs)
}

// Scene upload reports its expensive preparation phases under the caller's upload job.
#test
{
    var device: RecordingDevice
    device.featureSet.timestamps = false
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene = triangleScene()
    let profiler = renderer.profiler()
    let uploading = profiler.beginJob("upload")
    expect renderer.uploadScene(ref scene, profileParent: uploading)
    profiler.endJob(uploading)
    profiler.beginFrame(gpu, 0)
    profiler.endFrame(gpu, [])

    let stats = profiler.frameStats()
    var parent = 0_u32
    for job, index in stats.jobs where job.name == "upload"
    {
        parent = cast(u32, index + 1)
    }

    Swag.require(parent != 0)
    var phases = 0_u32
    for job in stats.jobs where job.name == "prepare scene geometry" or
                                job.name == "prepare scene bindings" or
                                job.name == "start scene streaming"
    {
        Swag.require(job.parent == parent)
        phases += 1
    }

    Swag.require(phases == 3 and stats.droppedJobs == 0)
}

// A device without timestamps renders untimed frames and records no query.
#test
{
    var device: RecordingDevice
    device.featureSet.timestamps = false
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let scene    = triangleScene()
    renderFrames(ref device, ref renderer, ref scene, 1)

    let stats = renderer.frameStats()
    Swag.require(renderer.profiler().hasFrameStats() and not stats.gpuTimed)
    Swag.require(stats.passes.isEmpty() and
                 stats.jobs.count > 0 and
                 stats.criticalPathMs > 0 and
                 stats.criticalPathMs <= stats.jobsMs)
    for submission in device.submissions
    {
        Swag.require(submission.queries.isEmpty())
    }
}

// Submission dispatch is sampled before any inline recording and contributes no CPU work.
#test
{
    var device: RecordingDevice
    device.featureSet.timestamps = false
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let views: [1] RenderView = [{view: renderer.createView(), target: target,
                                 settings: {mode: .Neutral, samples: 1}}]
    var world: RenderWorld
    var reports: [1] ViewSubmission
    var graph: Threading.TaskGraph
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    let caller = Env.Process.currentThreadId()
    var trace: FrameTrace
    for mode in 3
    {
        graph.reset()
        graph.setRunnableTiming(mode != 0)
        let owner = mode == 2 ? ref executor : null
        discard expect renderer.scheduleViews(ref graph, ref world, views, reports, executor: owner)
        expect graph.run()
        let stats = unwrap renderer.frameStats(views[0].view)
        Swag.require(stats.submissionSerial == reports[0].serial and stats.droppedJobs == 0)
        var dispatch, submit: JobTiming
        var count: u32
        for job in stats.jobs where not job.parent
        {
            switch job.name
            {
            case "submit caller dispatch", "submit executor dispatch":
                dispatch = job
                count += 1
            case "submit": submit = job
            }
        }

        Swag.require(submit.name == "submit" and not submit.readyNs)
        Swag.require(count == (mode ? 1 : 0))
        if count
        {
            let startNs = stats.startNs + cast(u64, dispatch.startMs * 1_000_000 + 0.5)
            Swag.require(dispatch.readyNs != 0 and dispatch.readyNs <= startNs)
            Swag.require(dispatch.cpuMs == 0 and dispatch.endMs == dispatch.startMs and dispatch.startMs <= submit.startMs)
            Swag.require(dispatch.thread == submit.thread and not dispatch.waits)
            Swag.require(dispatch.name == (mode == 2 ? "submit executor dispatch" : "submit caller dispatch"))
            Swag.require(Swag.jit() or (dispatch.thread == caller) == (mode == 1))
        }
        trace.add(stats)
    }

    let json = trace.toJson()
    Swag.require(json.contains("submit caller dispatch") and json.contains("submit executor dispatch") and json.contains("\"ready_us\":"))
}

// A trace of several frames is a JSON document with one event per frame, job and pass, and names
// escaped.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let display         = expect gpu.createTarget({width: 4, height: 4})
    var profiler        = FrameProfiler.create()
    defer profiler.release(gpu)
    var graph: RenderGraph
    defer graph.release(gpu)

    var trace:  FrameTrace
    var events: u64 = 6     // Names of the two processes and of the four tracks.
    for _ in 2
    {
        let ready = Time.monotonicTicks()
        profiler.endJob(profiler.beginScheduledJob("odd \"name\"\\\n", {}, ready))
        runFrame(gpu, ref graph, ref profiler, display, 0)
        let stats = profiler.frameStats()
        Swag.require(stats.jobs[0].readyNs == Gpu.monotonicTicksToNanoseconds(ready))
        Swag.require(stats.jobs[1].readyNs == 0)
        trace.add(stats)
        events += 1 + stats.jobs.count + stats.passes.count
    }

    Swag.require(trace.frameCount() == 2)
    let json  = trace.toJson()
    Swag.require(json.contains("\"ready_us\":"))
    var reader: Serialization.Read.Json
    let nodes = expect reader.indexValues(json.toSlice(), 100_000)
    let text  = json.toString()
    var list  = Swag.U64.Max
    for node, index in nodes where node.keyEnd and text[node.keyStart until node.keyEnd] == "\"traceEvents\""
    {
        list = index
    }

    var count:   u64
    var escaped: u64
    for node in nodes where node.parent == list
    {
        count += 1
    }

    for node in nodes where node.kind == .String and text[node.start until node.end] == "\"odd \\\"name\\\"\\\\\\u000a\""
    {
        escaped += 1
    }

    Swag.require(list != Swag.U64.Max and count == events and escaped == 2)
    gpu.destroyTarget(display)
}

// The built-in capture shows named work on its original threads and drops cross-thread envelopes.
#test
{
    var stats: FrameStats
    stats.jobs.add(JobTiming{name: "record", thread: 1, cpuMs: 1.0})
    stats.jobs.add(JobTiming{name: "submit", thread: 2, cpuMs: 0.5, parent: 1})
    var trace: FrameTrace
    trace.addTimelineFrame(ref stats)
    let streaming = StreamingSpan{"Plan texture residency", 3, 10_000, 20_000}
    trace.addStreamingSpan(ref streaming)
    var decode = StreamingSpan{"Verify cooked texture", 3, 20_000, 30_000, String.from("Brick \"wall\""), 4096, .Texture}
    decode.phases.add({"Check texture chunks", {21_000, 27_000}, 2})
    decode.phases.add({"Wait for loader lock", {27_000, 29_000}})
    trace.addStreamingSpan(ref decode)
    let mesh = StreamingSpan{"Decode streamed asset", 3, 30_000, 31_000, String.from("Balcony"), 256, .Mesh}
    trace.addStreamingSpan(ref mesh)
    let read = StreamingSpan{"Read streamed asset", 3, 20_000, 22_000, {}, 512}
    trace.addStreamingSpan(ref read)
    let wait = StreamingSpan{"Wait for streaming requests", 3, 30_000, 130_000}
    trace.addWaitSpan(ref wait)
    trace.addOpeningMark(.Presented, 90_000)
    trace.addNamedOpeningMark("Graphics device ready", 80_000)
    let startup = StreamingSpan{"Create graphics device and queues", 2, 67_000, 80_000}
    trace.addStartupSpan(ref startup)
    var names: HashTable!{u64, String}
    discard names.add(5, String.from("Prism Stream"))
    discard names.add(4, String.from("prism audio"))
    discard names.add(2, String.from("Prism Device"))
    discard names.add(3, String.from("Prism Stream"))
    discard names.add(6, String{})
    let json = trace.toTimelineJson(ref names)
    Swag.require(json.contains("\"name\":\"Submit GPU commands\""))
    Swag.require(json.contains("\"job_name\":\"submit\""))
    Swag.require(json.contains("\"ph\":\"M\",\"pid\":1,\"tid\":2,\"args\":{\"name\":\"Prism Device\"}"))
    for tid, rank in [4, 2, 3, 5, 6]
    {
        let expected = Format.toString("\"name\":\"thread_sort_index\",\"ph\":\"M\",\"pid\":1,\"tid\":%,\"args\":{\"sort_index\":%}", tid, rank)
        Swag.require(json.contains(expected.toString()))
    }

    Swag.require(json.contains("\"name\":\"Plan texture residency\",\"cat\":\"streaming\",\"ph\":\"X\",\"pid\":1,\"tid\":3"))
    Swag.require(json.contains("\"asset\":\"Brick \\\"wall\\\"\",\"read_bytes\":4096,\"asset_type\":\"Texture\""))
    Swag.require(json.contains("Verify cooked texture · Texture: Brick"))
    Swag.require(json.contains("Decode streamed asset · Mesh: Balcony"))
    Swag.require(json.contains("\"name\":\"Read streamed asset\"") and json.contains("\"args\":{\"read_bytes\":512}"))
    Swag.require(json.contains("Check texture chunks · Texture: Brick"))
    Swag.require(json.contains("Wait for loader lock · Texture: Brick"))
    Swag.require(json.contains("\"hash_us\":"))
    Swag.require(json.contains("\"name\":\"Wait for streaming requests\",\"cat\":\"wait\""))
    Swag.require(json.contains("\"name\":\"First frame presented\",\"cat\":\"opening\",\"ph\":\"I\""))
    Swag.require(json.contains("\"name\":\"Graphics device ready\",\"cat\":\"opening\",\"ph\":\"I\""))
    Swag.require(json.contains("\"name\":\"Create graphics device and queues\",\"cat\":\"startup\",\"ph\":\"X\",\"pid\":1,\"tid\":2"))
    Swag.require(not json.contains("\"name\":\"Record GPU commands\""))
}

// Captures the device queue separately from the caller wait and from the publication itself.
#test
{
    if Swag.jit()
    {
        return
    }

    var snapshot: ProfileSnapshot
    snapshot.durationMs = 60_000
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var executor: Swag.Executor
    executor.start("Prism Device")
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.profileCapture = ref snapshot
    renderer.deviceThread   = ref executor

    discard expect renderer.advanceStreaming(ref renderer.frameProfiler, false)
    Swag.require(snapshot.streaming.isEmpty())

    snapshot.collecting.store(snapshotNow())
    discard expect renderer.advanceStreaming(ref renderer.frameProfiler, false)
    Swag.require(snapshot.streaming.count == 4)
    let queued  = ref snapshot.streaming[0]
    let publish = ref snapshot.streaming[1]
    let step    = ref snapshot.streaming[2]
    let waiting = ref snapshot.streaming[3]
    Swag.require(queued.name == "Queue streaming step" and queued.end <= step.start)
    Swag.require(step.name == "Advance frame streaming" and step.start <= publish.start)
    Swag.require(publish.name == "Publish streamed assets" and publish.end <= step.end)
    Swag.require(waiting.name == "Wait for streaming step" and waiting.end >= step.end)
    let caller = Env.Process.currentThreadId()
    Swag.require(waiting.thread == caller and step.thread != caller)
    Swag.require(queued.thread == step.thread and publish.thread == step.thread)

    // A service poll can finish on the device thread without any assets to publish.
    discard expect renderer.serviceStreaming()
    Swag.require(snapshot.streaming.count == 7)
    Swag.require(snapshot.streaming[4].name == "Queue streaming step")
    Swag.require(snapshot.streaming[5].name == "Service pending streaming")
    Swag.require(snapshot.streaming[6].name == "Wait for streaming step")

    // A renderer without a device executor publishes on the caller and has no wait to report.
    renderer.deviceThread = null
    discard expect renderer.advanceStreaming(ref renderer.frameProfiler, false)
    Swag.require(snapshot.streaming.count == 9)
    Swag.require(snapshot.streaming[7].name == "Publish streamed assets" and snapshot.streaming[7].thread == caller)
    Swag.require(snapshot.streaming[8].name == "Advance frame streaming" and snapshot.streaming[8].thread == caller)
}

// With overlapping frames, a job belongs to the frame open when it begins: the preparation of the
// next frame, begun before the frame ends, counts in it whether it has ended or not, and the next
// frame counts only the jobs begun after. Frames that together begin more jobs than a frame keeps
// reuse the records of the frames before, each frame keeping all of its own.
#test
{
    var now:    u64
    var device: RecordingDevice
    device.featureSet.timestamps = false
    let gpu: IDevice = ref device
    var profiler     = FrameProfiler.create(func|ref now|()->u64 => now)
    defer profiler.release(gpu)

    for frame in 5
    {
        // The frame records most of the jobs a frame keeps, then the next frame begins to prepare.
        for _ in FrameProfiler.MaxJobs - 2
        {
            profiler.endJob(profiler.beginJob("record"))
        }

        let next = profiler.beginJob("next")
        now += Millisecond
        profiler.beginFrame(gpu, 0)
        profiler.endFrame(gpu, [])
        profiler.endJob(next)

        let stats = profiler.frameStats()
        Swag.require(stats.jobs.count == FrameProfiler.MaxJobs - 1 and stats.droppedJobs == 0)
        Swag.require(stats.jobs[stats.jobs.count - 1].name == "next" and stats.jobMs("next") == 1)
        Swag.require(stats.jobs[0].name == "record" and stats.frameIndex == cast(u64, frame))
    }
}

// A timed submission may finish while the next frame records CPU work. Publish its
// measurements before the CPU-only frame can become the latest observation.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var observed: Array!{struct {serial: u64, request: u64, origin: u64, timed: bool, graphics: SubmitTicket, tick: SimulationTick}}
    var profiler = FrameProfiler.create()
    defer profiler.release(gpu)
    var graph: RenderGraph
    defer graph.release(gpu)
    profiler.setFrameObserver(func|ref observed|(stats: *const FrameStats)
    {
        observed.add({stats.submissionSerial, stats.frameRequest, stats.originRevision, stats.gpuTimed,
                      stats.tickets[cast(u32, QueueKind.Graphics)], stats.simulationTick})
    })

    device.holdQueues = true
    runFrame(gpu, ref graph, ref profiler, display, 0, submissionSerial: 17, frameRequest: 72, originRevision: 41)
    Swag.require(not profiler.hasFrameStats() and observed.isEmpty())
    let issued = graph.submissions()[0]

    profiler.beginFrame(gpu, 1)
    Swag.require(observed.isEmpty())
    device.completeAll()
    profiler.endFrame(gpu, [], submissionSerial: 18, simulationTick: {known: true, value: 34}, frameRequest: 73, originRevision: 42)
    Swag.require(observed.count == 2, "the CPU-only sample displaced a completed GPU sample")
    Swag.require(observed[0].serial == 17 and observed[0].request == 72 and observed[0].timed)
    Swag.require(observed[0].graphics == issued and observed[0].origin == 41)
    Swag.require(observed[1].serial == 18 and observed[1].request == 73 and not observed[1].timed)
    Swag.require(observed[1].tick.known and observed[1].tick.value == 34 and observed[1].origin == 42)
    let stats = profiler.frameStats()
    Swag.require(stats.submissionSerial == 18 and stats.frameRequest == 73 and stats.recentGpu.samples == 1)
    Swag.require(stats.originRevision == 42)
}

// A full ring replaces its oldest measures, and says from which time it still has every one.
#test
{
    var ring: CaptureRing!{u64}
    ring.budget = 4096
    for index in 100_u64
    {
        ring.add(index, 16, index + 1)
    }

    Swag.require(ring.count == 100 and ring.overwritten == 0 and ring.completeFrom == 0)

    for index in 100_u64 until 10_000
    {
        ring.add(index, 16, index + 1)
    }

    Swag.require(ring.count + ring.overwritten == 10_000)
    Swag.require(ring.count * 16 == ring.bytes and ring.bytes <= ring.budget + 1024)
    Swag.require(ring[0] == ring.overwritten and ring[ring.count - 1] == 9_999)
    Swag.require(ring.completeFrom == ring.overwritten)

    var expected = ring.overwritten
    for value in ring
    {
        Swag.require(deref value == expected)
        expected += 1
    }

    Swag.require(expected == 10_000)

    // A measure larger than the whole budget is still kept.
    ring.budget = 0
    ring.add(1, 1_000_000, 10_001)
    Swag.require(ring[ring.count - 1] == 1)
}

// Frames recorded after the capture filled its memory stay, in place of the first ones.
#test
{
    var snapshot: ProfileSnapshot
    snapshot.shareMemory(1024 * 1024)
    snapshot.startNs = snapshotNow()
    snapshot.collecting.store(snapshot.startNs)
    for request in 1_u64 to 20_000
    {
        snapshot.recordPublication(request, Time.monotonicTicks())
    }

    let held = ref snapshot.publications
    Swag.require(held.overwritten != 0 and held.count + held.overwritten == 20_000)
    Swag.require(held[held.count - 1].request == 20_000 and held[0].request == held.overwritten + 1)
    Swag.require(held.completeFrom >= snapshot.startNs and held.completeFrom <= held[0].time)

    var trace = FrameTrace{origin: 1_000}
    trace.addIncompletePart(2_000, 5_000, 7, 9)
    let json = trace.toJson()
    Swag.require(json.contains("\"cat\":\"capture\",\"ph\":\"X\",\"pid\":3,\"tid\":5,\"ts\":1.000,\"dur\":3.000"))
    Swag.require(json.contains("\"replaced_frame_timings\":7,\"replaced_streaming_spans\":9"))
}

// A view capture keeps both timings when two slots retire in one poll, independent of host rows.
#test
{
    var snapshot: ProfileSnapshot
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let display = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var profiler = FrameProfiler.create()
    defer profiler.release(gpu)
    var graphs: [2] RenderGraph
    defer
    {
        for ref graph in graphs
        {
            graph.release(gpu)
        }
    }

    snapshot.observeFrames(ref profiler)
    device.holdQueues = true
    runFrame(gpu, ref graphs[0], ref profiler, display, 0, submissionSerial: 16, frameRequest: 71)
    snapshot.startNs = snapshotNow()
    snapshot.durationMs = 60_000
    snapshot.collecting.store(snapshot.startNs)
    device.completeAll()
    profiler.collect(gpu)
    Swag.require(profiler.frameStats().frameRequest == 71 and snapshot.timings.isEmpty())

    runFrame(gpu, ref graphs[0], ref profiler, display, 0, submissionSerial: 17, frameRequest: 72, originRevision: 41)
    runFrame(gpu, ref graphs[1], ref profiler, display, 1, submissionSerial: 18, frameRequest: 74, originRevision: 42)
    let first  = graphs[0].submissions()[0]
    let second = graphs[1].submissions()[0]
    Swag.require(first != second and snapshot.timings.isEmpty())

    device.completeAll()
    profiler.collect(gpu)
    profiler.collect(gpu)
    snapshot.addFrame(74, Time.monotonicTicks(), {}, {})
    Swag.require(snapshot.read().frames == 1 and snapshot.frameRows.count == 1)
    Swag.require(snapshot.timings.count == 2, "a completed frame disappeared from the capture")
    let earlier  = ref snapshot.timings[0]
    let later    = ref snapshot.timings[1]
    let graphics = cast(u32, QueueKind.Graphics)
    Swag.require(earlier.gpuTimed and earlier.submissionSerial == 17 and earlier.frameRequest == 72)
    Swag.require(earlier.originRevision == 41 and earlier.tickets[graphics] == first)
    Swag.require(later.gpuTimed and later.submissionSerial == 18 and later.frameRequest == 74)
    Swag.require(later.originRevision == 42 and later.tickets[graphics] == second)
    Swag.require(profiler.frameStats().frameRequest == 74 and profiler.frameStats().recentGpu.samples == 3)

    var trace: FrameTrace
    trace.addTimelineFrame(earlier)
    trace.addTimelineFrame(later)
    let json = trace.toJson()
    Swag.require(json.contains("\"submission_serial\":17,\"frame_request\":72,\"origin_revision\":41"))
    Swag.require(json.contains("\"submission_serial\":18,\"frame_request\":74,\"origin_revision\":42"))
}

// A failed startup writes one range for the pending request and subsequent rejections.
#test
{
    var view: View
    let owner = ref view
    view.ready.init()
    defer view.ready.release()
    view.wake.init()
    defer view.wake.release()
    defer
    {
        discard view.snapshot.stop()
        view.snapshot.wait()
    }

    let before = view.request({}, 1, 1, {})
    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("profile armed", func|owner|()->bool => owner.profileStatus().phase == .Recording)
    let pending = view.request({}, 1, 1, {})
    view.failStartup(String.from("device failed to open"), Swag.SystemError{"startup rejected"})
    discard view.request({}, 1, 1, {})
    let last = view.request({}, 1, 1, {})
    discard view.snapshot.stop()
    view.snapshot.wait()

    let status = view.profileStatus()
    Swag.require(status.phase == .Complete and status.frames == 0, status.error)
    let metadata = expect File.readAllText(Path.combine(status.directory, "capture.json"))
    let timeline = expect File.readAllText(status.timeline)
    let replaced = Format.toString("{\"frame_request\":%,\"replacement_request\":%}", before, pending)
    let rejected = Format.toString("{\"frame_request\":%,\"last_frame_request\":%}", pending, last)
    Swag.require(Utf8.contains(metadata, "\"startup_failed_requests\":3"))
    Swag.require(Utf8.contains(timeline, replaced.toString()) and Utf8.contains(timeline, rejected.toString()))
    Swag.require(Utf8.contains(timeline, "\"cat\":\"request_startup_failed\"") and not Utf8.contains(timeline, "\"cat\":\"frame\""))

    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("next profile armed", func|owner|()->bool => owner.profileStatus().phase == .Recording)
    let later = view.request({}, 1, 1, {})
    discard view.snapshot.stop()
    view.snapshot.wait()
    let next = view.profileStatus()
    Swag.require(next.phase == .Complete and next.frames == 0, next.error)
    let nextTimeline = expect File.readAllText(next.timeline)
    let rejection    = Format.toString("{\"frame_request\":%,\"last_frame_request\":%}", later, later)
    Swag.require(Utf8.contains(nextTimeline, rejection.toString()) and not Utf8.contains(nextTimeline, rejected.toString()))
}

struct ProfilePollingDevice
{
    using base: DeviceProxy
    lost:       SubmitTicket
}

impl IDevice for ProfilePollingDevice {}

impl Gpu.ISubmissionTicketPolling for ProfilePollingDevice
{
    mtd impl pollSubmissionTicket(ticket: SubmitTicket)->bool fail
    {
        if ticket == .lost
        {
            fail Gpu.Vulkan.ResultError{"lost the device while polling a profile ticket", result: .VK_ERROR_DEVICE_LOST}
        }

        return .device.isComplete(ticket)
    }
}

// A view can finish the last timing with its readback or a later poll on another queue.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)
    var output: ViewOutput
    let published = ref output.published
    defer published.readback.release(gpu)
    var view: View
    view.ready.init()
    view.wake.init()
    var profiler = FrameProfiler.create()
    defer profiler.release(gpu)
    var graph: RenderGraph
    defer graph.release(gpu)

    runFrame(gpu, ref graph, ref profiler, target, 0, submissionSerial: 17, frameRequest: 91, originRevision: 42)
    published.reserveReadback()
    published.current.request.serial = 91
    published.startReadback(ref view, gpu, target)
    published.publishReady(ref view, gpu, ref profiler)
    Swag.require(not profiler.hasFrameStats() and view.status().completedFrame == 0 and device.waited == 0)

    device.completeAll()
    published.publishReady(ref view, gpu, ref profiler)
    let stats = view.frameStats()
    Swag.require(view.status().completedFrame == 91 and device.waited == 0)
    Swag.require(stats.gpuTimed and stats.frameIndex == 0 and stats.submissionSerial == 17 and stats.frameRequest == 91)
    Swag.require(stats.originRevision == 42 and stats.tickets[cast(u32, QueueKind.Graphics)] == graph.submissions()[0])
    Swag.require(stats.tickets[cast(u32, QueueKind.Graphics)] != device.targetCopies[0].ticket)

    let compute = expect gpu.submit({queue: .Compute, lists: []})
    runFrame(gpu, ref graph, ref profiler, target, 1, submissionSerial: 18, frameRequest: 92, originRevision: 43,
             extraTickets: [compute])
    published.reserveReadback()
    published.current.request.serial = 92
    published.startReadback(ref view, gpu, target)
    device.queueDone[cast(u32, QueueKind.Graphics)] = device.targetCopies[1].ticket.value
    published.publishReady(ref view, gpu, ref profiler)
    Swag.require(view.status().completedFrame == 92 and view.frameStats().frameRequest == 91)
    Swag.require(expect view.pollFrameStats(gpu, ref profiler))
    Swag.require(not gpu.isComplete(compute) and view.frameStats().frameRequest == 91)

    var failing = ProfilePollingDevice{base: {device: gpu}, lost: compute}
    let checked: IDevice = ref failing
    var lost = false
    catch
    {
        discard try view.pollFrameStats(checked, ref profiler)
    } as error
    {
        lost = Gpu.isDeviceLoss(error)
    }
    Swag.require(lost and view.frameStats().frameRequest == 91)

    device.queueDone[cast(u32, QueueKind.Compute)] = compute.value
    let pending = expect view.pollFrameStats(gpu, ref profiler)
    let finalStats = view.frameStats()
    Swag.require(not pending and finalStats.gpuTimed and finalStats.frameRequest == 92 and finalStats.originRevision == 43)
    Swag.require(finalStats.submissionSerial == 18 and finalStats.tickets[cast(u32, QueueKind.Compute)] == compute)
    Swag.require(device.targetCopies.count == 2 and device.waited == 0)
}
