#global internal

using Core, Core.Math, Core.Threading

// The time of the last frame a profiler published, which the render scale follows.
struct FrameMeasure
{
    valid:      bool
    frameIndex: u64
    frameMs:    f32
    outputMs:   f32     // Measured output-sized work on the graphics queue.
}

impl FrameMeasure
{
    // Only a timed GPU frame can establish a pixel budget. CPU compilation
    // and streaming stalls do not get shorter when the renderer shades less.
    func of(profiler: *const FrameProfiler)->FrameMeasure
    {
        if not profiler.hasFrameStats()
        {
            return {}
        }

        let stats = profiler.frameStats()
        var outputMs = 0.0_f64
        if stats.gpuTimed
        {
            // These passes cover the output extent. Counting only the graphics queue
            // keeps asynchronous work out of the estimate of fixed frame cost.
            for pass in stats.passes where pass.queue == .Graphics
            {
                if pass.name == "output" or pass.name == "temporal upscale" or pass.name == "sharpen"
                {
                    outputMs += pass.gpuMs
                }
            }
        }

        return {stats.gpuTimed, stats.frameIndex, cast(f32, stats.gpuMs), cast(f32, outputMs)}
    }
}

// The projection shared by culling, the scene passes, and the temporal history of one view.
//
// A frame starts from what the frames before it left: [[CameraFrame.follow]] takes it from the
// view's state once they have begun, [[CameraFrame.followFrame]] from the frame before while
// its passes are still prepared, so that preparing this frame reads nothing the other changes.
struct CameraFrame
{
    outputWidth:       u32
    outputHeight:      u32
    width:             u32
    height:            u32
    samples:           u32     // Effective sample count of the scene color and depth.
    view:              Matrix4x4
    projection:        Matrix4x4
    outputProjection:  Matrix4x4
    viewProjection:    Matrix4x4
    eye, forward, right: Vector3
    orbit:             OrbitCamera     // Pose used for continuity checks on orbit views.
    nearPlane:         f32
    farPlane:          f32         // Far clip distance, or the finite effects distance of an infinite projection.
    clusterScale:      f32 = 1     // Linear fraction of output samples on the adaptive raster grid.
    lodPixels:         f32         // Output pixels per scene unit at depth one.
    explicitCamera:    bool        // Whether the projection came directly from the host.
    lens:              Vector2     // Near plane and depth range of an orthographic projection, zero in perspective.
    planes:            CullPlanes
    resolution:        DynamicResolution     // The render scale, from the frames before, then the frame's own.
    fogGrid:           FogGridLayout          // Chosen from the view's previous tile and this frame’s render size.
    measuredFrame:     u64
    measured:          FrameMeasure     // The last frame published as this one starts.
    requestedScale:    f32
    temporalFrame:     u64     // Temporal frames begun before this one.
    materialTime:      f32
    jitter:            Vector2
    jitterPhases:      u32
    screenSpace:       bool
    inspectSurface:    bool
    motionBlur:        bool
    temporalUpscaling: bool
    antiAliasing:      bool
    gpuCulling:        bool     // Whether the opaque passes draw the instances the GPU culls ([[GpuCulling]]).
    gpuClusters:       bool     // Whether they draw the clusters of the camera's cuts the GPU makes ([[GpuClusterCut]]).
    clusterSeeds:      maybe *const ClusterSeedSet     // The primitives whose views of those cuts the instance culling seeds, null when it seeds none ([[CullFilter.seeds]]).
    probeDebug:        ProbeDebugView
}

impl CameraFrame
{
    // Starts the frame from the view's state, once the frames before it have begun.
    mtd follow(state: *const RenderViewState)
    {
        .resolution     = state.dynamicResolution
        .fogGrid.tile   = state.fogTile
        .measuredFrame  = state.measuredFrame
        .measured       = state.fixedPacing ? FrameMeasure{} : FrameMeasure.of(ref state.frameProfiler)
        .requestedScale = state.requestedScale
        .temporalFrame  = state.temporal.frameIndex
    }

    // Starts the frame from `previous`, the frame of the same view before it, whose camera is
    // prepared but whose passes may not have begun: with what the view's state holds once they
    // have, except the measure, which is the last frame published when `previous` completed.
    mtd followFrame(previous: *const CameraFrame, requestedScale: f32, measured: FrameMeasure)
    {
        .resolution     = previous.resolution
        .fogGrid.tile   = previous.fogGrid.tile
        .measuredFrame  = previous.measuredFrame
        .measured       = measured
        .requestedScale = requestedScale
        .temporalFrame  = previous.usesGBuffer() ? previous.temporalFrame + 1 : previous.temporalFrame
    }

    // Prepares the projections and the culling planes of the frame, which [[CameraFrame.follow]]
    // or [[CameraFrame.followFrame]] started.
    mtd prepare(camera: OrbitCamera, settings: *const RenderSettings, features: DeviceFeatures, lighting: bool,
                explicitCamera: maybe *const RenderCamera = null, device: maybe IDevice = null, water = false,
                viewNumber = 0_u64) fail
    {
        .explicitCamera = explicitCamera != null
        .orbit = camera
        if explicitCamera
        {
            try explicitCamera.configure(me, viewNumber)
        }
        else
        {
            let range = camera.depthRange()
            .eye        = camera.position()
            .forward    = (camera.target - .eye).normalized()
            .right      = .forward.cross({0, 1, 0}).normalized()
            .view       = camera.viewMatrix()
            .projection = camera.projectionMatrix(cast(f32, .outputWidth) / .outputHeight)
            .nearPlane  = range.nearPlane
            .farPlane   = range.farPlane
            .lens       = camera.isOrthographic() ? {range.nearPlane, range.farPlane - range.nearPlane} : {}
            .lodPixels  = Renderer.viewPixels(camera, .outputHeight)

            .outputProjection = .view.multiplied(.projection)
        }

        let resolution = settings.resolution.forTarget(.outputWidth, .outputHeight)
        if resolution.dynamic and resolution.targetMs > 0 and not resolution.still
        {
            if explicitCamera
            {
                let distance = Math.max(.nearPlane, 1)
                let height = 2 / .projection.m[1, 1]
                let fov = .lens.y != 0 ? height / distance : 2 * Math.atan(height * 0.5)
                .resolution.observePose(.eye, -.forward, .right, distance, fov)
            }
            else
            {
                .resolution.observeCamera(camera)
            }
        }

        if not resolution.still
        {
            .updateScale(resolution)
        }

        let scale = resolution.still ? 1.0_f32 : .resolution.scale
        let size = renderSize(.outputWidth, .outputHeight, resolution.clampScale(scale), Upscaler.supports(features))
        .width          = size.width
        .height         = size.height
        .clusterScale   = resolution.dynamic and .outputHeight > 0 ? Math.min(1.0_f32, cast(f32, .height) / .outputHeight) : 1
        .viewProjection = .outputProjection

        // The probe diagnostics show current measurements. The temporal upscaler resolves
        // jitter in place of anti-aliasing and uses the same scene projection as culling.
        let probeLighting = lighting and
                            not settings.neutralLighting and
                            settings.globalIllumination.enabled and
                            GlobalIllumination.supports(features)
        let upscaling = .width != .outputWidth or .height != .outputHeight
        .probeDebug  = probeLighting ? settings.globalIllumination.debugView : ProbeDebugView.None
        .screenSpace = not settings.neutralLighting and
                       (settings.screenSpace.enabled or settings.volumetricFog.enabled) and
                       ScreenSpaceLighting.supports(features)
        .motionBlur  = not settings.neutralLighting and .probeDebug == .None and
                       (not .screenSpace or settings.screenSpace.debugView == .None) and
                       MotionBlur.requested(settings.motionBlur, features)

        .samples = Math.max(settings.samples, 1)
        if let gpu = device
        {
            if gpu is Gpu.ITargetSelection as selection
            {
                var desc = TargetDesc{width: .width, height: .height, samples: .samples, format: .Rgba16Float, sampled: true}
                desc = try selection.selectTarget(desc)
                .samples = desc.samples

                // Optional depth readers already switch off when they cannot read this
                // sample count. Where they can, verify the sampled depth at the scene size.
                let occludes = settings.gpuOcclusion and (settings.gpuCulling or settings.meshShaders)
                let readsDepth = water or (settings.shadows.enabled and settings.shadows.virtual.enabled) or
                                 (not .usesGBuffer() and (occludes or settings.depthOfField.enabled))
                if readsDepth and (features.sampledDepthSamples & .samples)
                {
                    desc.sampledDepth = true
                    .samples = (try selection.selectTarget(desc)).samples
                }
            }
        }

        // A dynamic view with temporal AA keeps the same reconstruction at full scale so
        // that reaching it does not switch to a different history.
        let dynamicResolve = resolution.dynamic and
                             resolution.clampScale(0) < 1 and
                             settings.screenSpace.antiAliasing.enabled
        // These views display raw surface samples without temporal reconstruction.
        let debug = settings.screenSpace.debugView
        .inspectSurface = .screenSpace and .probeDebug == .None and
                          (debug == .Normals or debug == .Roughness or debug == .Clusters)
        .temporalUpscaling = .screenSpace and not .inspectSurface and
                             (upscaling or dynamicResolve) and
                             .probeDebug == .None and
                             settings.resolution.upscaling == .Temporal
        .antiAliasing = .screenSpace and not .inspectSurface and
                        .probeDebug == .None and
                        settings.screenSpace.antiAliasing.enabled and
                        not .temporalUpscaling
        if .screenSpace
        {
            .jitterPhases = TemporalState.jitterPhasesOf(.width, .height, .outputWidth, .outputHeight)
            let jitter = not .inspectSurface and .probeDebug == .None and (settings.screenSpace.temporal.jitter or .antiAliasing or .temporalUpscaling)
            .jitter         = jitter ? TemporalState.jitterOf(.temporalFrame + 1, .width, .height, .jitterPhases) : Vector2{}
            .viewProjection = TemporalState.jittered(.outputProjection, .jitter)
        }

        .fogGrid = .screenSpace and settings.volumetricFog.enabled and features.volumeTextures
                   ? FogGridLayout.fit(.width, .height, settings.volumetricFog, .fogGrid.tile) : FogGridLayout{}
        .planes = CullPlanes.from(.viewProjection)
    }

    mtd const isOrthographic()->bool => .lens.y != 0

    // Bounds the near-plane corners by the sum of their maximum offsets along each axis.
    mtd const nearSectionExtent()->f32
    {
        let shift = projectionShift(.projection)
        let across = (1 + Math.abs(shift.x)) / .projection.m[0, 0]
        let up     = (1 + Math.abs(shift.y)) / .projection.m[1, 1]
        return .nearPlane + (.isOrthographic() ? 1 : .nearPlane) * (across + up)
    }

    // Both the screen lighting and shutter blur use the opaque depth and motion of the view.
    mtd const usesGBuffer()->bool => .screenSpace or .motionBlur

    func renderSize(width, height: u32, scale: f32, upscaling: bool)->struct {width: u32, height: u32}
    {
        if not upscaling or scale >= 1
        {
            return {width, height}
        }

        let scaledWidth  = Math.max(cast(u32, Math.round(width * scale)), 1)
        let scaledHeight = Math.max(cast(u32, Math.round(height * scale)), 1)
        return {Math.min(scaledWidth, width), Math.min(scaledHeight, height)}
    }

    // Prepare the next scale without changing the state of a view whose draw might be skipped.
    private mtd updateScale(resolution: ResolutionSettings)
    {
        let resized = .resolution.resize(.outputWidth, .outputHeight, resolution)
        if not resolution.dynamic
        {
            .resolution.reducedForTime = false
            let scale = .requestedScale > 0 ? .requestedScale : 1
            if DynamicResolution.snapped(scale, resolution) != .resolution.scale
            {
                .resolution.reset(scale, resolution)
            }

            return
        }

        var frameMs, outputMs: f32
        if .measured.valid and .measured.frameIndex != .measuredFrame
        {
            .measuredFrame = .measured.frameIndex
            frameMs        = .measured.frameMs
            outputMs       = .measured.outputMs
        }

        if not resized
        {
            discard .resolution.updateMeasured(frameMs, outputMs, resolution)
        }
        else
        {
            .resolution.reducedForTime = false
        }
    }
}

#[Swag.NoCopy]
struct ViewCulling
{
    batches:  Array!{Array!{DrawItem}}
    cpuSlots: CpuCullSlots     // The slots culled on the CPU in a frame that culls the others on the GPU.
    filter:   CullFilter       // What the frame being culled leaves to the GPU.
}

impl ViewCulling
{
    // A view's dependents start after every slot range has been culled and joined in slot order.
    //
    // The jobs read the slot count of `world` when they run, so a job before them in the graph
    // may change the instances; its count at scheduling only chooses how the jobs are spread.
    // With an active `filter`, one job culls only the draws the GPU does not ([[CpuCullSlots]]).
    // A `filter` that hides the instances leaves `items` empty.
    mtd schedule(jobs: FrameJobs, world: *const RenderWorld, planes: *const CullPlanes, items: *Array!{DrawItem}, profiler: *FrameProfiler, viewCount: u64, filter: CullFilter = {})->TaskNode
        where result from jobs
        where ends any TaskGraph
        where ends any TaskGraphNode
    {
        let cull = me
        .filter = filter
        if filter.hidden
        {
            let body = func|cull, world, items|(_: TaskJob) fail
            {
                if not world.slotCount()
                {
                    cull.releaseEmpty(world, items)
                }
                else
                {
                    items.clear()
                }
            }
            return viewCount > 1 ? jobs.pool(body) : jobs.caller(body)
        }

        if filter.active
        {
            let body = func|cull, world, planes, items, profiler|(_: TaskJob) fail
            {
                let mark = profiler.beginJob("cull")
                if not world.slotCount()
                {
                    cull.releaseEmpty(world, items)
                }
                else
                {
                    items.clear()
                    cull.cpuSlots.cull(world, cull.filter, deref planes, items)
                }
                profiler.endJob(mark)
            }

            return viewCount > 1 ? jobs.pool(body) : jobs.caller(body)
        }

        if world.slotCount() < RenderWorld.CullBatch * 2
        {
            let body = func|cull, world, planes, items, profiler|(_: TaskJob) fail
            {
                let mark = profiler.beginJob("cull")
                if not world.slotCount()
                {
                    cull.releaseEmpty(world, items)
                }
                else
                {
                    items.clear()
                    world.cull(deref planes, 0, world.slotCount(), items)
                }
                profiler.endJob(mark)
            }

            return viewCount > 1 ? jobs.pool(body) : jobs.caller(body)
        }

        // Several cameras already share the pool. Split a lone camera more finely when its
        // normal batches would leave workers idle.
        let workers = cast(u64, jobs.workers ? Math.min(jobs.workers, Swag.workerCount()) : Swag.workerCount())
        let share   = (workers + viewCount - 1) / viewCount
        return jobs.pool(func|cull, world, planes, items, profiler, share, limited = jobs.workers != 0|(job)
        {
            let mark    = profiler.beginJob("cull")
            let slots   = world.slotCount()
            if not slots
            {
                cull.releaseEmpty(world, items)
                profiler.endJob(mark)
                return
            }

            let batches = (slots + RenderWorld.CullBatch - 1) / RenderWorld.CullBatch
            let desired = Math.max(batches, Math.min(share, slots / RenderWorld.MinCullBatch))
            let ranges  = Math.max(limited ? Math.min(desired, share) : desired, 1)
            if cull.batches.count < ranges - 1
            {
                cull.batches.resize(ranges - 1)
            }

            let join = job.spawn(func|cull, items, profiler, mark, ranges|(_)
            {
                let merging = profiler.beginJob("Merge visibility batches", mark)
                for index in ranges - 1
                {
                    items.add(cull.batches[index].toSlice())
                }

                profiler.endJob(merging)
                profiler.endJob(mark)
            })
            for index in ranges
            {
                // The first range already occupies the start of the joined list.
                let draws = index == 0 ? items : ref cull.batches[index - 1]
                let first = index * slots / ranges
                let end   = (index + 1) * slots / ranges
                let batch = job.spawn(func|world, planes, draws, first, end, profiler, mark|(_)
                {
                    let part = profiler.beginJob("cull batch", mark)
                    draws.clear()
                    world.cull(deref planes, first, end, draws)
                    profiler.endJob(part)
                })
                job.graph().precede(batch, join)
            }
        })
    }

    // Called by the cull job, after its world dependency, so a preceding host job
    // may still populate or clear the world after the frame was scheduled.
    private mtd releaseEmpty(world: *const RenderWorld, items: *Array!{DrawItem})
    {
        .cpuSlots.refresh(world, .filter)
        for ref batch in .batches
        {
            batch.free()
        }

        .batches.free()
        items.free()
    }
}
