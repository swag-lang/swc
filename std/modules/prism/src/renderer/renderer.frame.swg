#global public

using Core, Core.Math

impl Renderer
{
    // Draws `world` seen from `camera` into `target`, over `background`, then `overlays`.
    //
    // `world` must come from the scene last uploaded; instances placing a mesh the renderer does
    // not hold are skipped. `background` is a display color, shown as is where nothing is drawn
    // unless the settings show the environment there. The image fills the whole target, whose
    // aspect ratio the projection follows. Scene overlays draw after the opaque scene and screen
    // overlays draw into the final display. See [[Prism.IRenderOverlay]]. The first frame without
    // an environment bakes the studio ([[Prism.Environment.studioImage]]).
    // Fails when an overlay fails, when a pipeline the frame needs does not compile, or when the
    // device fails.
    //
    // Ready render resources can be integrated between frames within the streaming budget.
    // The camera's visible draws supply the demand for later frames.
    mtd render(world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, background: Vector4, overlays: [..] const IRenderOverlay = []) fail
    {
        let desc = try .device.targetDesc(target)
        try .renderFrame(world, {camera: camera, target: target, settings: .settings, background: background, overlays: overlays}, desc)
    }

    // Renders the display and returns the depth and instance snapshot of the same view.
    //
    // The picking pass uses output pixels and the unjittered camera. It draws the resident
    // surfaces, including deformation and alpha masks. Fully transparent fragments and overlays
    // do not pick. The readback waits for the GPU. Fails as [[Prism.Renderer.render]] does, or
    // when the picking attachment or its readback fails.
    mtd renderPicking(world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, background: Vector4, overlays: [..] const IRenderOverlay = [])->PickingBuffer fail
        => try .renderPickingPrepared(world, null, {camera: camera, target: target, settings: .settings, background: background, overlays: overlays})

    // Uses an explicit host camera for the render and for the picking snapshot.
    mtd renderPicking(world: *const RenderWorld, camera: RenderCamera, target: TargetHandle, background: Vector4, overlays: [..] const IRenderOverlay = [])->PickingBuffer fail
        => try .renderPickingPrepared(world, null, {explicitCamera: ref camera, target: target, settings: .settings, background: background, overlays: overlays})

    // Renders `request` as [[Prism.Renderer.render]] does, after `prepareWorld` brought `world` up
    // to date as the first job of the frame's graph. The frame takes the settings of `request`.
    //
    // `prepareWorld` runs before every job that reads `world`, while the jobs that do not, such as
    // the camera's, run beside it: on a worker of the pool for a large world, on the calling
    // thread otherwise. It may change the instances, the lights and their counts, but not the
    // meshes the world places.
    //
    // With `onComplete` and a [[Prism.Renderer.deviceThread]], the call returns once the jobs that
    // run on the calling thread have run: world update, camera and culling of a small world, then
    // the completion of the frame before. The device jobs, the recording and the submission of the
    // frame go on, on the device thread and the pool, while the caller prepares the next frame,
    // whose device jobs start once this frame is submitted. `onComplete` receives the frame error
    // or null on the calling thread, within the next render or [[Prism.Renderer.finishFrames]],
    // before the device jobs of the next frame start. The error is borrowed for the call.
    // Without `onComplete`, the frame is drawn and submitted before the call returns. `world` and
    // the target of `request` must stay until `onComplete` is called.
    //
    // `prepareScene`, when given, is a job that uses the device, run beside `prepareWorld` as the
    // other first job of the frame's graph, once the frames in flight have completed: it may upload
    // a scene ([[Prism.Renderer.uploadScene]]) or bake an environment
    // ([[Prism.Renderer.useEnvironment]]), which the jobs that follow it read. Every other job of the
    // frame follows both, and the call returns once it has run.
    //
    // When supplied, `preparedTick` is read after world preparation and before the call returns.
    internal mtd renderPrepared(world: *const RenderWorld, prepareWorld: func||(Threading.TaskJob) fail, request: RenderView,
                                onComplete: maybe func||(maybe any) = null, prepareScene: maybe func||(Threading.TaskJob) fail = null,
                                viewDemandOnly = false, preparedTick: maybe *const SimulationTick = null) fail
    {
        let desc = try .device.targetDesc(request.target)
        try .renderFrame(world, request, desc, prepareWorld: prepareWorld, completed: onComplete, prepareScene: prepareScene,
                         viewDemandOnly: viewDemandOnly, preparedTick: preparedTick)
    }

    // Renders `request` as [[Prism.Renderer.renderPicking]] does, after `prepareWorld`, when given,
    // brought `world` up to date as the first job of the frame's graph, beside `prepareScene`, as
    // [[Prism.Renderer.renderPrepared]] runs them.
    internal mtd renderPickingPrepared(world: *const RenderWorld, prepareWorld: maybe func||(Threading.TaskJob) fail, request: RenderView,
                                       prepareScene: maybe func||(Threading.TaskJob) fail = null, viewDemandOnly = false,
                                       preparedTick: maybe *const SimulationTick = null)->PickingBuffer fail
    {
        let desc = try .device.targetDesc(request.target)
        try .renderFrame(world, request, desc, true, prepareWorld, prepareScene: prepareScene,
                         viewDemandOnly: viewDemandOnly, preparedTick: preparedTick)
        let reading = .frameProfiler.beginWait("picking readback")
        defer .frameProfiler.endJob(reading)
        let projection = .frameSlots[.frameSlot].camera.outputProjection
        var readback   = try .device.readTargetTexels(.pickingTarget)
        return PickingBuffer{width: desc.width, height: desc.height, texels: #move readback.bytes,
                             generations: world.generations, lifetime: world.lifetime, originRevision: world.originRevision,
                             inverseViewProjection: projection.inverted()}
    }

    // Crops the unjittered view to the tile containing one output pixel. The tile origin
    // stays aligned to the level-of-detail dither, and the crop preserves depth.
    private func pickTile(camera: OrbitCamera, width, height, x, y: u32)->PickTile
    {
        let projection = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
        let row    = height - y - 1
        let left   = x / PickTileSize * PickTileSize
        let bottom = row / PickTileSize * PickTileSize
        var crop   = Matrix4x4.createScale({cast(f32, width) / PickTileSize, cast(f32, height) / PickTileSize, 1})
        crop.m[3, 0] = (cast(f32, width) - 2 * cast(f32, left)) / PickTileSize - 1
        crop.m[3, 1] = (cast(f32, height) - 2 * cast(f32, bottom)) / PickTileSize - 1
        let offset = ((row - bottom) * PickTileSize + x - left) * 4 * #sizeof(f32)
        return {projection.multiplied(crop), projection.inverted(), offset}
    }

    // Renders the tile containing an in-bounds output pixel and waits for its result.
    internal mtd pickPixel(world: *const RenderWorld, camera: OrbitCamera, width, height, x, y: u32)->PickingHit fail
    {
        let tile   = pickTile(camera, width, height, x, y)
        let texels = try .readSurfacePixels(world, camera, tile.projection, PickTileSize, PickTileSize, width, height)
        if texels.isEmpty()
        {
            return {}
        }

        let pixel = cast([*] const f32, texels.storage() + tile.byteOffset)
        return decodePickingHit(pixel, x, y, width, height, world.generations.toSlice(), world.lifetime, tile.inverse)
    }

    // Queues a tile and its copy. The owner maps the buffer after observing the copy ticket.
    internal mtd beginPickPixel(world: *const RenderWorld, camera: OrbitCamera, width, height, x, y: u32, readback: *PickReadback) fail
    {
        Swag.assert(not readback.ticket.isValid(), "finish the previous pick before copying into its buffer")
        let tile = pickTile(camera, width, height, x, y)
        let draw = try .submitSurfacePixels(world, camera, tile.projection, PickTileSize, PickTileSize, width, height)
        if not draw.isValid()
        {
            return
        }

        .frames.track(draw)
        if not readback.buffer.isValid()
        {
            readback.buffer = try .device.createBuffer({size: PickReadback.Bytes, usage: .CopyDest, memory: .Readback}, [])
        }

        readback.inverse    = tile.inverse
        readback.byteOffset = tile.byteOffset
        readback.lifetime   = world.lifetime
        readback.x        = x
        readback.y        = y
        readback.width    = width
        readback.height   = height
        readback.generations.clear()
        for item in .recordedDraws.items
        {
            readback.generations[item.instance] = world.generations[item.instance]
        }

        for mark in .pickingMarks
        {
            readback.generations[mark.instance] = world.generations[mark.instance]
        }

        readback.ticket = try .device.copyTargetToBuffer(.pickingTarget, readback.buffer, 0)
        .frames.track(readback.ticket)
    }

    // Reads depth, shading normal and albedo without applying the view's lighting or tone mapping.
    internal mtd captureImpostorPixels(world: *const RenderWorld, camera: OrbitCamera, size: u32)->Array!{u8} fail
    {
        let projection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
        return try .readSurfacePixels(world, camera, projection, size, size, size, size, capture: true)
    }

    private mtd readSurfacePixels(world: *const RenderWorld, camera: OrbitCamera, projection: Matrix4x4, targetWidth, targetHeight, viewWidth, viewHeight: u32, capture = false)->Array!{u8} fail
    {
        let draw = try .submitSurfacePixels(world, camera, projection, targetWidth, targetHeight, viewWidth, viewHeight, capture)
        if not draw.isValid()
        {
            return {}
        }

        var readback = try .device.readTargetTexels(.pickingTarget)
        return #move readback.bytes
    }

    private mtd submitSurfacePixels(world: *const RenderWorld, camera: OrbitCamera, projection: Matrix4x4, targetWidth, targetHeight, viewWidth, viewHeight: u32, capture = false)->SubmitTicket fail
    {
        .finishFrames()
        .drawItems.clear()
        world.cull(CullPlanes.from(projection), 0, world.slotCount(), ref .drawItems)
        .marks.cull(world, CullPlanes.from(projection), ref .pickingMarks)
        if .drawItems.isEmpty() and .pickingMarks.isEmpty()
        {
            return {}
        }

        let eye = camera.position()
        .lodEye    = eye
        .lodDepth  = cameraLodDepth(projection)
        .lodPixels = viewPixels(camera, viewHeight)
        .applyWorldMaterials(world)
        .applyWorldWind(world)
        .viewPreparation.drawPages = DrawTable.requiresPages(world.slotCount(), .device.features().maxStorageBufferBytes)
        try .prepareDraws(world,
                          eye,
                          (camera.target - eye).normalized(),
                          projection,
                          targetWidth,
                          targetHeight,
                          picking: true,
                          screenSpace: false,
                          advanceLevels: false,
                          pickOnly: true)
        try .preparePickingTarget(targetWidth, targetHeight)
        try .uploadDrawTable(world)

        // The pick takes the array no frame reads, then gives the pair of the last frame back, from
        // which the next one measures its motion.
        let poses     = .deformation.current
        let lastPoses = .deformation.previous
        defer
        {
            .deformation.current  = poses
            .deformation.previous = lastPoses
        }

        try .deformation.uploadFrame(.device, world, inFlight: true)
        try .uploadMaterialTable()

        let frame = Shading.FrameConstants{viewProjection: columnsOf(projection), cameraPosition: [eye.x, eye.y, eye.z, capture ? Shading.ImpostorCaptureFlag : 1_f32],
                                           viewport: [viewWidth, viewHeight, 0, 0], wind: world.windSample().values,
                                           materialTime: .temporal.materialTime,
                                           shaderMaps: .shaderMaps.count ? .shaderMapBuffers[.drawTableSlot].descriptor.index : 0}
        var pass = PickingPass{renderer: me, world: world, frame: frame}
        if not .pickingMarks.isEmpty()
        {
            try .marks.preparePickingPipeline(.device)
            pass.marks    = .pickingMarks.toSlice()
            pass.markView = MarkView.from(projection, eye, targetWidth, targetHeight)
        }

        .recordedDraws = .capturedDraws()

        // The draws read the frame record through the buffer table, as in a graph's records.
        let recordBytes = Swag.makeSlice(cast([*] const u8, ref frame), #sizeof(Shading.FrameConstants))
        let record      = try .device.createBuffer(BufferDesc{size: #sizeof(Shading.FrameConstants), usage: .Storage, memory: .Upload}, recordBytes)
        defer .device.destroyBuffer(record)
        let recordEntry = try .device.createBufferDescriptor(record, 0, #sizeof(Shading.FrameConstants))
        defer .device.destroyDescriptor(recordEntry)
        var commands: CommandList
        let deformation = .recordedDraws.deformation
        if deformation.pending
        {
            commands.barrier(Barrier.ofBuffer(deformation.buffer, .AnyRead, .ShaderWrite))
            recordPalettes(ref commands, .deformation.palettePipeline, deformation)
            commands.barrier(Barrier.ofBuffer(deformation.buffer, .ShaderWrite, .AnyRead))
        }

        // The pass clears the target it finds at rest, after whatever drew into it or read it.
        var color = Barrier.ofTarget(.pickingTarget, .Color, .ColorTarget, .ColorTarget)
        var depth = Barrier.ofTarget(.pickingTarget, .Depth, .DepthWrite, .DepthWrite)
        color.discardContent = true
        depth.discardContent = true
        commands.barriers([color, depth])
        pass.recordTarget(.pickingTarget, ref commands, recordEntry.index)
        let lists: [1] *const CommandList = [ref commands]
        let ticket = try .device.submit(SubmitDesc{lists: lists})
        .trackVirtualTextureUse(ticket)
        return ticket
    }

    // Waits for the frames of the renderer's own view still in flight, oldest first, and tells
    // their owners how they ended. Call it on the thread that renders before it uses the device
    // itself, or releases what such a frame borrows.
    internal mtd finishFrames()
    {
        for index in .frameSlots.count
        {
            .finishFrame(ref .frameSlots[(.frameSlot + 1 + index) % .frameSlots.count])
        }
    }

    // Reports whether a frame of the renderer's own view is still in flight.
    internal mtd const hasFrameInFlight()->bool
    {
        for slot in .frameSlots where slot.pending
        {
            return true
        }

        return false
    }
}

internal impl Renderer
{
    // Geometry usage captured before the current frame started recording. Admission
    // uses this sample to reject work without observing live streaming counters.
    mtd const pendingMeshMemory()->struct {budget, resident: u64}
    {
        let slot = ref .frameSlots[.frameSlot]
        if not slot.pending
        {
            return {0, Swag.U64.Max}
        }

        let resident = slot.residentMeshSample.loadAcquire()
        if resident == Swag.U64.Max
        {
            return {0, Swag.U64.Max}
        }

        return {.meshBudgetSet ? .meshMemoryBudget : slot.meshBudgetSample, resident}
    }

    func scheduleCamera(jobs: FrameJobs, world: *const RenderWorld, request: *const RenderView, state: *RenderViewState, frame: *CameraFrame, items: *Array!{DrawItem}, features: *const DeviceFeatures, lighting: bool, viewCount: u64, filter: CullFilter, cameraPrepared = false, sceneReady: Threading.TaskNode = {}, device: maybe IDevice = null)->Threading.TaskNode
        where result from jobs
        where frame.clusterSeeds keeps filter
        where ends any Threading.TaskGraph
        where ends any Threading.TaskGraphNode
    {
        let body = func|request, state, frame, features, lighting, device, followScene = sceneReady.isValid()|(_: Threading.TaskJob) fail
        {
            let profiler = ref state.frameProfiler
            let mark     = profiler.beginJob("camera setup")
            defer profiler.endJob(mark)
            if followScene
            {
                // A scene upload may have restarted this view's histories and jitter sequence.
                frame.follow(state)
            }

            try frame.prepare(request.camera, ref request.settings, deref features, lighting, request.explicitCamera, device, water: request.waterBodies.count != 0)
        }

        let seconds = cast(f32, request.waterTime)
        frame.materialTime = Math.isFinite(seconds) ? seconds : 0
        frame.gpuCulling   = filter.active
        frame.gpuClusters  = filter.clusters
        frame.clusterSeeds = filter.seeds
        let cull = state.culling.schedule(jobs, world, ref frame.planes, items, ref state.frameProfiler, viewCount, filter)
        if not cameraPrepared
        {
            let useWorkers = viewCount > 1 or world.slotCount() >= RenderWorld.CullBatch * 2
            let prepare    = useWorkers ? jobs.pool(body) : jobs.caller(body)
            if sceneReady.isValid()
            {
                jobs.precede(sceneReady, prepare)
            }

            jobs.precede(prepare, cull)
        }

        return cull
    }

    // The draw table contains world transforms, so one upload serves every view of the frame. The
    // frame writes table `table` of the renderer, and the frames that follow use it too. With
    // `culling`, a view culls on the GPU and the table writes what it reads. With `clusters`,
    // a view needs the CPU culling mirror for its GPU cluster cut even without instance culling.
    mtd scheduleDrawTable(jobs: FrameJobs, world: *const RenderWorld, profiler: *FrameProfiler, table: u32, culling, clusters: bool)->Threading.TaskNode
        where result from jobs
        where ends any Threading.TaskGraph
        where ends any Threading.TaskGraphNode
    {
        let renderer = me
        return jobs.device(func|renderer, world, profiler, table, culling, clusters|(_) fail
        {
            let mark = profiler.beginJob("draw table upload")
            defer profiler.endJob(mark)
            renderer.drawTableSlot = table
            try renderer.uploadDrawTable(world, culling, profiler, mark, clusters)
        })
    }

    mtd const needsLightingBounds(settings: *const RenderSettings, hasLights: bool)->bool
    {
        return .lighting and
               not settings.isNeutral() and
               (settings.globalIllumination.enabled or (settings.shadows.enabled and (hasLights or settings.solarSky.enabled or settings.environmentIntensity > 0)))
    }

    // Probes and shadows enclose the live instances, including moved and deformed meshes. An
    // empty world, or one whose lights the settings do not shadow, leaves `bounds` empty.
    mtd scheduleLightingBounds(jobs: FrameJobs, world: *const RenderWorld, settings: *const RenderSettings, bounds: *Bounds, profiler: *FrameProfiler)->Threading.TaskNode
        where result from jobs
        where ends any Threading.TaskGraph
        where ends any Threading.TaskGraphNode
    {
        let renderer = me
        let work     = func|renderer, world, settings, bounds, profiler|(_: Threading.TaskJob) fail
        {
            if not world.instanceCount() or not renderer.needsLightingBounds(settings, world.lightCount() != 0)
            {
                return
            }

            let mark = profiler.beginJob("lighting bounds")
            deref bounds = renderer.worldBounds.of(world)
            profiler.endJob(mark)
        }

        return world.slotCount() >= RenderWorld.CullBatch ? jobs.pool(work) : jobs.caller(work)
    }

    // Begins the preparation of a view: its frame record, what its probes and shadows enclose, the
    // camera of its light grid and the retention of its shadow views, leaving in `viewPreparation`
    // what the jobs of the preparation read. It reads the settings, and writes nothing the passes
    // of the frame before read.
    mtd beginPreparation(world: *const RenderWorld, cameraFrame: *const CameraFrame, bounds: maybe *const Bounds)
    {
        let preparing = .frameProfiler.beginJob("Prepare camera and lighting")
        defer .frameProfiler.endJob(preparing)

        let neutral = .settings.isNeutral()
        let eye     = cameraFrame.eye

        // The headlight comes from above and to the left of the viewer, wherever it stands.
        let forward = cameraFrame.forward
        let right   = cameraFrame.right
        let up      = right.cross(forward)
        let toLight = (up * 0.7 - right * 0.4 - forward * 0.6).normalized()

        let prepared = ref .viewPreparation
        deref prepared = {}
        prepared.drawPages = DrawTable.requiresPages(world.slotCount(), .device.features().maxStorageBufferBytes)
        let frame = ref prepared.frame
        frame.viewProjection        = columnsOf(cameraFrame.viewProjection)
        frame.inverseViewProjection = columnsOf(cameraFrame.viewProjection.inverted())
        frame.cameraPosition        = [eye.x, eye.y, eye.z, 1]
        frame.materialTime          = cameraFrame.materialTime
        frame.lens                  = [cameraFrame.lens.x, cameraFrame.lens.y, 0, 0]
        frame.lightDirection        = [toLight.x, toLight.y, toLight.z, .settings.mode == .DirectLightUntextured ? 1_f32 : 0_f32]
        frame.lightColor            = [.settings.headlight, .settings.headlight, .settings.headlight, 1]
        let exposure = neutral ? 1_f32 : .settings.exposure.scale
        frame.exposure = [exposure, neutral ? 1_f32 : 0_f32, exposure > 0 ? 1 / exposure : 0, .settings.screenSpace.debugView == .Clusters ? 1_f32 : 0_f32]

        prepared.lightingBounds = bounds ? deref bounds : Bounds{}
        prepared.lightView = {view: cameraFrame.view, projection: cameraFrame.projection, nearPlane: cameraFrame.nearPlane,
                              farPlane: cameraFrame.farPlane, width: cameraFrame.width, height: cameraFrame.height,
                              exposure: .settings.exposure.scale}

        prepared.fogShadows = cameraFrame.screenSpace and
                              not neutral and
                              .settings.volumetricFog.enabled and
                              .device.features().volumeTextures

        // The shadow views draw their masked casters without the frame's texture bias. Those whose
        // casters the streaming changed are drawn again ([[retainSettledShadows]]).
        let upscaleBias = cameraFrame.temporalUpscaling ? Math.log2(cast(f32, cameraFrame.width) / cameraFrame.outputWidth) : 0
        prepared.mipBias         = upscaleBias + .settings.textures.mipBias
        prepared.streamingMeshes = .meshStreaming and .meshStreaming.active.items.count != 0
        if not .activeView.isValid()
        {
            // The frame now holds its final world. Compare it to the atlas before choosing this
            // frame's shadow draws, including when a hand-off switched the world being drawn.
            .shadows.retainStaticWorld(world, .retainShadowAtlas)
        }

        prepared.retainShadows = .shadows.retainsStaticWorld
    }

    // Prepares the environment, the probe volume and the screen-space view of a view whose
    // preparation began, once the frame before has completed: the passes of that frame read them.
    mtd beginView(world: *const RenderWorld, cameraFrame: *const CameraFrame) fail
        where ends .environments
        where ends any Environment
    {
        if let device = .deferredPipelines
        {
            if .awaitsInstanceCulling(ref .settings)
            {
                .adoptInstanceCullPipelines(device)
            }

            if .settings.gpuOcclusion and (cameraFrame.gpuCulling or .settings.meshShaders)
            {
                .adoptOcclusionPyramid(device)
            }
        }

        if .viewState.worldLifetime != world.lifetime
        {
            .viewState.restart()
            .graph.resetHistories()
            .viewState.worldLifetime = world.lifetime
        }

        scope
        {
            let environment = .frameProfiler.beginJob("Prepare frame environment")
            defer .frameProfiler.endJob(environment)
            try .prepareFrameEnvironment(world)
        }

        // The scene passes run at the render size; the upscaler brings their result to the output
        // size, the target's, where the passes after it work (std.prism.034).
        .dynamicResolution = cameraFrame.resolution
        .viewState.fogTile = cameraFrame.fogGrid.tile
        .measuredFrame     = cameraFrame.measuredFrame

        let prepared = ref .viewPreparation
        let eye      = prepared.frame.cameraPosition
        .temporal.followCamera(cameraFrame)
        if .temporal.finished and .temporal.meshWindRevision != world.meshWindRevision
        {
            .temporal.reset()
        }

        prepared.frame.wind         = world.windSample().values
        prepared.frame.previousMaterialTime = .temporal.finished ? .temporal.materialTime : prepared.frame.materialTime
        prepared.frame.previousWind = .temporal.finished ? .temporal.wind : prepared.frame.wind
        if not .settings.isNeutral()
        {
            let probes = .frameProfiler.beginJob("Prepare light probes")
            defer .frameProfiler.endJob(probes)
            try .prepareGlobalIllumination()
        }

        if cameraFrame.usesGBuffer()
        {
            let screen = .frameProfiler.beginJob("Update screen-space view buffers")
            defer .frameProfiler.endJob(screen)
            let publication = imagePublicationWords(.imagePublication)
            let previous    = .temporal.finished ? .temporal.imagePublication : publication
            prepared.frame.imagePublications = [previous.x, previous.y, publication.x, publication.y]
            .temporal.beginProjected(cameraFrame.outputProjection,
                                     cameraFrame.width,
                                     cameraFrame.height,
                                     cameraFrame.outputWidth,
                                     cameraFrame.outputHeight,
                                     .settings.exposure.scale,
                                     cameraFrame.jitter,
                                     cameraFrame.jitterPhases,
                                     cameraFrame.lens,
                                     projectionShift(cameraFrame.projection))
            prepared.frame.lens.z = .temporal.previousLens.x
            prepared.frame.lens.w = .temporal.previousLens.y
            try .screenSpace.prepare(.device)
            try .screenSpace.writeView(.device, ref .temporal, matrixOf(prepared.frame.viewProjection), cameraFrame.view, cameraFrame.projection, {eye.x, eye.y, eye.z})
        }
        else
        {
            .temporal.reset()
        }
    }

    // Returns the passes of the view about to be drawn, those of the view before forgotten.
    //
    // The previous view's recorders have completed. Reuse the array storage and clear the
    // per-view state, whose passes hold references to the previous world and frame.
    mtd resetViewPasses()->*ViewPasses
        where ends any ViewPasses.movingPages.draws
    {
        var result = .viewPasses
        if result
        {
            result.storage.clear()
            Swag.drop(ref result.state)
            Memory.clear(cast([*] void, ref result.state), #sizeof(ViewPassState))
            return result
        }

        result = cast(*ViewPasses, Memory.alloc(#sizeof(ViewPasses), alignment: #alignof(ViewPasses)))
        Memory.clear(cast([*] void, result), #sizeof(ViewPasses))
        .viewPasses = result
        return result
    }

    // Ends the frame of a view whose passes are submitted.
    mtd finishView(world: *const RenderWorld, tracing: bool, keepsTemporal: bool, poseUpload, proxyPublication: u64,
                   simulationTick: SimulationTick, frameRequest: u64)
    {
        if .gpuCulling.cutDeclared or .gpuCulling.instanceDeclared
        {
            var graphics: SubmitTicket
            for ticket in .graph.submissions() where ticket.queue == .Graphics
            {
                graphics = ticket
            }

            .recordClusterDemandSubmission(graphics)
            .recordInstanceDemandSubmission(graphics)
            let culling = ref .gpuCulling
            if culling.instanceSecond and culling.secondPass.occlusionReadback.isValid()
            {
                culling.buffers[culling.current].occlusionTicket = graphics
            }
        }

        if tracing and .rayScene.frame.hasTop()
        {
            .rayStructures.submitted()
            if let vulkan = .deferredPipelines where .rayStructures.cook.save
            {
                if let cache = .cookCache
                {
                    catch .rayStructures.publishAccelerationCook(vulkan, ref .rayScene, cache)
                }
            }
        }

        let hosted = .viewBatch.owner.isValid()
        let serial = hosted ? .acceptedViewSerial : 0
        .frameProfiler.endFrame(.device, .graph.submissions(), serial, simulationTick, frameRequest, world.originRevision)
        .previousPoseUpload = poseUpload
        if keepsTemporal
        {
            .temporal.finish(world)
            .temporal.materialTime = .viewPreparation.frame.materialTime
            .temporal.wind = .viewPreparation.frame.wind
            .temporal.meshWindRevision = world.meshWindRevision
            .temporal.imagePublication = .viewPreparation.frame.imagePublications.zw
            .temporal.proxyPublication = proxyPublication
        }

        // Finish a submitted host view in the same job, even if the host cancelled the graph.
        if hosted
        {
            .leaveView(false)
            .viewBatch.submitted += 1
        }
    }

    mtd beginViewFrame()->u32 fail
    {
        if .sharedViewFrame
        {
            return .frames.slot()
        }

        if not .imageStreaming and not .meshStreaming and not .rayScene.uploaded
        {
            .deviceMemory = .device.memoryStatus()
        }

        return try .frames.begin(.device)
    }

    mtd beginViewGraph()
    {
        if not .activeView.isValid()
        {
            .graph.advancePool()
        }

        .graph.beginView()
    }

    mtd executeViewGraph(recorders: [..] const IRenderPass, profiler: maybe *FrameProfiler, feedback: maybe *StreamingDepthSlot = null, marks = VirtualShadowMaps.NoSlot,
                         virtualFeedback: maybe *Streaming.VirtualTextureFeedbackSlot = null, frameRequest = 0_u64) fail
        where .graph keeps profiler
        where ends .graph
    {
        let pieces = try .beginViewExecution(recorders, profiler)
        .graph.recordPieces(pieces, recorders)
        try .endViewExecution(recorders, feedback, marks, virtualFeedback: virtualFeedback, frameRequest: frameRequest)
    }

    // Compiles the declared graph of a view and returns the pieces of its passes to record
    // ([[RenderGraph.beginExecution]]); [[Prism.Renderer.endViewExecution]] submits them.
    mtd beginViewExecution(recorders: [..] const IRenderPass, profiler: maybe *FrameProfiler, workers = 0_u32)->u64 fail
        where .graph keeps profiler
        where ends .graph
    {
        .graph.profiler = profiler
        defer #fail
        {
            .graph.profiler = null
            .graph.release(.device)
        }

        return try .graph.beginExecution(.device, recorders, workers)
    }

    // Submits the recorded passes of a view, and tracks the tickets of its submissions. `marks` is
    // the frame slot of the virtual shadow maps of the view, `VirtualShadowMaps.NoSlot` for none.
    mtd endViewExecution(recorders: [..] const IRenderPass, feedback: maybe *StreamingDepthSlot = null, marks = VirtualShadowMaps.NoSlot, submission: maybe *ViewSubmission = null,
                         virtualFeedback: maybe *Streaming.VirtualTextureFeedbackSlot = null, frameRequest = 0_u64) fail
        where ends .graph
    {
        var published = false
        defer
        {
            .graph.profiler = null
            var graphics: SubmitTicket
            for ticket in .graph.submissions()
            {
                .frames.track(ticket)
                .trackVirtualTextureUse(ticket)
                if submission
                {
                    submission.tickets[cast(u32, ticket.queue)] = ticket
                }

                if ticket.queue == .Graphics
                {
                    graphics = ticket
                }

                if feedback and ticket.queue == .Graphics
                {
                    feedback.ticket    = ticket
                    feedback.published = published
                }
            }

            if virtualFeedback
            {
                virtualFeedback.submit(.graph.submissions(), published)
            }

            .shadows.virtual.submitted(marks, graphics, published)
        }

        defer #fail .graph.release(.device)
        let trace = Gpu.SubmitTraceContext{requestSerial: frameRequest,
                                           renderSerial: .activeView.isValid() ? .acceptedViewSerial : 0}
        try .graph.endExecution(.device, recorders, trace)
        published = true
        if submission
        {
            submission.status = .Submitted
        }
    }
}

private impl Renderer
{
    // Builds and runs the graph of a frame in the next frame slot. With `prepareWorld`, the graph
    // opens with it, and every job that reads `world` waits for it: those jobs read the counts of
    // the world when they run, not when the graph is built. With `prepareScene`, the graph opens
    // with it too, on the device thread, and every other job waits for both.
    //
    // The jobs that do not use the device (world update, camera, culling, lighting bounds) read
    // and write only the frame's slot, so they run while the frame before is still drawn. A job
    // on the calling thread then completes that frame and hands this frame its settings; the jobs
    // that use what the frame before also uses (streaming, the environment, the probe volume, the
    // traced scene's tables and the passes) start after it. See [[Prism.Renderer.renderPrepared]]
    // for `completed`.
    //
    // The preparation of the draws, the light grid and the shadow views writes only the lists the
    // renderer hands to the passes of a frame once they are declared ([[Renderer.holdDraws]]), and
    // the draw table, the deformation and the material table of the frame go to tables of its
    // slot ([[Renderer.drawTableSlot]]). When the frame before is in flight with the same settings,
    // and nothing streams, they start as soon as that frame has declared its passes, with the
    // placement of the traced scene's instances, so they run while those passes record and submit;
    // otherwise they work from the resources admitted at the frame boundary.
    mtd renderFrame(world: *const RenderWorld, request: RenderView, desc: TargetDesc, picking = false,
                    prepareWorld: maybe func||(Threading.TaskJob) fail = null, completed: maybe func||(maybe any) = null,
                    prepareScene: maybe func||(Threading.TaskJob) fail = null, viewDemandOnly = false,
                    preparedTick: maybe *const SimulationTick = null) fail
    {
        let overlapped = completed != null and .deviceThread != null and not picking
        if not overlapped or prepareScene
        {
            .finishFrames()
        }

        // The frame still recording owns its bindings until handover. Continuous
        // requests need an admission step there even if the idle poll never runs.
        let inFlight = .hasFrameInFlight()
        let serviceAfterHandover = inFlight and (.meshStreaming or .imageStreaming or .reflectionCaptureSources.pending)
        if not prepareScene and
           not inFlight and
           (.hasStreamingDemand() or
            .streamingNeedsService() or
            (not picking and .awaitsInstanceCulling(ref request.settings)))
        {
            discard try .advanceStreaming(ref .frameProfiler, viewDemandOnly)
        }

        let previous = ref .frameSlots[.frameSlot]
        .frameSlot = (.frameSlot + 1) % cast(u32, .frameSlots.count)
        let slot = ref .frameSlots[.frameSlot]
        .finishFrame(slot)

        let profiler = ref .frameProfiler
        let planning = profiler.beginJob("Build frame task graph")
        slot.overlays.clear()
        slot.overlays.add(request.overlays)
        slot.request          = request
        slot.request.overlays = slot.overlays.toSlice()
        slot.camera           = {outputWidth: desc.width, outputHeight: desc.height}
        slot.features         = .device.features()
        slot.bounds           = {}
        slot.completed        = completed
        slot.dropShadows      = .dropRetainedShadows
        slot.renewShadows     = .renewRetainedShadows
        slot.residentMeshSample.store(Swag.U64.Max)
        // While a frame owns the streamer, use only its observation at a safe boundary.
        // A scene job may change the catalog before that frame makes a new observation.
        slot.streamingIdle.reset()
        let streamingIdle = not prepareScene and (inFlight ? previous.streamingIdle.isRaised() : .streamingAllowsOverlap(ref request.settings))
        if streamingIdle
        {
            discard slot.streamingIdle.raise()
        }
        slot.early            = overlapped and previous.pending and streamingIdle and .preparesEarly(ref slot.request.settings)
        slot.table            = slot.early ? 1 - previous.table : previous.table
        .dropRetainedShadows  = false
        .renewRetainedShadows = false
        slot.declared.reset()
        if previous.pending
        {
            // Under fixed pacing, the time the frames took never changes what the next one draws.
            let measured = .fixedFrameSeconds > 0 ? FrameMeasure{} : .lastMeasure
            slot.camera.followFrame(ref previous.camera, .requestedScale, measured)
        }
        else if not prepareScene
        {
            slot.camera.follow(ref .viewState)
        }

        let jobs     = FrameJobs{graph: ref slot.jobs, executor: .deviceThread}
        let graph    = ref slot.jobs
        let renderer = me
        let input    = ref slot.request
        let frame    = ref slot.camera

        // A small world is prepared on the calling thread, which would wait for a worker anyway,
        // beside what the scene asks of the device.
        var worldReady, sceneReady: Threading.TaskNode
        if prepareWorld
        {
            worldReady = world.slotCount() >= RenderWorld.CullBatch ? graph.add(prepareWorld) : graph.addCaller(prepareWorld)
        }

        if prepareScene
        {
            sceneReady = jobs.device(prepareScene)
        }

        // Once its pages go to the pool, the instance culling may seed the camera's cuts. The
        // seeds come from the frame before once it is done; from the frame before it, which this
        // slot held, while it is not; decided here when they are older than the scene.
        .poolClusterPages = .poolClusterPages or .cullFilter(ref input.settings, picking, world.slotCount()).clusters
        var seeding: *const ClusterSeedSet = ref slot.seeds
        if not previous.pending or previous.jobs.isDone()
        {
            seeding = ref previous.seeds
            if not previous.seeds.built or previous.seeds.source != .cullRevision
            {
                .refreshClusterSeeds(ref slot.seeds, ref previous.seeds, ref input.settings)
                seeding = ref slot.seeds
            }
        }

        let filter = .cullFilter(ref input.settings, picking, world.slotCount(), seeding)
        let cull   = scheduleCamera(jobs, world, input, ref .viewState, frame, ref slot.culled, ref slot.features, .lighting, 1, filter, sceneReady: sceneReady, device: .device)
        var lightingBounds: Threading.TaskNode
        if .needsLightingBounds(ref input.settings, true)
        {
            lightingBounds = .scheduleLightingBounds(jobs, world, ref input.settings, ref slot.bounds, profiler)
        }

        // The preparation of the frame's draws begins once the frame before has declared its
        // passes: on the calling thread, which waits for that, when it may run beside them.
        let beginPreparation = func|renderer, world, previous, slot, frame|(_: Threading.TaskJob) fail
        {
            if slot.early
            {
                let waiting = renderer.frameProfiler.beginWait("previous passes")
                Swag.waitUntilWork(func|previous|()->bool => previous.declared.isRaised() or previous.jobs.isDone())
                renderer.frameProfiler.endJob(waiting)
                swap(ref renderer.drawItems, ref slot.culled)
            }

            if slot.dropShadows
            {
                renderer.shadows.dropsViews = true
            }

            if slot.renewShadows
            {
                renderer.shadows.renewsViews = true
            }

            renderer.beginPreparation(world, frame, ref slot.bounds)
        }

        let begin = slot.early ? graph.addCaller(beginPreparation) : jobs.device(beginPreparation)

        // Finish the previous frame before reusing its state. A terminal device error stops the
        // dependent jobs of this frame before drawing.
        let handover = graph.addCaller(func|renderer, previous, slot, preparedTick|(_) fail
        {
            let failure = renderer.finishFrame(previous)
            if let error = failure.value() where Gpu.isDeviceLoss(error)
            {
                try failure.raise()
            }

            if preparedTick
            {
                slot.request.simulationTick = deref preparedTick
            }

            renderer.takeFrameSlot(slot)
        })

        let prepare = jobs.device(func|renderer, world, input, frame, slot, profiler, picking, serviceAfterHandover, viewDemandOnly|(_) fail
        {
            if serviceAfterHandover and (renderer.hasStreamingDemand() or renderer.streamingNeedsService())
            {
                try renderer.publishStreaming(profiler, viewDemandOnly)
            }

            if not picking and input.settings.virtualTextureStreaming
            {
                try renderer.admitVirtualBaseColorPages(Swag.makeSlice(input, 1), Swag.makeSlice(frame, 1))
            }

            scope
            {
                let requesting = profiler.beginJob("Request visible assets")
                defer profiler.endJob(requesting)
                renderer.requestVisibleAssets(world, Swag.makeSlice(input, 1), Swag.makeSlice(frame, 1), profiler)
            }

            if not slot.streamingIdle.isRaised() and renderer.streamingAllowsOverlap(ref input.settings)
            {
                discard slot.streamingIdle.raise()
            }

            if picking
            {
                try renderer.preparePickingTarget(frame.outputWidth, frame.outputHeight)
            }
        })
        let table    = .scheduleDrawTable(jobs, world, profiler, slot.table, filter.active, filter.clusters)
        let prepared = .scheduleViewPreparation(jobs, world, input, frame, picking, filter.active, table)
        let view     = jobs.device(func|renderer, world, frame|(_) fail { try renderer.beginView(world, frame) })
        let uploads  = .scheduleViewUploads(jobs, world, frame, prepared, slot.early)
        let draw     = jobs.device(func|renderer, world, input, frame, slot, picking|(job) fail
        {
            defer #fail
            {
                renderer.shadows.dropsViews = true
                renderer.shadows.virtual.invalidateDrawn()
            }

            slot.meshBudgetSample = renderer.meshMemoryBudget
            slot.residentMeshSample.storeRelease(renderer.meshResidentBytes())
            let pickingTarget = picking ? renderer.pickingTarget : TargetHandle{}
            try renderer.drawView(job, world, input, frame, pickingTarget)
            renderer.holdDraws(slot)
        })

        // The frame's draws determine the seeds for later visibility queries.
        let seeds = graph.add(func|renderer, slot, frame|(_)
        {
            renderer.refreshClusterSeeds(ref slot.seeds, frame.clusterSeeds, ref slot.request.settings)
        })

        jobs.precede(cull, begin)
        jobs.precede(cull, handover)
        jobs.precede(handover, prepare)
        jobs.precede(prepare, view)
        jobs.precede(table, view)
        jobs.precede(begin, view)
        jobs.precede(view, draw)
        jobs.precede(draw, seeds)
        jobs.precede(uploads.trace, draw)
        jobs.precede(prepared.sort, draw)
        jobs.precede(table, uploads.uploads)
        jobs.precede(begin, uploads.places)
        jobs.precede(view, uploads.trace)
        for node in prepared.first where node.isValid()
        {
            jobs.precede(begin, node)
        }

        // Early, the environment and the screen-space view of the frame wait for the preparation,
        // which reads those of the frame before, the same with the same settings. Late, the
        // preparation follows them.
        if slot.early
        {
            jobs.precede(begin, handover)
            jobs.precede(begin, table)
            if filter.active and input.settings.visibilityBuffer and .deferredPipelines
            {
                jobs.precede(table, prepared.draws)
            }

            if prepared.tracedShadowPlan.isValid()
            {
                // Shadow planning follows tracing, which needs the environment of this view.
                for node in prepared.first
                {
                    jobs.precede(node, view)
                }
            }
            else
            {
                jobs.precede(prepared.lists, view)
                jobs.precede(prepared.sort, view)
            }
        }
        else
        {
            jobs.precede(prepare, table)
            jobs.precede(table, begin)
            for node in prepared.first where node.isValid()
            {
                jobs.precede(view, node)
            }
        }

        if lightingBounds.isValid()
        {
            jobs.precede(lightingBounds, begin)
            jobs.precede(lightingBounds, handover)
        }

        for ready in [worldReady, sceneReady] where ready.isValid()
        {
            jobs.precede(ready, cull)
            jobs.precede(ready, handover)
            if lightingBounds.isValid()
            {
                jobs.precede(ready, lightingBounds)
            }
        }

        slot.pending = true
        profiler.endJob(planning)
        graph.start()
        if overlapped
        {
            graph.waitFor(handover, helpPool: false)
            return
        }

        if completed
        {
            .finishFrame(slot)
            return
        }

        try .joinFrame(slot)
    }

    // Checks the streaming controllers only at a frame boundary.
    mtd streamingAllowsOverlap(settings: *const RenderSettings)->bool
    {
        // Publishing a virtual page at handover can invalidate the shadow and material preparation.
        if settings.virtualTextureStreaming and .canStreamVirtualBaseColor()
        {
            return false
        }

        return (not .meshStreaming and not .imageStreaming) or (not .hasStreamingDemand() and not .streamingNeedsService())
    }

    // Reports whether the preparation of a frame with `settings` may run beside the recording of
    // the frame before: when that frame's settings, environment, probe volume and screen-space
    // view, which the preparation reads, are those this frame would have; when nothing streams,
    // since streaming changes the levels and the lists the preparation reads once the frame before
    // has completed; and when no caster filters light, since the shadow views of the preparation
    // would resize the transmission targets the frame before draws.
    mtd const preparesEarly(settings: *const RenderSettings)->bool
    {
        return not .thinShadows and
               Memory.compare(cast([*] const void, settings), cast([*] const void, ref .settings), #sizeof(RenderSettings)) == 0
    }

    // Hands the jobs of the frame of `slot` its settings, and its culled draws when its
    // preparation follows the frame before, once that frame has completed.
    mtd takeFrameSlot(slot: *FrameSlot)
    {
        // Early preparation already reads these same settings on worker threads.
        if not slot.early
        {
            swap(ref .drawItems, ref slot.culled)
            .settings = slot.request.settings
            .applyLevelOfDetail()
        }
    }

    // Moves the lists of the draws whose passes were just declared into `slot`, where the passes
    // read them while they record ([[Renderer.recordedDraws]]), and lets the next frame prepare
    // into the renderer's lists meanwhile.
    mtd holdDraws(slot: *FrameSlot)
    {
        swap(ref .drawItems, ref slot.items)
        swap(ref .drawPipelines, ref slot.pipelines)
        swap(ref .casterDraws, ref slot.casterDraws)
        swap(ref .drawKeys, ref slot.keys)
        swap(ref .opaqueRuns, ref slot.opaqueRuns)
        swap(ref .transparentKeys, ref slot.transparentKeys)
        if slot.shadowKeys.count < .shadows.views.count * 3
        {
            slot.shadowKeys.resize(.shadows.views.count * 3)
        }

        for ref view, index in .shadows.views
        {
            swap(ref view.keys, ref slot.shadowKeys[index * 3])
            swap(ref view.filterKeys, ref slot.shadowKeys[index * 3 + 1])
            swap(ref view.dynamicKeys, ref slot.shadowKeys[index * 3 + 2])
        }

        discard slot.declared.raise()
    }

    // Waits for the frame of `slot`, raises the first error of its jobs, and makes the slot free.
    mtd joinFrame(slot: *FrameSlot) fail
    {
        slot.pending = false
        defer
        {
            slot.jobs.reset()
            .lastMeasure = FrameMeasure.of(ref .frameProfiler)
        }

        defer #fail
        {
            // A job the draw spawned may have failed after the draw itself returned.
            .frameProfiler.abandonFrame()
            .shadows.dropsViews = true
            .shadows.virtual.invalidateDrawn()
        }

        try slot.jobs.join(helpPool: not .deviceThread)
    }

    // Waits for the frame of `slot` when it is in flight, then tells its owner how it ended.
    #[Swag.Discardable]
    mtd finishFrame(slot: *FrameSlot)->Swag.Error
    {
        if not slot.pending
        {
            return {}
        }

        var failure: Swag.Error
        catch .joinFrame(slot) into failure
        if let completed = slot.completed
        {
            slot.completed = null
            completed(failure.value())
        }

        return failure
    }

    mtd preparePickingTarget(width, height: u32) fail
    {
        if width == .pickingSize.width and height == .pickingSize.height
        {
            return
        }

        let next = try .device.createTarget({width: width, height: height, format: .Rgba32Float})
        .device.destroyTarget(.pickingTarget)
        .pickingTarget = next
        .pickingSize   = {width, height}
    }
}
