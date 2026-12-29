// Measure camera preparation and serialized submission without a presentation loop.
#global private

using Core, Core.Math

const FamilyBodies = 8192_u32
const FamilyWarmup = 12_u32
const FamilySamples = 100_u32
const NativeSamples = 60_u32
const Independent = 0_u32
const ProducerChain = 1_u32
const SharedOverlay = 2_u32
const ReversedIndependent = 3_u32

struct FamilyOverlay {}

impl IRenderOverlay for FamilyOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        discard graph.addScreenDraw("shared host overlay", me)
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for FamilyOverlay
{
    mtd impl record(_: *CommandList) {}
}

struct FamilyStages
{
    culled, entered, submitted: f64
}

struct FamilyReference
{
    draws: [8] Array!{DrawItem}
    ready: bool
}

func frameStages(renderer: *const Renderer, view: *const RenderView, serial: u64)->FamilyStages
{
    let stats = unwrap renderer.frameStats(view.view)
    Swag.require(stats.submissionSerial == serial and stats.frameRequest == view.frameRequest and not stats.droppedJobs)
    let origin = cast(f64, stats.startNs) / 1_000_000
    var result: FamilyStages
    for job in stats.jobs where not job.parent
    {
        switch job.name
        {
        case "cull":       result.culled = origin + job.endMs
        case "enter view": result.entered = origin + job.startMs
        case "submit":     result.submitted = origin + job.endMs
        }
    }

    Swag.require(result.culled > 0 and result.culled <= result.entered and result.entered <= result.submitted)
    return result
}

// Compares each camera with the same logical camera in the other submission order.
func checkIndependentViews(renderer: *const Renderer, views: [..] const RenderView, reference: *FamilyReference)
{
    for ref view, index in views
    {
        let frame = ref renderer.cameraFrames[index]
        let aspect = cast(f32, frame.outputWidth) / frame.outputHeight
        let projection = view.camera.viewMatrix().multiplied(view.camera.projectionMatrix(aspect))
        for column in 4
        {
            for row in 4
            {
                Swag.require(frame.outputProjection.m[column, row] == projection.m[column, row])
            }
        }

        let state = unwrap renderer.stateOf(view.view)
        let expected = ref reference.draws[view.frameRequest - 1]
        Swag.require(state.drawItems.count >= FamilyBodies)
        if not reference.ready
        {
            expected.add(state.drawItems.toSlice())
            continue
        }

        Swag.require(expected.count == state.drawItems.count)
        for ref draw, slot in state.drawItems
        {
            Swag.require(draw.id() == expected[slot].id())
        }
    }

    reference.ready = true
}

func drawFamily(renderer: *Renderer, recording: *RecordingDevice, native: maybe *VulkanDevice, world: *const RenderWorld,
                views: [..] const RenderView, mode, sizeMode: u32, reference: *FamilyReference) fail
{
    let gpu:       IDevice = native ? native : recording
    let samples = native ? NativeSamples : FamilySamples
    var drawnWork: u64
    var reports:   [8] ViewSubmission
    let results = reports[until views.count]
    for tick in FamilyWarmup + samples
    {
        recording.batches.clear()
        recording.submissions.clear()
        let before = native?.stats() orelse Gpu.VulkanDeviceStats{}
        let start  = Time.monotonicTicks()
        try renderer.renderViews(world, views, results)
        let elapsed = Time.monotonicTicks() - start
        var observed: u64
        if native
        {
            for ref report in results
            {
                try report.waitForUses(gpu)
            }

            observed = Time.monotonicTicks() - start
        }

        var overlapped: u32
        var waitMs, enterGapMs: f64
        var previous: FamilyStages
        for ref view, index in views
        {
            let report = ref results[index]
            Swag.require(report.status == .Submitted and report.serial == tick * views.count + index + 1 and try report.pollReady(gpu))
            if native
            {
                let state = unwrap renderer.stateOf(view.view)
                Swag.require(not (try state.frameProfiler.poll(gpu)))
            }

            let stages = frameStages(renderer, view, report.serial)
            if index
            {
                Swag.require(previous.submitted <= stages.entered)
                overlapped += stages.culled <= previous.submitted ? 1 : 0
                waitMs = Math.max(waitMs, stages.entered - stages.culled)
                enterGapMs = Math.max(enterGapMs, stages.entered - previous.submitted)
            }
            previous = stages
        }

        var instances: u64
        var lists = recording.submissions.count
        if let device = native
        {
            let after = device.stats()
            instances = after.drawnInstances - before.drawnInstances
            lists     = after.parallelLists - before.parallelLists
        }
        else
        {
            for ref submission in recording.submissions
            {
                for command in submission.commands where command.kind == .DrawIndexed
                {
                    instances += Math.max(command.instances, 1)
                }
            }
        }

        if tick == FamilyWarmup
        {
            drawnWork = instances
        }
        if tick >= FamilyWarmup
        {
            Swag.require(instances == drawnWork and instances >= FamilyBodies * views.count)
            let memory = renderer.transientMemoryStats()
            var row    = Format.toString("family % % % % % % % % % % %",
                                         views.count,
                                         sizeMode,
                                         mode,
                                         tick - FamilyWarmup,
                                         elapsed,
                                         overlapped,
                                         waitMs * 1000,
                                         enterGapMs * 1000,
                                         lists,
                                         memory.heapBytes,
                                         instances)
            if native
            {
                row += Format.toString(" %", observed)
            }

            Console.printf("%\n", row)
        }
    }

    if views.count > 1 and (mode == Independent or mode == ReversedIndependent)
    {
        checkIndependentViews(renderer, views, reference)
    }
}

func replayFamily(count, sizeMode, mode: u32, reference: *FamilyReference, native: maybe *VulkanDevice) fail
{
    var device: RecordingDevice
    device.featureSet.indirect = false
    let gpu: IDevice = native ? native : ref device
    var scene: Scene
    scene.materials.add(Material{})
    var mesh: Mesh
    var triangle = Primitive{material: 0}
    triangle.positions.add([Vector3{0, 0, 0}, {0, 0.1, 0}, {0.1, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move triangle)
    scene.meshes.add(#move mesh)
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    try renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    for index in FamilyBodies
    {
        let x = cast(f32, index % 128) * 0.1 - 6.4
        let y = cast(f32, index / 128) * 0.1 - 3.2
        discard world.add(0, Matrix4x4.createTranslation({x, y, 0}))
    }

    let settings = RenderSettings{neutralLighting: true, samples: 1, drawsPerList: 256}
    var overlay: FamilyOverlay
    let overlays: [1] IRenderOverlay = [ref overlay]
    var inputs: [8] ViewTexture
    var views: [8] RenderView
    defer for view in views where view.target.isValid()
    {
        renderer.destroyView(view.view)
        gpu.destroyTarget(view.target)
    }

    for index in count
    {
        let height = sizeMode == 0 ? 128_u32 / count : 128_u32
        let target = try gpu.createTarget({width: 128, height, sampled: true})
        var camera = OrbitCamera{distance: 32, halfHeight: 8, sceneRadius: 16}
        camera.orbit(Angle.fromDegrees(cast(f32, index) * 9), Angle.fromDegrees(cast(f32, index) * 2))
        views[index] = {view: renderer.createView(), camera, target, settings, frameRequest: index + 1}
        if mode == ProducerChain and index
        {
            inputs[index] = {material: 0, target: views[index - 1].target}
            views[index].textures = inputs[index until index + 1]
        }
        if mode == SharedOverlay
        {
            views[index].overlays = overlays
        }
    }

    if mode == ReversedIndependent
    {
        for index in count / 2
        {
            swap(ref views[index], ref views[count - index - 1])
        }
    }

    try drawFamily(ref renderer, ref device, native, ref world, views[until count], mode, sizeMode, reference)
}

#test
{
    Console.printf("family clock % workers %\n", Time.monotonicFrequency(), Swag.workerCount())
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    var native: maybe *VulkanDevice
    if Env.variable("PRISM_HOST_NATIVE_FAMILY") == "1"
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

    let counts: [4] u32 = [1, 2, 4, 8]
    for sizeIndex in 2_u32
    {
        let sizeMode = reverse ? 1 - sizeIndex : sizeIndex
        for countIndex in counts.count
        {
            let count = counts[reverse ? counts.count - 1 - countIndex : countIndex]
            let modes = count == 1 ? 1_u32 : ReversedIndependent + 1
            var reference: FamilyReference
            for index in modes
            {
                let mode = reverse ? modes - 1 - index : index
                expect replayFamily(count, sizeMode, mode, ref reference, native)
            }
        }
    }

    if let device = native
    {
        let stats = device.stats()
        Swag.require(not stats.validationMessages and not stats.stateMismatches)
    }
}
