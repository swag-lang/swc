#global private

using Core, Core.Math, Core.Threading

const BodyCount       = 8192
const PartitionCount  = 8
const BackgroundCount = 12
const ShortWarmup     = 32
const ShortSamples    = 144
const LongWarmup      = 120
const LongSamples     = 600
const AllowanceTicks  = 5

enum ReplayMode
{
    Standalone
    SharedOneWorker
    SharedTwoWorkers
    SharedDefault
    SharedBackground
    SharedChanging
}

struct ReplayBody
{
    handle:   InstanceHandle
    origin:   Vector3
    target:   Vector3
    position: Vector3
    velocity: Vector3
}

struct PartitionTrace
{
    animationReady, animationStart, animationEnd: u64
    physicsReady, physicsStart, physicsEnd:       u64
}

struct PartitionWorkers
{
    animation, physics: u64
}

// Writes CPU marks on one clock so jobs from two view reports can be compared.
func traceViewStages(renderer: *const Renderer, mode: ReplayMode, tick: u32, views: [..] const RenderView, reports: [..] const ViewSubmission)
{
    for request, index in views
    {
        let stats = unwrap renderer.frameStats(request.view)
        Swag.require(stats.submissionSerial == reports[index].serial)
        let origin = cast(f64, stats.startNs) / 1000000
        var camera, culled, entered, submitted: f64
        for job in stats.jobs where not job.parent
        {
            switch job.name
            {
            case "camera setup": camera = origin + job.startMs
            case "cull":         culled = origin + job.endMs
            case "enter view":   entered = origin + job.startMs
            case "submit":       submitted = origin + job.endMs
            }
        }

        Swag.require(camera > 0 and camera <= culled and culled <= entered and entered <= submitted)
        Console.printf("host stages % % % % % % % %\n", cast(u32, mode), tick, index, stats.submissionSerial, camera, culled, entered, submitted)
    }
}

struct RecordingCompletion
{
    listEnd, scopeEnd, submitEnd: u64
    measuredViews:               u64
}

func traceRecording(renderer: *const Renderer, mode: ReplayMode, tick: u32, views: [..] const RenderView, reports: [..] const ViewSubmission, pinned: bool)->RecordingCompletion
{
    var completion: RecordingCompletion
    for request, index in views
    {
        let stats = unwrap renderer.frameStats(request.view)
        Swag.require(stats.submissionSerial == reports[index].serial)
        let origin = cast(f64, stats.startNs) / 1000
        var pieces, recordScope: u32
        var lastList, maxDelay, recording: f64
        var dispatch, submit: JobTiming
        for job, jobIndex in stats.jobs
        {
            if not job.parent
            {
                switch job.name
                {
                case "record":
                    recordScope = cast(u32, jobIndex) + 1
                    completion.scopeEnd = max(completion.scopeEnd, stats.startNs + cast(u64, job.endMs * 1000000 + 0.5))
                case "submit executor dispatch", "submit caller dispatch": dispatch = job
                case "submit": submit = job
                }
                continue
            }

            if job.parent != recordScope
            {
                continue
            }

            lastList = max(lastList, job.endMs)
            if not job.readyNs
            {
                continue
            }

            let ready = cast(f64, job.readyNs) / 1000
            let start = origin + job.startMs * 1000
            Swag.require(not job.waits and start >= ready)
            maxDelay  = max(maxDelay, start - ready)
            recording += job.cpuMs * 1000
            pieces    += 1
        }

        if lastList > 0 and not stats.droppedJobs
        {
            completion.listEnd = max(completion.listEnd, stats.startNs + cast(u64, lastList * 1000000 + 0.5))
            completion.measuredViews += 1
        }
        Swag.require(mode != .Standalone or not pieces)
        Console.printf("host recording % % % % % % % %\n",
                       cast(u32, mode),
                       tick,
                       index,
                       stats.submissionSerial,
                       pieces,
                       stats.droppedJobs,
                       maxDelay,
                       recording)

        let owner = mode == .Standalone ? "standalone" : (pinned ? "executor" : "caller")
        var delay: f64
        if not stats.droppedJobs
        {
            Swag.require(submit.name == "submit")
            completion.submitEnd = max(completion.submitEnd, stats.startNs + cast(u64, submit.endMs * 1000000 + 0.5))
            if mode != .Standalone
            {
                let expected = pinned ? "submit executor dispatch" : "submit caller dispatch"
                Swag.require(dispatch.name == expected and dispatch.thread == submit.thread and dispatch.readyNs)
                Swag.require(dispatch.startMs <= submit.startMs)
                let ready = cast(f64, dispatch.readyNs) / 1000
                let start = origin + dispatch.startMs * 1000
                Swag.require(start >= ready - 0.002)
                delay = max(start - ready, 0)
            }
            else
            {
                Swag.require(not dispatch.readyNs)
            }
        }

        Console.printf("host submission % % % % % % % %\n", cast(u32, mode), tick, index,
                       stats.submissionSerial, owner, stats.droppedJobs, delay, submit.cpuMs * 1000)
    }

    return completion
}

// The shared graph keeps the last view's lists after handoff. Its learned costs have gone back to that view.
func traceRecordingEstimates(renderer: *const Renderer, mode: ReplayMode, tick, viewIndex: u32, view: RenderViewHandle, serial: u64)
{
    let graph   = ref renderer.graph
    let state   = unwrap renderer.stateOf(view)
    let history = ref state.recordingHistory
    Console.printf("host estimate frame % % % % %\n", cast(u32, mode), tick, viewIndex, serial, graph.recordOrder.count)
    for entry in graph.recordOrder
    {
        let piece = graph.recordParts[entry & 0xF_FFFF]
        let pass  = ref graph.passes[piece.pass]
        let list  = pass.firstList + piece.part
        let cost  = ref history.costs[pass.cost - 1]

        // This frame can add one sample. Three samples now imply a learned cost at layout.
        let estimate = cost.frames >= 3 ? entry >> 20 : 0
        let work     = graph.listTicks[list] + graph.listTimings[list].ticks()
        Console.printf("host estimate list % % % % % %\n", cast(u32, mode), tick, list, estimate, work, pass.name)
    }
}

func replay(mode: ReplayMode, warmup, sampleCount: u32, native: maybe *VulkanDevice) fail
{
    var device: RecordingDevice
    var gpu:    IDevice = ref device
    if let vulkan = native
    {
        gpu = vulkan
    }

    var scene:    Scene
    var mesh:     Mesh
    var triangle: Primitive
    triangle.positions.add([Vector3{0, 0, 0}, {0, 0.1, 0}, {0.1, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move triangle)
    scene.meshes.add(#move mesh)
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    try renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    var bodies: Array!{ReplayBody}
    for cell in BodyCount
    {
        let origin = Vector3{cast(f32, cell % 128) * 0.2 - 12.8, cast(f32, cell / 128) * 0.2 - 6.4, 0}
        let handle = world.add(0, Matrix4x4.createTranslation(origin))
        bodies.add(ReplayBody{handle, origin, target: origin, position: origin})
    }

    let mainTarget = try gpu.createTarget({width: 48, height: 24})
    let mapTarget  = try gpu.createTarget({width: 20, height: 20})
    defer gpu.destroyTarget(mainTarget)
    defer gpu.destroyTarget(mapTarget)
    let settings   = RenderSettings{neutralLighting: true, samples: 1, drawsPerList: 64}
    let mainCamera = OrbitCamera{distance: 32, halfHeight: 8, sceneRadius: 16}
    let mapCamera  = OrbitCamera{distance: 5, halfHeight: 0.6, sceneRadius: 3}
    let requests: [2] RenderView = [
        {view: renderer.createView(), camera: mainCamera, target: mainTarget, settings: settings},
        {view: renderer.createView(), camera: mapCamera,  target: mapTarget,  settings: settings}]
    var reports:  [2] ViewSubmission
    var executor: Swag.Executor
    var graph:    TaskGraph
    let pinned = mode != .Standalone and Env.variable("PRISM_HOST_SUBMISSION_EXECUTOR") == "1"
    let submissionExecutor = pinned ? ref executor : null
    if pinned
    {
        executor.start()
    }
    defer if pinned
    {
        executor.close()
    }
    let fixedAllowance = mode == .SharedOneWorker ? 1_u32 : (mode == .SharedTwoWorkers ? 2_u32 : 0_u32)
    let allowances: [3] u32 = [1, 2, 0]
    let priority: Swag.TaskPriority = mode == .SharedBackground ? .Background : .Normal
    var trace:    [PartitionCount] PartitionTrace
    var threads:  [PartitionCount] PartitionWorkers
    var routes:   [BackgroundCount] f32
    let mutableBodies = bodies.toSlice()
    let traceViews    = Env.variable("PRISM_HOST_TRACE_VIEWS") == "1"
    graph.setRunnableTiming(traceViews)
    var serial = 0_u64
    let poolWorkers = Swag.workerCount()
    Console.printf("host mode % pool workers %\n", cast(u32, mode), poolWorkers)

    for tick in warmup + sampleCount
    {
        device.batches.clear()
        device.submissions.clear()
        let previous = native?.stats() orelse Gpu.VulkanDeviceStats{}
        let ticket   = native?.graphicsTicket() orelse Gpu.SubmitTicket{}
        graph.reset()
        let phase       = cast(f32, tick) * 0.075
        let tickViews   = requests[until (tick % 6 ? 1 : 2)]
        let tickReports = reports[until tickViews.count]
        let allowance   = mode == .SharedChanging ? allowances[(tick / AllowanceTicks) % allowances.count] : fixedAllowance
        var released:  u64
        var simulated: u64
        var rendered:  u64
        let release     = graph.addCaller(func|ref released|(_) { released = Time.monotonicTicks() })

        // Publish the dirty placements after every partition has integrated its bodies.
        let commit = graph.add(func|ref world, ref simulated, mutableBodies|(_)
        {
            for body, index in mutableBodies where index % 8 == 0
            {
                world.setTransform(body.handle, Matrix4x4.createTranslation(body.position))
            }

            simulated = Time.monotonicTicks()
        })
        for partition in PartitionCount
        {
            let from            = partition * (BodyCount / PartitionCount)
            let partitionBodies = mutableBodies[from until from + BodyCount / PartitionCount]
            let timing          = ref trace[partition]
            let workers         = traceViews ? ref threads[partition] : null
            let animation       = graph.add(func|partitionBodies, timing, phase, workers|(job)
            {
                timing.animationStart = Time.monotonicTicks()
                if workers
                {
                    timing.animationReady = job.readyAt()
                    workers.animation = Env.Process.currentThreadId()
                }

                for ref body, index in partitionBodies
                {
                    let phaseOffset = phase + cast(f32, index % 17) * 0.24
                    body.target = body.origin + Vector3{sin(phaseOffset) * 0.16, cos(phaseOffset) * 0.12, 0}
                }

                timing.animationEnd = Time.monotonicTicks()
            })
            let physics = graph.add(func|partitionBodies, timing, workers|(job)
            {
                timing.physicsStart = Time.monotonicTicks()
                if workers
                {
                    timing.physicsReady = job.readyAt()
                    workers.physics = Env.Process.currentThreadId()
                }

                for ref body in partitionBodies
                {
                    for _ in 4
                    {
                        body.velocity = body.velocity * 0.87 + (body.target - body.position) * 0.14
                        body.position += body.velocity * 0.08
                    }
                }

                if workers
                {
                    timing.physicsEnd = Time.monotonicTicks()
                }
            })
            graph.precede(release, animation)
            graph.precede(animation, physics)
            graph.precede(physics, commit)
        }

        for partition in BackgroundCount
        {
            let route        = ref routes[partition]
            let prepareRoute = graph.add(func|route, phase, partition|(_)
            {
                var total = 0.0_f32
                for cell in 16384
                {
                    let x = cast(f32, cell % 128) * 0.01 + phase
                    let y = cast(f32, cell / 128 + partition) * 0.01
                    total += sqrt(1 + x * x + y * y) + sin(x + y)
                }

                deref route = total
            })
            graph.precede(release, prepareRoute)
        }

        // Both paths start after the same update and can run alongside unfinished route jobs.
        if mode == .Standalone
        {
            let draw = graph.addCaller(func|ref renderer, ref world, tickViews, tickReports, ref rendered|(_) fail
            {
                try renderer.renderViews(ref world, tickViews, tickReports)
                rendered = Time.monotonicTicks()
            })
            graph.precede(commit, draw)
        }
        else
        {
            let submit = try renderer.scheduleViews(ref graph,
                                                    ref world,
                                                    tickViews,
                                                    tickReports,
                                                    [commit],
                                                    workers: allowance,
                                                    priority: priority,
                                                    executor: submissionExecutor)
            let observe = graph.addCaller(func|ref rendered|(_) { rendered = Time.monotonicTicks() })
            graph.precede(submit, observe)
        }

        try graph.run()
        let finished = Time.monotonicTicks()
        var observed: u64
        if native
        {
            for ref report in tickReports
            {
                try report.waitForUses(gpu)
            }

            observed = Time.monotonicTicks()
            if traceViews and tick >= warmup
            {
                for ref view in tickViews
                {
                    let state = unwrap renderer.stateOf(view.view)
                    Swag.require(not (try state.frameProfiler.poll(gpu)))
                }
            }
        }

        var animationDelay, physicsDelay: u64
        for partition in trace
        {
            animationDelay = max(animationDelay, partition.animationStart - released)
            physicsDelay   = max(physicsDelay, partition.physicsStart - partition.animationEnd)
        }

        var instances: u64
        for ref submission in device.submissions
        {
            for command in submission.commands where command.kind == .DrawIndexed
            {
                instances += max(command.instances, 1)
            }
        }

        var submissions = device.submissions.count
        if let vulkan = native
        {
            instances   = vulkan.stats().drawnInstances - previous.drawnInstances
            submissions = vulkan.graphicsTicket().value - ticket.value
            Swag.require(instances and submissions)
        }

        var positions, pathCost: f64
        for body in bodies
        {
            positions += cast(f64, body.position.x) + 2 * cast(f64, body.position.y)
        }

        for route in routes
        {
            pathCost += route
        }

        for report in tickReports
        {
            serial += 1
            Swag.require(report.serial == serial and report.status == .Submitted and try report.pollReady(gpu))
        }

        if tick >= warmup
        {
            if mode == .SharedChanging
            {
                let effective = allowance ? min(allowance, poolWorkers + 1) : poolWorkers + 1
                Console.printf("host allowance % % %\n", tick, allowance, effective)
            }

            if traceViews
            {
                for partition, index in trace
                {
                    Swag.require(released <= partition.animationReady and partition.animationReady <= partition.animationStart)
                    Swag.require(partition.animationStart <= partition.animationEnd and partition.animationEnd <= partition.physicsReady)
                    Swag.require(partition.physicsReady <= partition.physicsStart and partition.physicsStart <= partition.physicsEnd)
                    Console.printf("host partition % % % % % % % % %\n",
                                   cast(u32, mode),
                                   tick,
                                   index,
                                   partition.animationReady,
                                   partition.animationStart,
                                   partition.animationEnd,
                                   partition.physicsReady,
                                   partition.physicsStart,
                                   partition.physicsEnd)
                    Console.printf("host workers % % % % %\n", cast(u32, mode), tick, index,
                                   threads[index].animation, threads[index].physics)
                }

                let recorded = traceRecording(ref renderer, mode, tick, tickViews, tickReports, pinned)
                let lastView = cast(u32, tickViews.count - 1)
                traceRecordingEstimates(ref renderer, mode, tick, lastView, tickViews[lastView].view, tickReports[lastView].serial)
                if native
                {
                    let commitNs = Gpu.monotonicTicksToNanoseconds(simulated)
                    let renderedNs = Gpu.monotonicTicksToNanoseconds(rendered)
                    Swag.require(recorded.measuredViews == tickViews.count)
                    Swag.require(commitNs <= recorded.listEnd and recorded.listEnd <= recorded.scopeEnd and
                                 recorded.scopeEnd <= recorded.submitEnd and recorded.submitEnd <= renderedNs)
                    let submitNs  = recorded.submitEnd - commitNs
                    let joinedNs  = Gpu.monotonicTicksToNanoseconds(finished - simulated)
                    let ticketsNs = Gpu.monotonicTicksToNanoseconds(observed - simulated)
                    Swag.require(submitNs <= joinedNs and joinedNs <= ticketsNs)
                    Console.printf("host native % % % %\n", cast(u32, mode), tick, recorded.scopeEnd - commitNs, ticketsNs)
                    Console.printf("host list end % % %\n", cast(u32, mode), tick, recorded.listEnd - commitNs)
                    Console.printf("host submit boundary % % % %\n", cast(u32, mode), tick, submitNs, joinedNs)
                }

                if tickViews.count > 1
                {
                    traceViewStages(ref renderer, mode, tick, tickViews, tickReports)
                }
            }

            Console.printf("host sample % % % % % % % % % % %\n",
                           cast(u32, mode),
                           tick,
                           animationDelay,
                           physicsDelay,
                           simulated - released,
                           rendered - simulated,
                           finished - released,
                           instances,
                           submissions,
                           positions,
                           pathCost)
        }
    }
}

#test
{
    Console.printf("host clock %\n", Time.monotonicFrequency())
    let occupancy = Env.variable("PRISM_HOST_WORKER_OCCUPANCY")
    let available = Swag.workerCount()
    var held: u32
    switch occupancy.toString()
    {
    case "50": held = available / 2
    case "90": held = available * 9 / 10
    }

    var workers:  Array!{*Swag.Work}
    var occupied: Swag.AtomicValue!{u32}
    var release:  Sync.Event
    release.init(manual: true)
    var ready = Sync.Event.create()
    defer
    {
        release.signal()
        for work in workers
        {
            work.wait()
            Memory.delete(work)
        }
    }

    for _ in held
    {
        let work = Memory.new!{Swag.Work}()
        workers.add(work)
        work.submit(func|ref occupied, ref ready, ref release, held|()
        {
            if occupied.add(1) + 1 == held
            {
                ready.signal()
            }

            release.wait()
        })
    }

    if held
    {
        ready.wait()
    }

    let changing = Env.variable("PRISM_HOST_CHANGING_ALLOWANCE") == "1"
    let extended = changing or not occupancy.isEmpty()
    if not occupancy.isEmpty()
    {
        Console.printf("host occupancy % %\n", available, occupied.load())
    }

    let warmup  = extended ? LongWarmup : ShortWarmup
    let samples = extended ? LongSamples : ShortSamples
    let modes: [6] ReplayMode = [.Standalone, .SharedOneWorker, .SharedTwoWorkers, .SharedDefault, .SharedBackground, .SharedChanging]
    let count   = changing ? modes.count : modes.count - 1
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    var native: maybe *VulkanDevice
    if Env.variable("PRISM_HOST_NATIVE_SCHEDULING") == "1"
    {
        let cache = expect Path.absolute("shader-cache")
        expect Directory.create(cache, recurse: true)
        native = expect openVulkanDevice({cacheDirectory: cache, shaderFallbacks: false, rayQueries: false,
                                          validation: Env.variable("SWAG_PRISM_VALIDATION") == "1"})
    }

    defer if let device = native
    {
        VulkanDevice.close(device)
    }

    for index in count
    {
        let mode = modes[reverse ? count - index - 1 : index]
        expect replay(mode, warmup, samples, native)
    }

    if let device = native
    {
        let stats = device.stats()
        Swag.require(not stats.validationMessages and not stats.stateMismatches)
    }
}
