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
    // Match [[Prism.FrameStats.submissionSerial]] to the report of the measured view submission.
    // The statistics can be older than the last submission and are borrowed until the renderer
    // next draws that view or destroys it.
    mtd const frameStats(view: RenderViewHandle)->maybe *const FrameStats
    {
        let state = .stateOf(view)
        return state ? state.frameProfiler.frameStats() : null
    }

    // Renders several cameras of the same world in submission order, using one streaming budget.
    //
    // The cameras in this batch set streaming priorities together before any view draws.
    // Each draw uses a distinct live view and a distinct target. Give a producer before its
    // consumers when a view samples another view from this batch. An ordering error reports
    // the consumer and producer by their one-based positions. For feedback, use a separate
    // source containing a previous frame. Input slices are borrowed only during this
    // call. An empty batch does nothing. If supplied, `submissions` holds one entry per view
    // in the same order and is cleared before validating the batch. The entry receives a serial
    // when the renderer accepts the view and a final submission status before this call returns.
    // [[Prism.ViewSubmission.pollReady]] checks its output. [[Prism.ViewSubmission.waitForUses]]
    // also retires work issued before a failed view, so the caller can reuse its targets.
    // Batch validation checks whether visible transmissive surfaces can supply the pane depth
    // required by any GPU particles in their view.
    mtd renderViews(world: *const RenderWorld, views: [..] const RenderView, submissions: [..] ViewSubmission = []) fail
    {
        if not views.count and not submissions.count
        {
            .finishFrames()
            return
        }

        scope
        {
            defer #fail clearViewSubmissions(submissions)
            discard try .scheduleViews(ref .frameJobs, world, views, submissions)
        }

        defer .frameJobs.reset()
        .finishFrames()
        try .frameJobs.run()
    }

    // Adds a view batch to a host [[Core.Threading.TaskGraph]].
    //
    // The returned job completes after the views have issued their GPU submissions
    // and released the renderer's CPU state. In the same graph you can make it a
    // predecessor of another batch on this renderer, directly or through a host
    // job that reads the reports or updates the inputs. Wait for GPU readiness as
    // with [[Prism.Renderer.renderViews]]. An empty batch adds only a host completion
    // job. It waits for the predecessors and runs during cancellation without a device executor.
    //
    // The graph borrows the renderer, `world`, `views` and `submissions`
    // until the completion job. The inputs are read after the predecessors, so
    // those jobs can update them. A batch that overlaps a live host batch on this renderer
    // fails at entry, including when the executors differ. Serialize other renderer operations
    // with host batches and finish any stand-alone frame before starting one.
    // Device jobs use `executor` when given, the renderer's executor
    // when it has one, or the thread that starts and waits for the graph.
    // Start the selected executor before starting the graph and keep it running
    // through the completion job.
    //
    // Order producers before consumers as in [[Prism.Renderer.renderViews]]. For feedback,
    // use a completed previous output separate from the current batch's destinations.
    // A view dependency rejected at preflight leaves every report skipped.
    //
    // To share a submission owner with the host, pin the host's jobs that submit to the same
    // device to that executor. Task graph predecessors order CPU work. Pass GPU producer tickets
    // to the consuming submissions to order work across queues. Use the resulting tickets to
    // drain the work when the host stops scheduling frames.
    //
    // A nonzero `workers` sizes culling and recording for the available workers.
    // Pool jobs run at `priority`. After its predecessors complete, a batch clears its
    // reports on entry or cancellation. If the selected executor is stopped or a previous
    // frame still owns the renderer, entry raises [[Core.Errors.BadParameterError]] and
    // keeps the reports.
    // Read the reports after the completion job and before the next batch that uses the
    // same storage. Copy any reports whose tickets you need after that batch starts.
    // Mark a dependent cleanup job with [[Core.Threading.TaskGraph.keepOnCancel]]
    // to read the reports even when the host graph is cancelled.
    // Cancellation before batch entry leaves every report skipped, with no serial or tickets.
    // Cancellation after entry skips untouched views and releases CPU ownership. Tickets issued
    // by this batch remain in the reports, and submitted views keep their frame histories.
    // Supply no reports or one per view.
    // A report count mismatch raises [[Core.Errors.BadParameterError]] before the graph
    // borrows the slice, so the host can still use any earlier tickets stored there.
    // A started graph must be reset before a new batch can be added. A started graph or an
    // empty, expired or foreign predecessor raises the same error before adding any jobs.
    //
    // For a prepared scene and view batch, schedule world extraction before
    // rendering and inspection of the reports after it.
    //
    // ```swag
    // var frame: Core.Threading.TaskGraph
    // let extract = frame.add(func|ref world, ref scene|(_) { world.extract(ref scene) })
    // let rendered = try renderer.scheduleViews(ref frame, ref world, views, reports, [extract])
    // let inspect = frame.addCaller(func|ref reports|(_)
    // {
    //     Swag.assert(reports[0].status == .Submitted)
    // })
    // frame.precede(rendered, inspect)
    // try frame.run()
    // ```
    mtd scheduleViews(graph: *Threading.TaskGraph, world: *const RenderWorld, views: [..] const RenderView,
                      submissions: [..] ViewSubmission = [], predecessors: [..] const Threading.TaskNode = [],
                      workers = 0_u32, priority: Swag.TaskPriority = .Normal, executor: maybe *Swag.Executor = null)->Threading.TaskNode fail
        where result from graph
        where graph keeps me
        where graph keeps world
        where graph keeps views
        where graph keeps submissions
        where graph keeps executor
        where ends graph
    {
        if submissions.count and submissions.count != views.count
        {
            fail Errors.BadParameterError{"a view submission report needs one entry per requested view"}
        }

        if graph.isStarted()
        {
            fail Errors.BadParameterError{"reset the host task graph before adding a Prism view batch"}
        }

        for predecessor in predecessors where not graph.contains(predecessor)
        {
            fail Errors.BadParameterError{"a view batch predecessor needs a job in the host task graph"}
        }

        let renderer = me
        let device = executor ? executor : .deviceThread
        let jobs = FrameJobs{graph: graph, executor: device, workers: workers}
        let frame = not views.count ? graph.add(func(_) {}) : jobs.device(func|renderer, world, views, submissions, device, workers|(job) fail
        {
            if job.isCancelled()
            {
                clearViewSubmissions(submissions)
                return
            }

            // A stopped executor can run this job on the thread releasing its prerequisite.
            if device and not Swag.jit() and not device.isStarted()
            {
                fail Errors.BadParameterError{"a host view batch needs a running device executor"}
            }

            try renderer.scheduleViewBatch(FrameJobs{graph: job.graph(), parent: job, executor: device, workers: workers},
                                           world, views, submissions)
        })
        graph.setPriority(frame, priority)
        graph.keepOnCancel(frame)
        for predecessor in predecessors
        {
            graph.precede(predecessor, frame)
        }

        if not views.count
        {
            return frame
        }

        let done = jobs.device(func|renderer, views, frame|(_)
        {
            renderer.finishViewBatch(views, frame)
        })
        graph.setPriority(done, priority)
        graph.precede(frame, done)
        graph.keepOnCancel(done)
        return done
    }
}

private func clearViewSubmissions(submissions: [..] ViewSubmission)
{
    for ref submission in submissions
    {
        deref submission = {}
    }
}

private impl Renderer
{
    mtd scheduleViewBatch(jobs: FrameJobs, world: *const RenderWorld, views: [..] const RenderView, submissions: [..] ViewSubmission) fail
        where ends any Threading.TaskGraph
        where ends any Threading.TaskGraphNode
    {
        let batch = ref .viewBatch
        scope
        {
            Sync.scopedLock(ref .viewBatchMutex)
            if batch.owner.isValid() or .hasFrameInFlight()
            {
                fail Errors.BadParameterError{"finish the previous Prism frame before entering a host view batch"}
            }

            deref batch = {owner: jobs.parent.current(), settings: .settings}
        }

        clearViewSubmissions(submissions)
        .applyLevelOfDetail()
        let features = .device.features()
        try .validateViews(views, features)
        batch.features = features
        try .prepareViewDescriptors(views)
        let renderer = me
        let profiler    = ref (unwrap .stateOf(views[0].view)).frameProfiler
        var cullPending = false
        for ref view in views where .awaitsInstanceCulling(ref view.settings)
        {
            cullPending = true
            break
        }

        if .hasStreamingDemand() or .streamingNeedsService() or cullPending
        {
            // The batch already runs on the device thread.
            .cookCache?.maintainLocalPressure()
            discard try .stepStreaming(profiler, true, false)
        }

        var virtualPages = false
        if .canStreamVirtualBaseColor()
        {
            for ref view in views where view.settings.virtualTextureStreaming
            {
                virtualPages = true
                break
            }
        }

        let prepare = jobs.device(func|renderer, world, views, profiler, virtualPages|(_) fail
        {
            let mark = profiler.beginJob("prepare view batch")
            defer profiler.endJob(mark)
            if virtualPages
            {
                try renderer.admitVirtualBaseColorPages(views, renderer.cameraFrames.toSlice())
            }

            renderer.requestVisibleAssets(world, views, renderer.cameraFrames.toSlice(), profiler)
            renderer.graph.advancePool()
            try renderer.beginViewBatch(views)
        })
        let needsDemand = .hasStreamingDemand() or virtualPages
        let worldSlots  = world.slotCount()
        var culling     = false
        var clusters    = false
        var seeding: maybe *const ClusterSeedSet
        for view in views
        {
            let filter = .cullFilter(ref view.settings, false, worldSlots)
            culling = culling or filter.active
            clusters = clusters or filter.clusters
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
            particlesReady = jobs.device(func|renderer, views, sampledDepth = features.sampledDepth|(_) fail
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
            jobs.precede(prepare, particlesReady)
            break
        }

        var previous = .scheduleDrawTable(jobs, world, profiler, .drawTableSlot, culling, clusters)
        jobs.precede(prepare, previous)
        if particlesReady.isValid()
        {
            jobs.precede(particlesReady, previous)
        }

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
                    lightingBounds = .scheduleLightingBounds(jobs, world, ref input.settings, ref batch.bounds, ref state.frameProfiler)
                }

                region = ref batch.bounds
            }

            let frame = ref .cameraFrames[index]
            let cameraPrepared = request.explicitCamera != null or (request.gpuParticles and request.gpuParticles.initialized)
            if not cameraPrepared
            {
                frame.follow(state)
            }

            let filter = .cullFilter(ref input.settings, false, worldSlots, seeding)
            let cull   = scheduleCamera(jobs, world, input, state, frame, ref state.drawItems, ref batch.features, .lighting, views.count, filter, cameraPrepared, device: .device)
            if needsDemand
            {
                jobs.precede(cull, prepare)
            }

            if particlesReady.isValid() and request.gpuParticles and request.gpuParticles.initialized
            {
                jobs.precede(cull, particlesReady)
            }

            // The view takes the renderer's state, prepares its draws, records and submits its
            // passes as jobs of the frame, then gives the state back.
            let submission = submissions.count ? ref submissions[index] : null
            let enter      = jobs.device(func|renderer, world, input, state, frame, region, submission|(_) fail
            {
                renderer.acceptedViewSerial += 1
                if submission
                {
                    submission.status         = .Failed
                    submission.serial         = renderer.acceptedViewSerial
                    submission.originRevision = world.originRevision
                    submission.simulationTick = input.simulationTick
                }

                renderer.enterView(input, state)
                renderer.retainViewShadowAtlas(world, input)
                renderer.beginPreparation(world, frame, region)
                try renderer.beginView(world, frame)
            })
            let prepared = .scheduleViewPreparation(jobs, world, input, frame, false, filter.active)
            let uploads  = .scheduleViewUploads(jobs, world, frame, prepared, false, sharedPoses: index != 0)
            let draw     = jobs.device(func|renderer, world, input, frame, submission, workers = jobs.workers, executor = jobs.executor|(job) fail
            {
                try renderer.drawView(job, world, input, frame, {}, submission, workers, executor)
            })

            jobs.precede(cull, enter)
            if region
            {
                jobs.precede(lightingBounds, enter)
            }

            for node in prepared.first where node.isValid()
            {
                jobs.precede(enter, node)
            }

            jobs.precede(enter, uploads.uploads)
            jobs.precede(enter, uploads.places)
            jobs.precede(prepared.sort, draw)
            jobs.precede(uploads.trace, draw)

            // Views share the renderer's state and GPU tables, and may sample the targets of
            // earlier draws: each one starts once the one before has submitted its passes.
            jobs.precede(previous, enter)
            previous = draw
        }

        batch.scheduled = true
    }

    mtd finishViewBatch(views: [..] const RenderView, owner: Threading.TaskNode)
    {
        let batch = ref .viewBatch
        scope
        {
            Sync.scopedLock(ref .viewBatchMutex)
            if batch.owner != owner
            {
                return
            }
        }

        if .graph.profiler and .enteredView.state
        {
            // Cancellation can skip the submission child after recording started.
            .graph.profiler = null
            .graph.release(.device)
        }

        .leaveView(true)
        if batch.scheduled
        {
            // A cancelled view can already have culling marks from this batch.
            for index in batch.submitted until views.count
            {
                let state = unwrap .stateOf(views[index].view)
                state.frameProfiler.abandonFrame()
            }
        }

        .settings        = batch.settings
        .sharedViewFrame = false
        for _, descriptor in .viewDescriptors
        {
            .device.destroyDescriptor(descriptor)
        }

        .viewDescriptors.clear()
        Sync.scopedLock(ref .viewBatchMutex)
        deref batch = {}
    }
}

impl Renderer
{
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
            .shadows.dropsViews = true
            for slot in .views where slot.state
            {
                slot.state!.shadows.dropsViews = true
            }

            .dropRetainedShadows = false
        }

        if .renewRetainedShadows
        {
            .shadows.renewsViews = true
            for slot in .views where slot.state
            {
                slot.state!.shadows.renewsViews = true
            }

            .renewRetainedShadows = false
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
            if not state
            {
                fail Errors.BadParameterError{"each draw needs a distinct live view"}
            }

            // Each accepted request contributes one view and owns its destination index.
            discard .viewHandles.add(request.view.slot)
            if .viewHandles.count != index + 1
            {
                fail Errors.BadParameterError{"each draw needs a distinct live view"}
            }

            if .viewOutputs.add(request.target.id, index, updateValue: false).value != index
            {
                fail Errors.BadParameterError{"each view needs a distinct destination target"}
            }

            try ParticleSprite.validateAll(request.particles)
            try ParticleTrailStrip.validateAll(request.particleTrails)
            try ParticleVolume.validateAll(request.particleVolumes)

            if let timing = request.timing
            {
                try RenderViewTiming.validate(cast(f64, timing.displaySeconds), cast(f64, timing.simulationSeconds), viewNumber: index + 1)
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
                try frame.prepare(request.camera, ref request.settings, features, .lighting, request.explicitCamera, .device,
                                  water: request.waterBodies.count != 0, viewNumber: index + 1)
            }

            if system and system.initialized and
               not .supportsOrderedAlpha(ref request.settings, features, frame.width, frame.height, frame.samples) and
               not gpuParticleRegion(system, frame).isEmpty()
            {
                fail Errors.BadParameterError{"GPU particles require ordered alpha capture at the view's internal resolution"}
            }
        }

        // Keep small sets local so a previous high-fan-in view cannot make them scan a large table.
        var smallSlots: [8] u64
        for request, index in views where request.textures.count
        {
            let inputs = request.textures
            let many   = inputs.count > smallSlots.count
            if many
            {
                .viewSlots.clear()
                .viewSlots.reserve(inputs.count)
            }

            for input, binding in inputs
            {
                if input.material + 1_u64 >= .materials.count or (input.slot != .BaseColor and input.slot != .Emissive)
                {
                    fail Errors.BadParameterError{"a view texture needs a scene material and its base color or emissive slot"}
                }

                let slot      = (cast(u64, input.material) << 32) | cast(u32, input.slot)
                var duplicate = false
                if many
                {
                    discard .viewSlots.add(slot)
                    duplicate = .viewSlots.count != binding + 1
                }
                else
                {
                    duplicate = Slice.contains(smallSlots[until binding], slot)
                    smallSlots[binding] = slot
                }

                if duplicate
                {
                    fail Errors.BadParameterError{"a view binds each material slot at most once"}
                }

                if let source = .viewOutputs.tryFind(input.target.id)
                {
                    if source.value >= index
                    {
                        let message = Format.toString("view % reads the output of view % before it is produced", index + 1, source.value + 1)
                        fail Errors.BadParameterError{Errors.mkString(message)}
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
    // finer invalidation than the static world's revisions provide. Published decoded
    // images only change when their count of changes does.
    mtd retainViewShadowAtlas(world: *const RenderWorld, request: *const RenderView)
    {
        let eligible = request.settings.shadows.enabled and
                       not request.settings.shadows.virtual.enabled and
                       (not .imageStreaming or .imageStreaming.holdsPublishedDecodedImages()) and
                       not .meshStreaming and not .meshLevels.count and
                       not request.textures.count and not .thinShadows
        .shadows.retainStaticWorld(world, eligible, .imageStreaming ? .imageStreaming.changes : 0)
    }

    // Gives the renderer the state of the view of `request`, its settings and the textures it binds
    // to materials, until [[Prism.Renderer.leaveView]].
    mtd enterView(request: *const RenderView, state: *RenderViewState)
    {
        swap(ref .viewState, state)
        let mark = .frameProfiler.beginJob("enter view")
        defer .frameProfiler.endJob(mark)
        .viewState.setFixedFrame(.fixedFrameSeconds, request.timing)
        swap(ref .screenSpace.pipelines, ref state.screenSpace.pipelines)
        swap(ref .graph.history, ref .viewState.histories)
        swap(ref .graph.balance.history, ref .viewState.recordingHistory)
        .activeView  = request.view
        .settings    = request.settings
        .enteredView = {state: state, request: request,
                        fogClock: .screenSpace.fogClock, fogDrift: .screenSpace.fogDrift}
        for input in request.textures
        {
            let descriptor = unwrap .viewDescriptors.tryFind(input.target.id)
            let material   = input.material
            let slot       = cast(u32, input.slot)
            .materials[material].viewTextures   |= 1_u64 << slot
            .materialTable[material].emissive.w = cast #bit (f32, cast(u32, .materials[material].viewTextures))
            .materialTable[material].maps[slot] = [descriptor.value.index, .clampEntry.index]
            .markMaterial(material)
        }

        .targetTextures = request.textures
    }

    // Gives back the state of the view the renderer holds, if any, and unbinds its textures. A view
    // whose draw `failed` restarts its histories.
    internal mtd leaveView(failed: bool)
    {
        let state = .enteredView.state
        if not state
        {
            return
        }

        if failed
        {
            .shadows.virtual.discardPending()
            .graph.resetHistories()
            .viewState.restart()
            // The host can retry with the elapsed time since the last submitted view.
            .screenSpace.fogClock = .enteredView.fogClock
            .screenSpace.fogDrift = .enteredView.fogDrift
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
        swap(ref .graph.balance.history, ref .viewState.recordingHistory)
        swap(ref .viewState, state)
        swap(ref .screenSpace.pipelines, ref state.screenSpace.pipelines)
    }
}
