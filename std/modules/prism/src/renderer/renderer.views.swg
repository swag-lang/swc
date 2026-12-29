#global public

using Core, Core.Math

impl Renderer
{
    // Creates a view that keeps its rendering history between calls to [[Prism.Renderer.renderViews]].
    //
    // The renderer owns the history until [[Prism.Renderer.destroyView]] or its own destruction.
    // The view borrows a target and other inputs separately for each draw.
    mtd createView()->RenderViewHandle
        where ends .views
    {
        let state = Memory.new!{RenderViewState}()
        deref state = RenderViewState.create()
        state.setFixedFrame(.fixedFrameSeconds)
        state.levelFades.duration   = .levelFades.duration
        state.levelFades.unit       = .levelFades.unit
        state.levelFades.hysteresis = .levelFades.hysteresis
        let generation = Atomic.add(ref g_ViewGeneration, 1)
        for ref slot, index in .views where not slot.state
        {
            deref slot = {state, generation}
            return {cast(u32, index + 1), generation}
        }

        .views.add(RenderViewSlot{state, generation})
        return {cast(u32, .views.count), generation}
    }

    // Releases a view's rendering history. Its caller-owned targets remain available.
    //
    // Repeated destruction of the same handle has no effect.
    mtd destroyView(view: RenderViewHandle)
    {
        .finishFrames()

        if let state = .stateOf(view)
        {
            .releaseViewState(state)
            Memory.delete(state)
            let slot = ref .views[view.slot - 1]
            slot.state = null
        }
    }

    // Restarts a view's temporal effects and LOD transitions, for example after a camera cut.
    //
    // Fails when the handle is invalid or no longer live.
    mtd resetView(view: RenderViewHandle) fail
    {
        .finishFrames()

        let state = .stateOf(view)
        if not state
        {
            fail Errors.BadParameterError{"the renderer does not own this view"}
        }

        state.restart()
    }

    // Returns the last completed timings of a logical view, or null for a stale handle.
    //
    // The returned statistics are borrowed until the renderer next draws that view or destroys it.
    mtd const frameStats(view: RenderViewHandle)->maybe *const FrameStats
    {
        let state = .stateOf(view)
        return state ? state.frameProfiler.frameStats() : null
    }

    // Renders several cameras of the same world in submission order, using one streaming budget.
    //
    // The cameras in this batch set streaming priorities together before any view draws.
    // Each draw uses a distinct live view and a distinct target. Give a producer before its
    // consumers when a view samples another view from this batch. For feedback, use a
    // separate source containing a previous frame. Input slices are borrowed only during this
    // call. An empty batch does nothing. If supplied, `submissions` holds one entry per view
    // in the same order and is reset at the start of the call. The entry receives a serial
    // when the renderer accepts the view and a final submission status before this call returns.
    // [[Prism.ViewSubmission.pollReady]] checks its output. [[Prism.ViewSubmission.waitForUses]]
    // also retires work issued before a failed view, so the caller can reuse its targets.
    // Batch validation checks whether visible transmissive surfaces can supply the pane depth
    // required by any GPU particles in their view.
    mtd renderViews(world: *const RenderWorld, views: [..] const RenderView, submissions: [..] ViewSubmission = []) fail
    {
        for ref submission in submissions
        {
            deref submission = {}
        }

        if submissions.count and submissions.count != views.count
        {
            fail Errors.BadParameterError{"a view submission report needs one entry per requested view"}
        }

        .finishFrames()

        if not views.count
        {
            return
        }

        let features = .device.features()
        try .validateViews(views, features)
        let settings = .settings
        defer
        {
            .settings        = settings
            .sharedViewFrame = false
            for _, descriptor in .viewDescriptors
            {
                .device.destroyDescriptor(descriptor)
            }

            .viewDescriptors.clear()
        }

        try .prepareViewDescriptors(views)
        let renderer    = me
        let jobs        = ref .frameJobs
        let profiler    = ref (unwrap .stateOf(views[0].view)).frameProfiler
        var cullPending = false
        for ref view in views where .awaitsInstanceCulling(ref view.settings)
        {
            cullPending = true
            break
        }

        if .hasStreamingDemand() or .streamingNeedsService() or cullPending
        {
            discard try .advanceStreaming(profiler, true)
        }

        let prepare = .addDeviceJob(jobs, func|renderer, world, views, profiler|(_) fail
        {
            renderer.requestVisibleAssets(world, views, renderer.cameraFrames.toSlice(), profiler)
            renderer.graph.advancePool()
            try renderer.beginViewBatch(views)
        })
        let needsDemand = .hasStreamingDemand()
        let worldSlots  = world.slotCount()
        var culling     = false
        var seeding: maybe *const ClusterSeedSet
        for view in views
        {
            let filter = .cullFilter(ref view.settings, false, worldSlots)
            culling = culling or filter.active
            if filter.clusters and not seeding
            {
                // Once its pages go to the pool, instance culling may seed this view's cut
                // (std.prism.098). Decide the seeds before the batch streams.
                .poolClusterPages = true
                .refreshClusterSeeds(ref .batchSeeds, ref .batchSeeds, ref view.settings)
                seeding = ref .batchSeeds
            }
        }

        var particlesReady: Threading.TaskNode
        for request, index in views where request.gpuParticles and request.gpuParticles.initialized
        {
            if gpuParticleRegion(request.gpuParticles, ref .cameraFrames[index]).isEmpty()
            {
                continue
            }

            // Use the cameras' culled draws and the primitive keys that also select the draw pipelines.
            // Every view waits for this check so an incompatible consumer leaves its producers untouched.
            particlesReady = .addDeviceJob(jobs, func|renderer, views, sampledDepth = features.sampledDepth|(_) fail
            {
                for particleView, viewIndex in views where particleView.gpuParticles and particleView.gpuParticles.initialized
                {
                    if not gpuParticleRegion(particleView.gpuParticles, ref renderer.cameraFrames[viewIndex]).isEmpty()
                    {
                        let state = unwrap renderer.stateOf(particleView.view)
                        try renderer.validateGpuParticlePanes(state.drawItems.toSlice(), sampledDepth)
                    }
                }
            })
            .frameJobs.precede(prepare, particlesReady)
            break
        }

        var previous = .scheduleDrawTable(jobs, world, profiler, .drawTableSlot, culling)
        .frameJobs.precede(prepare, previous)
        if particlesReady.isValid()
        {
            .frameJobs.precede(particlesReady, previous)
        }

        var submitted    = 0_u64
        var bounds:         Bounds
        var lightingBounds: Threading.TaskNode
        let hasLights    = world.lightCount() != 0
        let hasInstances = world.instanceCount() != 0
        for request, index in views
        {
            let state = unwrap .stateOf(request.view)
            let input = ref views[index]
            var region: maybe *const Bounds
            if hasInstances and .needsLightingBounds(ref input.settings, hasLights)
            {
                if not lightingBounds.isValid()
                {
                    lightingBounds = .scheduleLightingBounds(jobs, world, ref input.settings, ref bounds, ref state.frameProfiler)
                }

                region = ref bounds
            }

            let frame = ref .cameraFrames[index]
            let cameraPrepared = request.explicitCamera != null or (request.gpuParticles and request.gpuParticles.initialized)
            if not cameraPrepared
            {
                frame.follow(state)
            }

            let filter = .cullFilter(ref input.settings, false, worldSlots, seeding)
            let cull   = scheduleCamera(jobs, world, input, state, frame, ref state.drawItems, ref features, .lighting, views.count, filter, cameraPrepared, device: .device)
            if needsDemand
            {
                .frameJobs.precede(cull, prepare)
            }

            if particlesReady.isValid() and request.gpuParticles and request.gpuParticles.initialized
            {
                .frameJobs.precede(cull, particlesReady)
            }

            // The view takes the renderer's state, prepares its draws, records and submits its
            // passes as jobs of the frame, then gives the state back.
            let submission = submissions.count ? ref submissions[index] : null
            let viewJobs   = FrameJobs{graph: jobs, executor: .deviceThread}
            let enter      = .addDeviceJob(jobs, func|renderer, world, input, state, frame, region, submission|(_) fail
            {
                renderer.acceptedViewSerial += 1
                if submission
                {
                    submission.status = .Failed
                    submission.serial = renderer.acceptedViewSerial
                }

                renderer.enterView(input, state)
                renderer.retainViewShadowAtlas(world, input)
                renderer.beginPreparation(world, frame, region)
                try renderer.beginView(world, frame)
            })
            let prepared = .scheduleViewPreparation(viewJobs, world, input, frame, false, filter.active)
            let uploads  = .scheduleViewUploads(viewJobs, world, frame, prepared, false, sharedPoses: index != 0)
            let draw     = .addDeviceJob(jobs, func|renderer, world, input, frame, submission|(job) fail
            {
                try renderer.drawView(job, world, input, frame, {}, submission)
            })
            let leave = .addDeviceJob(jobs, func|renderer, ref submitted|(_)
            {
                renderer.leaveView(false)
                submitted += 1
            })

            .frameJobs.precede(cull, enter)
            if region
            {
                .frameJobs.precede(lightingBounds, enter)
            }

            for node in prepared.first where node.isValid()
            {
                .frameJobs.precede(enter, node)
            }

            .frameJobs.precede(enter, uploads.uploads)
            .frameJobs.precede(enter, uploads.places)
            .frameJobs.precede(prepared.sort, draw)
            .frameJobs.precede(uploads.trace, draw)
            .frameJobs.precede(draw, leave)

            // Views share the renderer's state and GPU tables, and may sample the targets of
            // earlier draws: each one starts once the one before has submitted its passes.
            .frameJobs.precede(previous, enter)
            previous = leave
        }

        defer .frameJobs.reset()
        defer #fail
        {
            // A view whose jobs failed gives its state back here.
            .leaveView(true)

            // A cancelled view can already have culling marks from this batch.
            for index in submitted until views.count
            {
                let state = unwrap .stateOf(views[index].view)
                state.frameProfiler.abandonFrame()
            }
        }

        try .frameJobs.run()
    }

    // Clears a display target and draws sampled view outputs into its rectangles in order.
    //
    // Rectangles use top-left pixel coordinates. Later draws cover earlier ones where they
    // overlap. Each source must be a sampled target distinct from the display target.
    // The targets are borrowed for submission and can subsequently be used by the same device.
    mtd composeViews(target: TargetHandle, views: [..] const ViewComposition, background: Vector4 = {}) fail
    {
        .finishFrames()

        let desc = try .device.targetDesc(target)
        for view in views
        {
            let region = view.region
            let source = try .device.targetDesc(view.source)
            if not source.sampled or
               view.source.id == target.id or
               not region.width or
               not region.height or
               cast(u64, region.x) + region.width > desc.width or
               cast(u64, region.y) + region.height > desc.height
            {
                fail Errors.BadParameterError{"a view composition needs a distinct sampled source and a rectangle inside the destination"}
            }
        }

        if views.count and not .compositionPipeline.isValid()
        {
            .compositionPipeline = try .device.createPipeline(compositionDesc())
        }

        // A composition has no temporal resources and does not age the view pool.
        var history: RenderGraphHistories
        swap(ref .graph.history, ref history)
        defer swap(ref .graph.history, ref history)
        .graph.beginView()

        // Each source is read through a texture table entry of its own, released once the
        // composition no longer reads it.
        let device  = .device
        let display = .graph.importTarget("composed display", target)
        let pass    = .graph.addPass("compose views")
        let sources = ref .viewCompositionSources
        sources.clear()
        if views.count
        {
            sources.reserve(views.count)
        }

        defer
        {
            for _, descriptor in sources
            {
                device.destroyDescriptor(descriptor)
            }

            sources.clear()
            .viewCompositionEntries.clear()
        }

        let entries = ref .viewCompositionEntries
        entries.clear()
        entries.reserve(views.count)
        for view in views
        {
            var found = sources.tryFind(view.source.id)
            if not found
            {
                found = sources.add(view.source.id, try device.createTargetDescriptor(view.source))
                .graph.read(pass, .graph.importTarget("view output", view.source))
            }

            entries.add(found.value.index)
        }

        .graph.write(pass, display)
        var composition = ComposeViewsPass{display: display, desc: desc, background: background, pipeline: .compositionPipeline,
                                           sampler: .clampEntry.index, views: views, entries: entries.toSlice()}
        let recorders: [1] IRenderPass = [ref composition]
        try .executeViewGraph(recorders, null)
    }
}

internal impl Renderer
{
    mtd const stateOf(view: RenderViewHandle)->maybe *RenderViewState
    {
        if not view.slot or view.slot > .views.count
        {
            return null
        }

        let slot = ref .views[view.slot - 1]
        return slot.generation == view.generation ? slot.state : null
    }

    mtd releaseViewState(state: *RenderViewState)
        where ends any Environment
    {
        if let environment = state.solarEnvironment
        {
            .discardEnvironment(environment)
        }

        state.release(.device)
    }
}

private impl Renderer
{
    mtd beginViewBatch(views: [..] const RenderView) fail
    {
        if .dropRetainedShadows
        {
            .shadows.retainedViews = 0
            for slot in .views where slot.state
            {
                slot.state!.shadows.retainedViews = 0
            }

            .dropRetainedShadows = false
        }

        if not .imageStreaming and not .meshStreaming and not .rayScene.uploaded
        {
            .deviceMemory = .device.memoryStatus()
        }

        defer .batchOverlays.clear()
        for request in views
        {
            for overlay in request.overlays
            {
                // A repeated overlay can write into the same mapped storage on each draw.
                if .batchOverlays.contains(overlay)
                {
                    return
                }

                .batchOverlays.add(overlay)
            }
        }

        discard try .frames.begin(.device)
        .sharedViewFrame = true
    }

    mtd validateViews(views: [..] const RenderView, features: DeviceFeatures) fail
    {
        .viewOutputs.clear()
        .viewHandles.clear()
        .viewOutputs.reserve(views.count)
        .viewHandles.reserve(views.count)
        .cameraFrames.resize(views.count)
        for request, index in views
        {
            let state = .stateOf(request.view)
            if not state or .viewHandles.contains(request.view.slot)
            {
                fail Errors.BadParameterError{"each draw needs a distinct live view"}
            }

            if .viewOutputs.tryFind(request.target.id)
            {
                fail Errors.BadParameterError{"each view needs a distinct destination target"}
            }

            try ParticleSprite.validateAll(request.particles)
            try ParticleTrailStrip.validateAll(request.particleTrails)
            try ParticleVolume.validateAll(request.particleVolumes)

            if let timing = request.timing where not Math.isFinite(timing.displaySeconds) or timing.displaySeconds < 0 or
                                                 not Math.isFinite(timing.simulationSeconds) or timing.simulationSeconds < 0
            {
                fail Errors.BadParameterError{"a view needs finite nonnegative display and simulation durations"}
            }

            if request.waterBodies.count
            {
                if not Math.isFinite(cast(f32, request.waterTime))
                {
                    fail Errors.BadParameterError{"a water view needs a finite animation time"}
                }

                for ref body in request.waterBodies
                {
                    try body.validate()
                }
            }

            discard .viewHandles.add(request.view.slot)
            discard .viewOutputs.add(request.target.id, index)
            let target = try .device.targetDesc(request.target)
            let frame  = ref .cameraFrames[index]
            frame.outputWidth  = target.width
            frame.outputHeight = target.height
            let system = request.gpuParticles
            if system
            {
                try system.validateDevice(.device)
            }

            if request.explicitCamera or (system and system.initialized)
            {
                frame.follow(state)
                try frame.prepare(request.camera, ref request.settings, features, .lighting, request.explicitCamera, .device, water: request.waterBodies.count != 0)
            }

            if system and system.initialized and
               not .supportsOrderedAlpha(ref request.settings, features, frame.width, frame.height, frame.samples) and
               not gpuParticleRegion(system, frame).isEmpty()
            {
                fail Errors.BadParameterError{"GPU particles require ordered alpha capture at the view's internal resolution"}
            }
        }

        for request, index in views where request.textures.count
        {
            .viewSlots.clear()
            .viewSlots.reserve(request.textures.count)
            for input in request.textures
            {
                if input.material + 1_u64 >= .materials.count or (input.slot != .BaseColor and input.slot != .Emissive)
                {
                    fail Errors.BadParameterError{"a view texture needs a scene material and its base color or emissive slot"}
                }

                let slot = (cast(u64, input.material) << 32) | cast(u32, input.slot)
                if .viewSlots.contains(slot)
                {
                    fail Errors.BadParameterError{"a view binds each material slot at most once"}
                }

                discard .viewSlots.add(slot)
                if let source = .viewOutputs.tryFind(input.target.id)
                {
                    if source.value >= index
                    {
                        fail Errors.BadParameterError{"a view can only sample an earlier output from the same batch"}
                    }
                }

                let desc = try .device.targetDesc(input.target)
                if not desc.sampled or desc.format != .Rgba8
                {
                    fail Errors.BadParameterError{"a view texture needs a sampled Rgba8 target"}
                }
            }
        }
    }

    // Resolve every borrowed texture before the first producer can submit.
    mtd prepareViewDescriptors(views: [..] const RenderView) fail
    {
        for request in views
        {
            for input in request.textures where not .viewDescriptors.tryFind(input.target.id)
            {
                discard .viewDescriptors.add(input.target.id, try .device.createTargetDescriptor(input.target))
            }
        }
    }

    // Streamed casters, camera-selected levels and caller-owned textures need
    // finer invalidation than the static world's revisions provide.
    mtd retainViewShadowAtlas(world: *const RenderWorld, request: *const RenderView)
    {
        let eligible = request.settings.shadows.enabled and
                       not request.settings.shadows.virtual.enabled and
                       not .imageStreaming and not .meshStreaming and not .meshLevels.count and
                       not request.textures.count and not .thinShadows
        .shadows.retainStaticWorld(world, eligible)
    }

    // Gives the renderer the state of the view of `request`, its settings and the textures it binds
    // to materials, until [[Prism.Renderer.leaveView]].
    mtd enterView(request: *const RenderView, state: *RenderViewState)
    {
        swap(ref .viewState, state)
        .viewState.setFixedFrame(.fixedFrameSeconds, request.timing)
        swap(ref .screenSpace.pipelines, ref state.screenSpace.pipelines)
        swap(ref .graph.history, ref .viewState.histories)
        .activeView  = request.view
        .settings    = request.settings
        .enteredView = {state: state, request: request}
        for input in request.textures
        {
            let descriptor = unwrap .viewDescriptors.tryFind(input.target.id)
            let material   = input.material
            let slot       = cast(u32, input.slot)
            .materials[material].viewTextures   |= 1_u64 << slot
            .materialTable[material].emissive.w = cast(f32, .materials[material].viewTextures)
            .materialTable[material].maps[slot] = [descriptor.value.index, .clampEntry.index]
            .markMaterial(material)
        }

        .targetTextures = request.textures
    }

    // Gives back the state of the view the renderer holds, if any, and unbinds its textures. A view
    // whose draw `failed` restarts its histories.
    mtd leaveView(failed: bool)
    {
        let state = .enteredView.state
        if not state
        {
            return
        }

        if failed
        {
            .graph.resetHistories()
            .viewState.restart()
        }

        .targetTextures = []
        let request = unwrap .enteredView.request
        for input in request.textures
        {
            let material = input.material
            let slot     = cast(u32, input.slot)
            .materialTable[material].maps[slot] = .materials[material].maps[slot]
            .materialTable[material].emissive.w = 0
            .materials[material].viewTextures   = 0
            .markMaterial(material)
        }

        .activeView       = {}
        .frameEnvironment = null
        .enteredView      = {}
        swap(ref .graph.history, ref .viewState.histories)
        swap(ref .viewState, state)
        swap(ref .screenSpace.pipelines, ref state.screenSpace.pipelines)
    }
}
