#global public

using Core, Core.Math, Core.Threading

impl Renderer
{
    // Advances streamed assets without rendering an image.
    //
    // Call on the thread that owns the renderer, between render calls. A separate simulation
    // thread may continue publishing world updates through [[Prism.WorldHandoff]]. The call
    // uses available deliveries and submits their transfers asynchronously on Gpu.Vulkan. When
    // `viewDemandOnly` is set, finer image levels follow the last measured views. The return
    // value is true while streaming still needs service. Callers may service it again without
    // requesting a new image. An unfinished frame keeps ownership of its render state.
    // The call can report an asynchronous Vulkan transfer error even when no frame was submitted.
    mtd serviceStreaming(viewDemandOnly = false)->bool fail
    {
        if .hasFrameInFlight()
        {
            return true
        }

        return try .advanceStreaming(ref .frameProfiler, viewDemandOnly, onlyPending: true)
    }

    // Waits until the decoded images of the last upload are on the device, for a caller
    // that draws each picture once.
    internal mtd publishDecodedImages() fail
    {
        while .imageStreaming and not .imageStreaming.holdsPublishedDecodedImages()
        {
            discard try .serviceStreaming()
            Threading.Thread.sleep(1_ms)
        }
    }

    // Reports whether nothing the streaming started is still on its way. This includes loads,
    // decodes, headers, pack retirements, texture preparations, transfers, proxy builds, level
    // crossfades and residency plans with changes to publish.
    //
    // The next frame can still ask for what the last one measured: a still view is settled once
    // this stays true over a few rendered frames. Call on the renderer's thread, between frames;
    // it joins the residency plans in flight.
    mtd isStreamingSettled()->bool
    {
        if .hasFrameInFlight() or .hasTracedStreamingWork() or .reflectionCaptureSources.pending or .streamTrim != .None or .hasPendingStreamingBudget()
        {
            return false
        }

        if .device is VulkanDevice as vulkan
        {
            if vulkan.hasTransferWork()
            {
                return false
            }

            if vulkan.hasRetiringProxyWork()
            {
                return false
            }
        }

        if let images = .imageStreaming
        {
            if images.loader.needsService()
            {
                return false
            }

            if let plan = images.planner
            {
                plan.work.wait()

                if plan.edits.count or (not images.active.items.isEmpty() and plan.hasPendingInput()) or
                   (plan.ready and (plan.uploads.count or plan.mapped.count or plan.drops.count))
                {
                    return false
                }
            }

            if not images.retiredPacks.isEmpty()
            {
                return false
            }

            for index in images.active.items
            {
                let image = ref images.images[index]
                if image.pendingImage or image.preparation or image.transfer.sequence or image.repairing or image.hasMip0Work() or image.baseUploadRetryFrame
                {
                    return false
                }
            }
        }

        if let meshes = .meshStreaming
        {
            if meshes.hasServiceWork() or .levelFades.fading
            {
                return false
            }

            if let plan = meshes.planner
            {
                plan.work.wait()
                plan.clusters.work.wait()
                if (not meshes.active.items.isEmpty() and plan.hasPendingResidency(meshes, .meshPlanBudget())) or
                   plan.nextDelivery < meshes.delivered.count or
                   plan.cuts.pending() or
                   plan.headers.work.isPending() or
                   not plan.headers.waiting.isEmpty() or
                   not plan.headers.deferred.isEmpty() or
                   plan.headers.next < plan.headers.batch.count or
                   plan.clusters.pending(meshes.clusterActivity)
                {
                    return false
                }
            }
        }

        return true
    }
}

internal impl Renderer
{
    mtd const hasStreamingDemand()->bool
    {
        return (.imageStreaming and .imageStreaming.active.items.count != 0) or
               (.meshStreaming and .meshStreaming.active.items.count != 0)
    }

    // Sends the visibility sample produced by the frame. The scheduler reads the sample
    // at its next admission boundary. No plan or delivery is a dependency of the draw.
    mtd requestVisibleAssets(world: *const RenderWorld, views: [..] const RenderView, frames: [..] const CameraFrame, profiler: *FrameProfiler)
        where ends any MeshStreaming.clusterDemand
    {
        .meshStreaming?.resetClusterDemand()
        .instanceDemand.sequence += 1
        .instanceDemand.views.clear()
        .instanceDemand.replayPending = false
        if .hasStreamingDemand()
        {
            let measuring = profiler.beginJob("streaming demand")
            .measureViewDemand(world, views, frames)
            profiler.endJob(measuring)
        }
    }

    // Returns the pixels a world unit covers at a distance of one, or anywhere in an orthographic
    // view, whose level-of-detail distances are one ([[cameraLodDepth]]).
    func viewPixels(camera: OrbitCamera, height: u32)->f32 => cast(f32, height) * 0.5 / camera.halfHeightAt(1)

    mtd prepareStreamingDepth(world: *const RenderWorld, frame: *const CameraFrame, camera: OrbitCamera)->maybe *StreamingDepthSlot fail
    {
        if not .hasStreamingDemand() or
           not (.device is VulkanDevice) or
           not .device.features().sampledDepth or
           ((frame.samples ? frame.samples : .settings.samples) > 1 and not frame.screenSpace)
        {
            return null
        }

        if not .streamDepth.isValid()
        {
            .streamDepth = try .optionalCompute({shaders: StreamingOcclusion.DepthShaders,
                                                 pushConstantBytes: cast(u32, #sizeof(Shading.StreamingDepthPush))})
            if not .streamDepth.isValid()
            {
                return null
            }
        }

        return catch .viewState.occlusion.capture(.device, world, frame, camera) as error
        {
            if not (error is GpuMemoryBudgetError)
            {
                fail error
            }

            return null
        }
    }

    // Adds to `jobs` the preparation of the draws, the light grid and the shadow views of the view
    // that [[Prism.Renderer.beginPreparation]] began.
    //
    // Camera draw preparation and light-grid construction can run together. Shadow casters
    // are culled after their frusta are known and appended once the camera draw indices are set.
    // The jobs write only the renderer's draw lists, its light grid and its shadow views, which
    // the passes of the frame before no longer read ([[Prism.Renderer.holdDraws]]), and leave
    // their results in `viewPreparation`.
    mtd scheduleViewPreparation(jobs: FrameJobs, world: *const RenderWorld, request: *const RenderView, frame: *const CameraFrame, picking, gpuCulling: bool, table = Threading.TaskNode{})->PreparationJobs
        where result from jobs
        where ends any TaskGraph
        where ends any TaskGraphNode
    {
        let renderer = me
        let profiler = ref .frameProfiler
        let prepared = ref .viewPreparation
        var result: PreparationJobs

        result.draws = jobs.device(func|renderer, profiler, world, request, frame, picking, prepared|(_) fail
        {
            prepared.opaqueSunOnly = false
            if renderer.lighting and
               not request.settings.isNeutral() and
               request.settings.shadows.enabled and
               not request.settings.shadows.virtual.enabled and
               not renderer.frameSun().live and
               world.lightCount() == 1
            {
                for ref light in world.lights.records where light.live
                {
                    prepared.opaqueSunOnly = light.kind == .Directional
                    break
                }
            }

            let eye     = frame.eye
            let forward = frame.forward
            renderer.lodEye    = eye
            renderer.lodDepth  = cameraLodDepth(frame.viewProjection)
            renderer.lodPixels = frame.lodPixels
            renderer.clusterScale = frame.clusterScale
            renderer.applyWorldMaterials(world)
            renderer.applyWorldWind(world)
            scope
            {
                let mark = profiler.beginJob("prepare draws")
                defer profiler.endJob(mark)
                try renderer.prepareDraws(world, eye, forward, frame.viewProjection, frame.width, frame.height, picking, frame.usesGBuffer(),
                                          frame: frame, lightView: ref prepared.lightView, profileParent: mark)
            }
            let occlusion = profiler.beginJob("prove draw occlusion")
            defer profiler.endJob(occlusion)
            renderer.cullOccludedDraws(world, frame, picking)
        })
        result.first[0] = result.draws
        result.lists    = result.draws
        if .lighting and not request.settings.isNeutral()
        {
            let onGpu = request.settings.gpuLightClusters and .device.features().compute
            let grid  = jobs.pool(func|renderer, profiler, world, prepared, onGpu|(_)
            {
                prepared.lightsJob = profiler.beginJob("lights")
                let mark = profiler.beginJob("light grid", prepared.lightsJob)
                renderer.lightGrid.buildWithSun(world, prepared.lightView, renderer.frameSun(), refineTiles: true, onGpu: onGpu)
                profiler.endJob(mark)
            })
            result.first[1] = grid

            var drawLists = grid
            if request.settings.shadows.enabled
            {
                let tracedShadows = request.settings.shadows.traced.enabled
                let onGpu         = gpuCulling and request.settings.gpuShadowCulling
                let plan          = jobs.device(func|renderer, profiler, prepared, world, frame, request, tracedShadows, onGpu|(_) fail
                {
                    if renderer.lightGrid.lightCount()
                    {
                        let mark = profiler.beginJob("plan shadows", prepared.lightsJob)
                        defer profiler.endJob(mark)
                        try renderer.refreshShadowBias()
                        try renderer.shadows.prepare(renderer.device, renderer.settings.shadows)
                        var virtual = try renderer.prepareVirtualShadows(world, frame.fogGrid.tile, frame.samples)
                        virtual.outputHeight  = renderer.settings.resolution.isAdaptive() ? frame.outputHeight : 0
                        prepared.tracesShadow = tracedShadows and
                                                not world.hasWind() and
                                                frame.screenSpace and
                                                (prepared.emissive or prepared.traces or prepared.reflects) and
                                                not renderer.awaitsStreamedAcceleration() and
                                                renderer.lightGrid.brightestDirectional() != Swag.U32.Max and
                                                try renderer.screenSpace.prepareTracedShadow(renderer.device, renderer.rayScene.traceMaterials, renderer.pipelineAdoption)
                        renderer.shadows.plan(ref renderer.lightGrid, renderer.settings.shadows, prepared.lightingBounds, renderer.tracedCascades(prepared, request.waterBodies), virtual)
                        renderer.retainSettledShadows(world)
                        prepared.shadowViews = renderer.shadows.viewCount
                    }

                    try renderer.prepareShadowSeeds(world, frame, onGpu and prepared.shadowViews != 0)
                })

                let cull = jobs.pool(func|renderer, profiler, world, prepared|(job)
                {
                    if prepared.shadowViews
                    {
                        let casters = renderer.viewState.shadowCulling.select(world)
                        renderer.shadows.cull(world, job, profiler, prepared.lightsJob, casters)
                    }
                })
                jobs.precede(grid, plan)
                jobs.precede(result.draws, plan)
                jobs.precede(plan, cull)
                if onGpu and table.isValid()
                {
                    jobs.precede(table, plan)
                }

                drawLists = cull
                if tracedShadows
                {
                    result.tracedShadowPlan = plan
                }
            }

            let lights = jobs.device(func|renderer, profiler, world, prepared|(_) fail
            {
                let mark = profiler.beginJob("light upload", prepared.lightsJob)
                defer
                {
                    profiler.endJob(mark)
                    profiler.endJob(prepared.lightsJob)
                }

                try renderer.uploadLights(world, prepared.shadowViews)
            })
            jobs.precede(drawLists, lights)
            jobs.precede(result.draws, lights)
            result.lists = lights
        }

        let sortWork = func|renderer, profiler, prepared|(_: Threading.TaskJob) fail
        {
            let mark = profiler.beginJob("sort")
            renderer.sortPassDraws(prepared.shadowViews)
            profiler.endJob(mark)
        }

        result.sort = world.slotCount() >= ParallelSortDraws ? jobs.pool(sortWork) : jobs.device(sortWork)
        jobs.precede(result.lists, result.sort)
        return result
    }

    // Adds to `jobs` what the passes of the view read besides its draws: the deformation and the
    // material table, which follow the camera draws, and the traced scene, whose instances and
    // lights are placed on any worker and whose tables and constants follow the light grid.
    //
    // The deformation and the material table go to arrays and tables of the frame's slot, which
    // the passes of a frame still in flight, when `inFlight`, do not read; the uploads must follow
    // the job that chose that slot ([[Renderer.drawTableSlot]]). The placement writes only what the
    // passes of the frame before do not read. The traced scene must follow the beginning of the
    // view ([[Renderer.beginView]]), whose environment and probe volume it reads, and which follows
    // the completion of the frame before: its tables and constants are those the passes of that
    // frame read. With `sharedPoses`, a view drawn before from the same batch uploaded the
    // deformation: another upload would make the current poses the previous ones.
    mtd scheduleViewUploads(jobs: FrameJobs, world: *const RenderWorld, frame: *const CameraFrame, prepared: PreparationJobs, inFlight: bool, sharedPoses = false)->ViewUploads
        where result from jobs
        where ends any TaskGraph
        where ends any TaskGraphNode
    {
        let renderer = me
        let profiler = ref .frameProfiler
        var result: #returntype
        result.uploads = jobs.device(func|renderer, profiler, world, inFlight, sharedPoses|(_) fail
        {
            let deforming = profiler.beginJob("deformation upload")
            if sharedPoses
            {
                renderer.deformation.shareFrame()
            }
            else
            {
                try renderer.deformation.uploadFrame(renderer.device, world, inFlight)
            }

            profiler.endJob(deforming)

            let drawing = profiler.beginJob("material table upload")
            try renderer.uploadMaterialTable()
            renderer.viewPreparation.frame.shaderMaps = renderer.shaderMaps.count ?
                renderer.shaderMapBuffers[renderer.drawTableSlot].descriptor.index : 0
            profiler.endJob(drawing)
        })

        result.places = jobs.pool(func|renderer, profiler, world|(_)
        {
            if renderer.rayScene.uploaded
            {
                let mark = profiler.beginJob("traced placements")
                renderer.rayScene.applyMaterials(renderer)
                renderer.rayScene.place(world)
                profiler.endJob(mark)
            }
        })

        let preparation = ref .viewPreparation
        let trace       = jobs.device(func|renderer, profiler, world, frame, preparation|(_) fail
        {
            let neutral  = renderer.settings.isNeutral()
            let uniforms = ref preparation.frame

            // The headlight stands in for punctual lighting in a world without any lights.
            if renderer.lighting and not neutral and renderer.lightGrid.lightCount()
            {
                uniforms.lightColor = [0, 0, 0, 0]
            }

            let mark = profiler.beginJob("traced scene")
            defer profiler.endJob(mark)

            // The placement job has finished building the world hierarchy.
            // Sample it with the unjittered view before any probe pass reads it.
            if not neutral and renderer.globalIllumination.active
            {
                let settings = renderer.settings.globalIllumination
                let gi       = ref renderer.globalIllumination
                if settings.probeSpacing <= 0 and renderer.rayScene.uploaded
                {
                    gi.volume.adaptView(ref renderer.rayScene, frame.outputProjection, renderer.probeSceneBounds)
                }

                // The probes surround the viewer, or the middle of what an orthographic view shows.
                let eye    = uniforms.cameraPosition
                let middle = frame.lens.y != 0 ? frame.lens.x + frame.lens.y * 0.5 : 0
                let ahead  = Vector3{-frame.view.m[0, 2], -frame.view.m[1, 2], -frame.view.m[2, 2]} * middle
                gi.beginFrame(settings, Vector3{eye.x, eye.y, eye.z} + ahead, preparation.lightingBounds)
            }

            let toLight = Vector3{uniforms.lightDirection.x, uniforms.lightDirection.y, uniforms.lightDirection.z}
            preparation.emissive = not neutral and try renderer.prepareEmissiveLighting(world, deref uniforms, frame.jitter, toLight, frame.width, frame.height)
            if neutral
            {
                renderer.emissiveLighting.restart()
            }

            preparation.traces   = not neutral and try renderer.prepareProbeTracing(world, deref uniforms, toLight, preparation.emissive)
            preparation.reflects = frame.screenSpace and try renderer.prepareReflectionTracing(world, deref uniforms, toLight, preparation.emissive or preparation.traces, frame.width, frame.height)
            if preparation.emissive
            {
                uniforms.emissiveLighting = [renderer.emissiveLighting.radianceEntry(), renderer.emissiveLighting.radianceExtent(), 0, 0]
            }
        })

        result.trace = trace
        jobs.precede(prepared.draws, result.uploads)
        if not .animatedMaterials.isEmpty()
        {
            jobs.precede(prepared.draws, result.places)
        }

        jobs.precede(result.uploads, trace)
        jobs.precede(result.places, trace)
        if prepared.tracedShadowPlan.isValid()
        {
            jobs.precede(prepared.first[1], trace)
            jobs.precede(trace, prepared.tracedShadowPlan)
        }
        else
        {
            jobs.precede(prepared.lists, trace)
        }

        return result
    }
}

internal struct InstanceDemandBatch
{
    sequence:      u64
    views:         Array!{RenderViewHandle}
    images:        bool
    meshes:        bool
    replayPending: bool
}

private impl Renderer
{
    mtd measureViewDemand(world: *const RenderWorld, views: [..] const RenderView, frames: [..] const CameraFrame)
    {
        let images = .imageStreaming
        let meshes = .meshStreaming
        let demand = ref .instanceDemand
        demand.images = images and images.planner and not images.uses.isEmpty()
        demand.meshes = false
        images?.resetDemand()
        meshes?.resetCameraDemand(.primitives.toSlice())

        var area = 0_f32
        for frame in frames
        {
            area += cast(f32, frame.outputWidth) * frame.outputHeight
            demand.meshes = demand.meshes or (meshes and meshes.planner and frame.gpuCulling and (frame.clusterSeeds or .cullsFixedStreams))
        }

        if demand.meshes
        {
            meshes!.planner!.cameraDemand.clear()
        }

        for request, index in views
        {
            let frame = ref frames[index]
            let size  = cast(f32, frame.outputWidth) * frame.outputHeight
            let state = .stateOf(request.view) orelse ref .viewState
            let culling = ref state.gpuCulling
            culling.updateDemandView(frame, request.camera)
            let cut = ref culling.cut
            if meshes and cut.demandRevision == meshes.clusterRevision and
               culling.demandView.matches(ref cut.demandView)
            {
                meshes.addClusterDemand(cut.demand.toSlice())
            }
            cut.demand.clear()
            state.occlusion.poll(.device, world, frame, request.camera)
            var items: [..] const DrawItem = state.drawItems.toSlice()
            let eye   = frame.eye
            let scale = frame.lodPixels
            .viewSlots.clear()
            .viewSlots.reserve(request.textures.count)
            for binding in request.textures
            {
                discard .viewSlots.add((cast(u64, binding.material) << 32) | cast(u32, binding.slot))
            }

            let measuring = .frameProfiler.beginJob("measure draws")
            .measureDraws(world, items, frame.viewProjection, eye, scale, size, state.occlusion.usable ? ref state.occlusion : null)
            .frameProfiler.endJob(measuring)
            if state.occlusion.usable
            {
                let clipping = .frameProfiler.beginJob("occlusion demand")
                defer .frameProfiler.endJob(clipping)
                .streamVisible.clear()
                .streamVisible.reserve(items.count)
                state.occlusion.candidates.reserve(items.count)
                // Workers tested depth with the same box they measured.
                // Compact both spans together, preserving the draw order.
                for draw, number in items
                {
                    let measure = .streamMeasures[number]
                    if measure.hidden
                    {
                        state.occlusion.hidden += 1
                        discard state.occlusion.candidates.add(draw.id())
                    }
                    else
                    {
                        .streamMeasures[.streamVisible.count] = measure
                        .streamVisible.add(draw)
                    }
                }

                items = .streamVisible.toSlice()
                .streamMeasures.resize(items.count)
            }

            let measures = .streamMeasures.toSlice()
            let textures = .frameProfiler.beginJob("image demand")
            .measureImageDemand(world, items, measures, frame.viewProjection, eye, scale, size, size / area)
            .frameProfiler.endJob(textures)
            let geometry = .frameProfiler.beginJob("mesh demand")
            .measureMeshDemand(world, items, measures, frame.viewProjection, eye, scale * frame.clusterScale, size / area, ref state.gpuCulling)
            .frameProfiler.endJob(geometry)

            if not frame.gpuCulling
            {
                continue
            }

            let weight  = size / area
            if demand.images or demand.meshes
            {
                demand.views.add(request.view)
                culling.demandBatch       = demand.sequence
                culling.demandWeight      = weight
                culling.finalDemandSample = false
            }

            if demand.images
            {
                culling.imageDemandSlots.clear()
                for binding in .viewSlots
                {
                    culling.imageDemandSlots.add(binding)
                }
            }
            else if images
            {
                .measureCulledImageDemand(images, culling, weight)
            }

            if not demand.meshes and meshes
            {
                .measureCulledMeshDemand(meshes, culling, weight)
            }
        }

        if demand.views.isEmpty()
        {
            return
        }

        if demand.images
        {
            images!.planner!.captureCameraDemand()
        }

        if demand.meshes
        {
            meshes!.planner!.captureCameraDemand(meshes)
        }

        .applyInstanceDemand(demand.images ? images : null, demand.meshes ? meshes : null)
    }

    // Adds GPU demand for fixed meshes and the meshes that seed a cluster cut. The CPU
    // measures the other streamed draws in [[measureMeshDemand]].
    mtd measureCulledMeshDemand(meshes: *MeshStreaming, culling: *const GpuCulling, weight: f32)
    {
        if not culling.meshesMeasured
        {
            return
        }

        for sample in culling.demand where sample.scale > 0 and sample.primitive < meshes.byPrimitive.count
        {
            meshes.addInstanceDemand(sample.primitive, sample, weight, culling.demanding.contains(SeedDemand | sample.primitive))
        }
    }

    // Completes the CPU sample with one GPU contribution per view. At idle, a final
    // readback replaces the preceding sample for that view.
    mtd applyInstanceDemand(images: maybe *ImageStreaming, meshes: maybe *MeshStreaming)
    {
        for view in .instanceDemand.views
        {
            let state = view.isValid() ? .stateOf(view) : ref .viewState
            if not state
            {
                continue
            }

            let culling = ref state.gpuCulling
            .viewSlots.clear()
            if images
            {
                for binding in culling.imageDemandSlots
                {
                    discard .viewSlots.add(binding)
                }
            }

            let weight = culling.demandWeight
            let buffer = culling.finalDemandSample ? ref culling.buffers[culling.current] : null
            if not buffer or buffer.demandRevision != .cullRevision or not culling.demandView.matches(ref buffer.demandView)
            {
                if images
                {
                    .measureCulledImageDemand(images, culling, weight)
                }

                if meshes
                {
                    .measureCulledMeshDemand(meshes, culling, weight)
                }

                continue
            }

            let sampleImages = buffer.imageDemand ? images : null
            let sampleMeshes = buffer.meshDemand ? meshes : null
            if images and not sampleImages
            {
                .measureCulledImageDemand(images, culling, weight)
            }

            if meshes and not sampleMeshes
            {
                .measureCulledMeshDemand(meshes, culling, weight)
            }

            for sample in buffer.samples
            {
                let primitive = sample.primitive
                if sample.scale <= 0
                {
                    continue
                }

                if sampleImages and primitive < sampleImages.texelScales.count
                {
                    .addImageDemand(sampleImages, cast(u32, primitive), sample.scale, sample.coverage * weight)
                }

                if sampleMeshes and primitive < sampleMeshes.byPrimitive.count
                {
                    sampleMeshes.addInstanceDemand(primitive, sample, weight, culling.demanding.contains(SeedDemand | primitive))
                }
            }
        }
    }

    mtd measureCulledImageDemand(images: *ImageStreaming, culling: *const GpuCulling, weight: f32)
    {
        if not culling.measured or images.uses.isEmpty()
        {
            return
        }

        for sample in culling.demand where sample.scale > 0 and sample.primitive < images.texelScales.count
        {
            .addImageDemand(images, sample.primitive, sample.scale, sample.coverage * weight)
        }
    }

}

internal impl Renderer
{
    mtd recordInstanceDemandSubmission(ticket: SubmitTicket)
    {
        let culling = ref .gpuCulling
        let demand  = ref .instanceDemand
        if culling.instanceDeclared and culling.demandBatch == demand.sequence and ticket.isValid()
        {
            let buffer = ref culling.buffers[culling.current]
            if buffer.demandPrimitives and ((demand.images and buffer.imageDemand) or (demand.meshes and buffer.meshDemand))
            {
                buffer.demandBatch  = demand.sequence
                buffer.demandTicket = ticket
            }
        }
    }

    // Collects the last cull after the graphics copy. Wait for the batch so rebuilding
    // its weighted sample only scans the CPU records and GPU buffers once.
    mtd collectLastInstanceDemand()->bool fail
    {
        let demand = ref .instanceDemand
        if demand.views.isEmpty()
        {
            return false
        }

        let images = demand.images ? .imageStreaming : null
        let meshes = demand.meshes ? .meshStreaming : null
        let imagePlan = images?.planner
        let meshPlan  = meshes?.planner
        let activeImages = imagePlan and not images!.active.items.isEmpty()
        let activeMeshes = meshPlan and not meshes!.active.items.isEmpty()
        if not activeImages and not activeMeshes
        {
            return false
        }

        let device = catch cast(*VulkanDevice, .device)
        {
            return false
        }

        var waiting = false
        for view in demand.views
        {
            let state = view.isValid() ? .stateOf(view) : ref .viewState
            if not state
            {
                continue
            }

            let culling = ref state.gpuCulling
            if culling.finalDemandSample or culling.current >= culling.buffers.count
            {
                continue
            }

            let buffer = ref culling.buffers[culling.current]
            if buffer.demandBatch != demand.sequence or buffer.demandRevision != .cullRevision or
               buffer.demandPrimitives != .primitives.count or not buffer.demandTicket.isValid() or
               not culling.demandView.matches(ref buffer.demandView)
            {
                continue
            }

            if not (try device.pollTicket(buffer.demandTicket))
            {
                waiting = true
                continue
            }

            try buffer.sampleDemand(.device)
            culling.finalDemandSample = true
            demand.replayPending = true
        }

        if not waiting and demand.replayPending
        {
            demand.replayPending = false
            if activeImages
            {
                images!.restoreCameraDemand(unwrap imagePlan)
            }

            if activeMeshes
            {
                meshes!.restoreCameraDemand(unwrap meshPlan)
                meshPlan.residencyRevision += 1
            }

            .applyInstanceDemand(activeImages ? images : null, activeMeshes ? meshes : null)
        }

        return waiting
    }

    mtd const hasTracedStreamingWork()->bool
    {
        // The proxies that neutral lighting holds back are no work until another view needs them.
        if .settings.isNeutral()
        {
            return not .rayScene.materialsDirty.isClean() or
                   not .rayStructures.proxyBuilds.isEmpty() or
                   .rayStructures.proxyRecording != null
        }

        return not .rayScene.materialsDirty.isClean() or
               .rayScene.pendingUpload or
               .rayScene.hasProxyGrowth() or
               not .rayScene.staged.isEmpty() or
               not .rayScene.leaving.isEmpty() or
               not .rayScene.retired.isEmpty() or
               .rayStructures.pendingProxies or
               not .rayStructures.proxyBuilds.isEmpty() or
               .rayStructures.proxyRecording != null
    }

    mtd const hasPendingStreamingBudget()->bool
    {
        return (.imageBudgetPending and .imageStreaming and not .imageStreaming.active.items.isEmpty()) or
               (.meshBudgetPending and .meshStreaming and not .meshStreaming.active.items.isEmpty())
    }

    // Inspect the device and planner records only at a boundary where no frame job owns them.
    mtd streamingNeedsService()->bool
    {
        if .retiredMeshes.count or .hasTracedStreamingWork() or .reflectionCaptureSources.pending or .streamTrim != .None or .hasPendingStreamingBudget() or (.imageStreaming?.uploads.exceedsIdle() orelse false)
        {
            return true
        }

        if .device is VulkanDevice as vulkan
        {
            if vulkan.hasTransferWork() or vulkan.hasPendingStagingTrim()
            {
                return true
            }

            // An optional warmup never keeps an otherwise settled scene streaming.
            if vulkan.hasRetiringProxyWork()
            {
                return true
            }
        }

        // Without a scheduler, a step plans and publishes at once: what a step left unchanged stays so until something changes.
        if not .streamScheduler and .hasStreamingDemand() and .streamingState() != .settledStreaming
        {
            return true
        }

        if let images = .imageStreaming
        {
            if images.loader.needsService()
            {
                return true
            }

            if let plan = images.planner where plan.edits.count or plan.work.isPending() or
                                               (not images.active.items.isEmpty() and plan.hasPendingInput()) or
                                               (plan.ready and (plan.uploads.count or plan.mapped.count or plan.drops.count))
            {
                return true
            }

            // A cancelled read can finish after the last live delivery was pumped.
            if not images.retiredPacks.isEmpty()
            {
                return true
            }

            for index in images.active.items
            {
                let image = ref images.images[index]
                if image.pendingImage or image.repairing or image.hasMip0Work() or image.baseUploadRetryFrame
                {
                    return true
                }
            }
        }

        if let meshes = .meshStreaming
        {
            if meshes.hasServiceWork()
            {
                return true
            }

            if let plan = meshes.planner where (not meshes.active.items.isEmpty() and plan.hasPendingResidency(meshes, .meshPlanBudget())) or
                                               plan.nextDelivery < meshes.delivered.count or
                                               plan.cuts.pending() or
                                               plan.headers.work.isPending() or
                                               not plan.headers.waiting.isEmpty() or
                                               not plan.headers.deferred.isEmpty() or
                                               plan.headers.next < plan.headers.batch.count or
                                               plan.clusters.pending(meshes.clusterActivity)
            {
                return true
            }
        }

        return false
    }

    // Returns a number for what a plan reads and what it decides: the demand, the priorities, the budgets, and the levels held
    // and wanted. It is never zero.
    mtd streamingState()->u64
    {
        func add(state: u64, value: u64)->u64 => ((state ^ value) * #wrap 0x9E37_79B9_7F4A_7C15) ^ (state >> 29)
        func bits(value: f32)->u64 => cast(u64, cast #bit(u32, value))
        var state = add(.imageMemoryBudget, .meshMemoryBudget)
        if let images = .imageStreaming
        {
            state = add(state, images.active.items.count)
            for index in images.active.items
            {
                let image = ref images.images[index]
                state = add(state, cast(u64, index) << 32 | cast(u64, image.stage) << 16 | image.handoffRefs)
                state = add(state, cast(u64, image.resident) << 32 | image.target)
                state = add(state, bits(image.priority) << 32 | bits(image.demand))
                state = add(state, bits(image.coverage) << 32 | image.whole.index)
            }
        }

        if let meshes = .meshStreaming
        {
            state = add(state, meshes.active.items.count)
            for index in meshes.active.items
            {
                let mesh = ref meshes.meshes[index]
                state = add(state, cast(u64, index) << 32 | cast(u64, mesh.stage) << 16 | mesh.handoffRefs)
                state = add(state, cast(u64, mesh.resident) << 32 | mesh.target)
                state = add(state, cast(u64, mesh.needed) << 32 | mesh.recentLevels.finest)
                state = add(state, bits(mesh.priority) << 32 | bits(mesh.scale))
                state = add(state, bits(mesh.shadow) << 32 | bits(mesh.coverage))
                state = add(state, cast(u64, mesh.proxy) << 32 | mesh.request.index << 1 | cast(u64, mesh.whole))
            }
        }

        return state | 1
    }

    // Called outside the frame graph. This step may use the device but never joins a plan.
    // On a View the device executor also owns presentation, so serialize just this bounded
    // device step with it before building the next graph.
    mtd advanceStreaming(profiler: *FrameProfiler, viewDemandOnly: bool, onlyPending = false)->bool fail
    {
        if let cache = .cookCache
        {
            let pressure = .profileCapture?.beginWork("Maintain local cook cache") orelse ProfileWork{}
            defer pressure.finish()
            cache.maintainLocalPressure()
        }

        if let executor = .deviceThread
        {
            var publishing: Swag.Work
            let renderer = me
            var queued   = .profileCapture?.beginWork("Queue streaming step") orelse ProfileWork{}
            publishing.submit(func|renderer, profiler, viewDemandOnly, onlyPending, queued = ref queued|()
            {
                queued.finish()
                var failure: Swag.Error
                catch { renderer.streamPending = try renderer.stepStreaming(profiler, viewDemandOnly, onlyPending) } into failure
                renderer.streamFailure = #move failure
            },
                              executor: executor)
            scope
            {
                let waiting = .profileCapture?.beginWork("Wait for streaming step") orelse ProfileWork{}
                defer waiting.finish()
                publishing.wait()
            }

            let failure = #move .streamFailure
            try failure.raise()
            return .streamPending
        }

        return try .stepStreaming(profiler, viewDemandOnly, onlyPending)
    }

    mtd stepStreaming(profiler: *FrameProfiler, viewDemandOnly, onlyPending: bool)->bool fail
    {
        let name = onlyPending ? "Service pending streaming" : "Advance frame streaming"
        let step = .profileCapture?.beginWork(name) orelse ProfileWork{}
        defer step.finish()
        if .device is VulkanDevice as vulkan
        {
            try vulkan.checkStreamTransfers()
        }

        if onlyPending
        {
            let clusterFeedbackPending  = try .collectLastClusterDemand()
            let instanceFeedbackPending = try .collectLastInstanceDemand()
            if not .streamingNeedsService()
            {
                return clusterFeedbackPending or instanceFeedbackPending
            }

            if let scheduler = .streamScheduler where .fixedFrameSeconds == 0 and Time.monotonicMilliseconds() < scheduler.nextService
            {
                return true
            }
        }

        if .streamScheduler
        {
            try .publishStreaming(profiler, viewDemandOnly)
            return true
        }

        let before = .streamingState()
        .settledStreaming = 0
        try .publishStreaming(profiler, viewDemandOnly)
        .settledStreaming = .streamingState() == before ? before : 0
        return .streamingNeedsService()
    }

    mtd publishStreaming(profiler: *FrameProfiler, viewDemandOnly: bool) fail
    {
        .collectRetiredMeshes()
        .meshStreaming?.pageUploads.trimIdle()
        .imageStreaming?.uploads.trimIdle()
        let work = .profileCapture?.beginWork("Publish streamed assets") orelse ProfileWork{}
        defer work.finish()
        let streaming = profiler.beginJob("streaming")
        defer profiler.endJob(streaming)
        if let device = .deferredPipelines where supportsInstanceCulling(device.features())
        {
            .adoptInstanceCullPipelines(device)
            if .meshStreaming and .clusterCutFeatures() and not .clusterTables.ready()
            {
                .clusterTables.adoptPipelines(device)
                if .clusterTables.ready()
                {
                    discard .clusterCutReady.raise()
                }
            }
        }

        if let vulkan = .deferredPipelines where not vulkan.hasWarmedBottomStructures() and
                                                 .meshStreaming and
                                                 .rayStructures.isBuilt() and
                                                 (.firstPresentation?.isRaised() orelse false)
        {
            catch vulkan.prepareStreamedProxyWarmup(.rayStructures.preferFastBuild, deviceProfile(.profileCapture))
        }

        if let scheduler = .streamScheduler
        {
            scheduler.nextService = Time.monotonicMilliseconds() + StreamingScheduler.PollIntervalMs
        }

        // The slices follow the time that the last frame worked, on either side, and not the time between frames: a view at rest
        // draws seldom. The shorter of the last two frames counts, so that one exceptional frame does not cause another.
        var lastMs: f64
        if .frameProfiler.hasFrameStats()
        {
            let last = .frameProfiler.frameStats()
            if last.frameIndex != .streamPaceFrame
            {
                .streamPaceFrame = last.frameIndex
                .streamPaceMs    = [Math.max(last.cpuMs, last.gpuTimed ? last.gpuMs : 0), .streamPaceMs[0]]
            }

            lastMs = Math.min(.streamPaceMs[0], .streamPaceMs[1])
        }

        let pace = StreamingFrameBudget.paceOf(lastMs, .settings.targetMs())
        let budget = StreamingFrameBudget.start(.streamScheduler != null and .fixedFrameSeconds == 0, .settings.targetMs(), pace)
        if let meshes = .meshStreaming
        {
            meshes.pace = budget.pace
        }

        let memory = profiler.beginJob("stream memory", streaming)
        if .device is VulkanDevice as device where .streamScheduler
        {
            let scheduler = unwrap .streamScheduler
            .applyDeviceMemory(scheduler.sampleMemory(device, .deviceMemory), true)
        }
        else
        {
            .followDeviceMemory()
        }

        profiler.endJob(memory)
        let wasTrimming = .streamTrim != .None
        if .device is VulkanDevice as vulkan
        {
            let device: *VulkanDevice = vulkan
            let reclaim = profiler.beginJob("stream reclaim", streaming)
            scope
            {
                defer profiler.endJob(reclaim)
                try device.beginStreamingUploads()
                .clusterPages.collectRetired(device)
                if let meshes = .meshStreaming
                {
                    .collectRetiredMeshUploads(meshes, device)
                }
            }

            device.setTransferCapture(.streamScheduler != null)
            defer
            {
                device.setTransferCapture(false)
                device.sealStreamBatch()
                device.endStreamingUploads()
            }

            let pump = profiler.beginJob("stream pump", streaming)
            defer profiler.endJob(pump)
            try .admitStreaming(.imageStreaming, .meshStreaming, capped: device.hasMemoryBudget(), viewDemandOnly: viewDemandOnly or not .streamOnUpload, budget: budget)
        }
        else
        {
            let pump = profiler.beginJob("stream pump", streaming)
            defer profiler.endJob(pump)
            try .admitStreaming(.imageStreaming, .meshStreaming, capped: false, viewDemandOnly: viewDemandOnly or not .streamOnUpload, budget: budget)
        }

        try .streamReflectionCaptures(wasTrimming, budget.hasRoom())
        if .rayScene.uploaded
        {
            let materials = profiler.beginJob("stream traced materials", streaming)
            defer profiler.endJob(materials)
            try .rayScene.writeMaterials(.device)
        }

        let traced = profiler.beginJob("stream traced scene", streaming)
        try .rayStructures.publishBuiltProxies(.device)

        // Neutral lighting traces nothing. The proxies wait for another view, so the time of the frame goes to what it shows.
        let traces = not .settings.isNeutral()
        if traces and budget.hasRoom()
        {
            try .updateTracedScene(budget)
        }

        if traces and budget.hasRoom()
        {
            try .rayStructures.submitProxyBuilds(.device, budget, .profileCapture)
        }

        profiler.endJob(traced)
        if let streaming = .meshStreaming
        {
            let virtual = .settings.shadows.enabled and .settings.shadows.virtual.enabled
            let hold    = (.retainShadowAtlas or virtual) and not .isMeshMemoryTight()
            streaming.resetDrawDemand(holdCasters: hold and .retainShadowAtlas, holdPagedCasters: hold and virtual)
        }
    }
}
