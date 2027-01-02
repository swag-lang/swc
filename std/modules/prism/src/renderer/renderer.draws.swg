#global public

using Core, Core.Math

internal impl Renderer
{
    const ParallelSortDraws = 8192_u64

    // Writes the instance of every position of the sorted opaque and shadow lists into the draw
    // slot table of frame slot `slot`, which instanced draws read: the camera's opaque draws
    // first, then the casters and the thin casters of each shadow view.
    mtd writeDrawSlots(slot: u32, shadowViews: u64) fail
        where ends .drawSlots.buffers
    {
        .opaqueRuns.clear()
        var count = .drawKeys.count
        for index in shadowViews
        {
            let view = ref .shadows.views[index]
            count += view.keys.count + view.filterKeys.count + view.dynamicKeys.count
        }

        let slots = try .drawSlots.begin(.device, slot, count)
        if not count
        {
            return
        }

        let items = .drawItems.toSlice()

        func fill(slots: [..] u32, items: [..] const DrawItem, keys: [..] const u64, first: u64)->u32
        {
            for key, position in keys
            {
                slots[first + position] = items[key & DrawIndexMask].instance
            }

            return cast(u32, first)
        }

        let keys = .drawKeys.toSlice()
        let planned = .planOpaqueRuns(slots, items, keys)
        var used = keys.count
        discard fill(slots, items, keys[planned until keys.count], planned)
        for index in shadowViews
        {
            let view = ref .shadows.views[index]
            view.keySlots     = fill(slots, items, view.keys.toSlice(), used)
            used              += view.keys.count
            view.filterSlots  = fill(slots, items, view.filterKeys.toSlice(), used)
            used              += view.filterKeys.count
            view.dynamicSlots = fill(slots, items, view.dynamicKeys.toSlice(), used)
            used              += view.dynamicKeys.count
        }

        try .drawSlots.flush(.device, slot, count)
    }

    // Writes the slots of compatible classic draws in one pass with planning
    // their instance runs. Returns the number of slots already written.
    private mtd planOpaqueRuns(slots: [..] u32, items: [..] const DrawItem, keys: [..] const u64)->u64
    {
        if not .drawSlots.entry or not .settings.drawsPerList or
           keys.count / .settings.drawsPerList < 2 or .visibilityFrame or .meshFrame
        {
            return 0
        }

        // Keep the list in raw draws when the runs provide little compression.
        let most = Math.max(keys.count / 32, 1)
        var first = 0_u64
        while first < keys.count
        {
            let draw = keys[first] & DrawIndexMask
            let state = ref .drawPipelines[draw]
            if state.level != NoLevel or .opaqueRuns.count == most
            {
                .opaqueRuns.clear()
                return first
            }

            .opaqueRuns.add(cast(u32, first))
            let primitive = items[draw].primitive
            slots[first] = items[draw].instance
            first += 1
            while first < keys.count
            {
                let next = keys[first] & DrawIndexMask
                if items[next].primitive != primitive or not sameInstanceDraw(state, ref .drawPipelines[next])
                {
                    break
                }

                slots[first] = items[next].instance
                first += 1
            }
        }

        .opaqueRuns.add(cast(u32, keys.count))
        return first
    }

    // The device thread resolves pipelines and assigns draw indices. Each pass then sorts its
    // own keys, without touching the draw table or another pass's keys.
    mtd sortPassDraws(shadowViews: u64)
    {
        if .drawItems.count < ParallelSortDraws or (not shadowViews and .transparentKeys.isEmpty())
        {
            sortDrawKeys(ref .drawKeys, ref .drawSortScratch)
            sortDrawKeys(ref .transparentKeys, ref .transparentSortScratch)
            for index in shadowViews
            {
                .shadows.views[index].sortDraws()
            }

            return
        }

        let renderer = me
        parallel for |renderer| index in shadowViews + 2
        {
            switch index
            {
            case 0:  sortDrawKeys(ref renderer.drawKeys, ref renderer.drawSortScratch)
            case 1:  sortDrawKeys(ref renderer.transparentKeys, ref renderer.transparentSortScratch)
            default: renderer.shadows.views[index - 2].sortDraws()
            }
        }
    }

    // Resolves the coverage and color passes shared by classic and paged camera draws.
    //
    // The resolve of the visibility buffer shades an undeformed opaque draw out of a cell fade. The forward
    // pass then draws it with the base shading alone, until the resolve is there: its own one is by far the
    // longest pipeline to build. With `forward`, the draw has its own forward shading as well.
    mtd cameraPipelines(gpu: *GpuPrimitive, mirrored, deformed, cellFade, screenSpace, paged: bool, forward = false, profileParent: ProfileJob = {})->CameraPipelines fail
    {
        let transparent = .materials[gpu.material].transparent
        var resolve     = PipelineCache.Missing
        if .visibilityWanted and not transparent and not deformed and not cellFade
        {
            resolve = try .pipelineFor(gpu, .VisibilityResolve, mirrored, false, profileParent: profileParent)
            if .deferredPipelines and
               (try .deferredPipelines.hasPipelineStageFailure(.pipelines.handle(resolve)) or
                try .deferredPipelines.hasPipelineStageFailure(.pipelines.handle(try .surfaceCaptureOf(resolve))))
            {
                resolve = PipelineCache.Missing
            }
        }

        let isResolved = resolve != PipelineCache.Missing and not forward and not .shadesForward
        let shading    = try .pipelineFor(gpu, transparent ? .Transparent : .Opaque, mirrored, deformed, cellFade, paged, baseOnly: isResolved, profileParent: profileParent)

        // The resolve also evaluates the material for the screen-space passes. Until the view draws into the visibility
        // buffer, and for the colors of the clusters, the G-buffer does with the base permutation.
        let records  = resolve != PipelineCache.Missing and not forward and .materialOnceActive
        let clusters = .settings.screenSpace.debugView == .Clusters
        let gbuffer  = not transparent and screenSpace ?
                       try .pipelineFor(gpu, .GBuffer, mirrored, deformed, cellFade, paged, baseOnly: records or clusters, motionOnly: records and .visibilityInGBuffer, profileParent: profileParent) :
                       PipelineCache.Missing
        return {shading: shading,
                resolve: .visibilityFrame ? resolve : PipelineCache.Missing,
                awaited: isResolved ? resolve : PipelineCache.Missing,
                depth: transparent ? PipelineCache.Missing : try .pipelineFor(gpu, .Depth, mirrored, deformed, cellFade, paged, profileParent: profileParent),
                gbuffer: gbuffer,
                visibility: .visibilityInGBuffer ? gbuffer : not transparent and .visibilityFrame ? try .pipelineFor(gpu, .Visibility, mirrored, deformed, cellFade, paged, profileParent: profileParent) : PipelineCache.Missing}
    }

    // Reports whether the camera can draw `gpu` with `pipelines`, and requests what is missing.
    mtd cameraPipelinesReady(gpu: *GpuPrimitive, pipelines: CameraPipelines, optional = false)->bool fail
    {
        let ready = try .materialPipelineReady(pipelines.shading, ref .pipelines, optional) and
                    try .materialPipelineReady(pipelines.depth, ref .pipelines, optional) and
                    try .materialPipelineReady(pipelines.gbuffer, ref .pipelines, optional) and
                    try .materialPipelineReady(pipelines.visibility, ref .pipelines, optional) and
                    try .resolveReady(gpu, pipelines.awaited) and
                    .materialTexturesReady(gpu.material)
        if ready
        {
            // Before the classification of the pixels is there, a surface enters with the base shading, and
            // keeps waiting for its resolve.
            gpu.shown = gpu.shown or
                        pipelines.awaited == PipelineCache.Missing or
                        not .pipelineAdoption or
                        .resolvesVisibility()
        }

        return ready
    }

    // Reports whether a surface can enter the picture as regards its resolve `resolve`. The base shading
    // stands in for a compilation alone, as in [[Renderer.drawableMaterial]]. This holds before the first
    // frame of the visibility buffer as well, whose forward pass has the base shading.
    private mtd resolveReady(gpu: *const GpuPrimitive, resolve: u32)->bool fail
    {
        return resolve == PipelineCache.Missing or
               gpu.shown or
               not .deferredPipelines or
               (.pipelineAdoption and not .resolvesVisibility()) or
               try .materialPipelineReady(resolve, ref .pipelines, optional: true) or
               .deferredPipelines.isCompiling(.pipelines.handle(resolve)) or
               .deferredPipelines.isCompiling(.pipelines.handle(try .surfaceCaptureOf(resolve)))
    }

    // Reports whether the forward pipeline `shading` has the look of the material that `resolve` shades.
    private mtd const isOwnShading(shading, resolve: u32)->bool
    {
        let own    = .pipelines.key(shading)
        let wanted = .pipelines.key(resolve)
        return own.materialShader == wanted.materialShader and own.features() == wanted.features()
    }

    // Reports whether no image of `material` is about to replace its neutral texel. A surface
    // enters the picture with its textures, unless one of them must be cooked or cannot be read.
    mtd materialTexturesReady(material: u32)->bool
    {
        let state = ref .materials[material]
        if state.texturesReady
        {
            return true
        }

        if let images = .imageStreaming
        {
            if material + 1 < images.useFirst.count
            {
                for use in images.uses.toSlice()[images.useFirst[material] until images.useFirst[material + 1]] where images.awaitsFirstLevel(use.image)
                {
                    return false
                }
            }
        }

        state.texturesReady = true
        return true
    }

    // When a classic level can draw, all the paged coverage passes must be usable before it leaves.
    mtd pagedCameraReady(gpu: *GpuPrimitive, mirrored, deformed, cellFade, screenSpace: bool)->bool fail
    {
        if not .deferredPipelines or not gpu.indexCount
        {
            return true
        }

        let pipelines = try .cameraPipelines(gpu, mirrored, deformed, cellFade, screenSpace, paged: true)
        if not try .cameraPipelinesReady(gpu, pipelines, optional: true)
        {
            return false
        }

        // A surface that shows its material keeps its classic level until its pages show it too.
        // The forward pass does not count where the resolve is to shade the surface: it then only asks for the
        // base shading.
        let shades = .shadesForward or not .visibilityWanted or .materials[gpu.material].transparent or deformed or cellFade
        if not .isNeutralDraw(pipelines, shades)
        {
            return true
        }

        let classic = try .cameraPipelines(gpu, mirrored, deformed, cellFade, screenSpace, paged: false)
        return .isNeutralDraw(classic, shades)
    }

    // Reports whether a camera draw of `pipelines` has a pass that only has the neutral permutation. The
    // forward pass counts with `shades`.
    private mtd const isNeutralDraw(pipelines: CameraPipelines, shades: bool)->bool
    {
        let missing = PipelineCache.Missing
        return (shades and .pipelines.key(pipelines.shading).isNeutral()) or
               (pipelines.gbuffer != missing and .pipelines.key(pipelines.gbuffer).isNeutral() and not .pipelines.key(pipelines.gbuffer).isMotionOnly())
    }

    // Request each active capture variant once. An integrated capture also keeps the ordinary
    // G-buffer pipeline ready, so a later fallback still writes the depth and material guides.
    private mtd checkVisibilityDraw(primitive: u32, mirrored, deformed, cellFade, paged: bool)->bool fail
    {
        let gpu = ref .primitives[primitive]
        if .materials[gpu.material].transparent
        {
            return true
        }

        let variant = (mirrored ? 1_u32 : 0) | (deformed ? 2_u32 : 0) |
                      (cellFade ? 4_u32 : 0) | (paged ? 8_u32 : 0)
        let bit = 1_u32 << variant
        if .visibilityChecks[primitive] & bit
        {
            return true
        }

        .visibilityChecks[primitive] |= bit
        let records = .visibilityInGBuffer and .materialOnceActive and not deformed and not cellFade
        let capture = try .pipelineFor(gpu, .Visibility, mirrored, deformed, cellFade, paged, baseOnly: records, motionOnly: records)
        var ready   = try .materialPipelineReady(capture, ref .pipelines, optional: true)
        if .visibilityInGBuffer
        {
            let base = try .pipelineFor(gpu, .GBuffer, mirrored, deformed, cellFade, paged, baseOnly: records, plainGBuffer: true)
            ready = (try .materialPipelineReady(base, ref .pipelines)) and ready
        }

        return ready
    }

    // The visibility buffer replaces the camera depth of a view once every opaque draw can capture.
    // Cover the CPU draw list, queued cluster cuts, and the buckets generated from GPU instances.
    private mtd visibilityDrawsReady(world: *const RenderWorld, frame: maybe *const CameraFrame)->bool fail
    {
        .visibilityChecks.resize(.primitives.count)
        .visibilityChecks.fill(0)
        var ready = true
        for item, index in .drawItems where item.primitive < .primitives.count
        {
            let level = .meshPageDrawLevels.isEmpty() ? NoLevel : .meshPageDrawLevels[index]
            if level == NoLevel and not .primitives[item.primitive].indexCount
            {
                continue
            }

            let paged    = level != NoLevel and .meshLevels[level].packed
            let deformed = world.isDeformed(item.instance) and .deformation.deforms(item.primitive)
            ready = (try .checkVisibilityDraw(item.primitive, world.mirrored[item.instance], deformed, world.cellFades[item.instance] != 0, paged)) and ready
        }

        for entry, index in .gpuCulling.clusterItems where .gpuCulling.clusterViews[index].flags & Shading.CutView.Draw
        {
            ready = (try .checkVisibilityDraw(entry.item.primitive, entry.mirrored, false, false, true)) and ready
        }

        if let requested = frame where requested.gpuCulling
        {
            let counts = .drawTable().meshCounts.toSlice()
            let seeds  = .gpuCulling.cutsOnGpu ? requested.clusterSeeds : null
            for mesh in .meshFirst.count - 1
            {
                for mirror in 2_u32
                {
                    let at = mesh * 2 + mirror
                    if at >= counts.count or not counts[at]
                    {
                        continue
                    }

                    for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1]
                    {
                        let seeded = seeds and
                                     primitive < seeds.seeds.count and
                                     seeds.seeds[primitive] and
                                     not .gpuCulling.keepsClassicCamera(primitive, mirror ? 2 : 1) and
                                     .seedsClusterCut(primitive)
                        if seeded
                        {
                            ready = (try .checkVisibilityDraw(primitive, mirror != 0, false, false, true)) and ready
                        }

                        if .cullPrimitives[primitive] or
                           (seeded and
                            .gpuCulling.cut.cameraGates and
                            .primitives[primitive].levelCount)
                        {
                            ready = (try .checkVisibilityDraw(primitive, mirror != 0, false, false, false)) and ready
                        }
                    }
                }
            }
        }

        return ready
    }

    // Compacts resident draws, resolves their pipelines, and builds the sort keys for each pass.
    mtd prepareDraws(world: *const RenderWorld, eye, forward: Vector3, viewProjection: Matrix4x4, width, height: u32, picking: bool, screenSpace: bool, advanceLevels = true, frame: maybe *const CameraFrame = null, lightView: maybe *const LightView = null, pickOnly = false, profileParent: ProfileJob = {}) fail
    {
        let samples = frame?.samples orelse 0
        .drawSamples = samples ? samples : Math.max(.settings.samples, 1)
        if not pickOnly
        {
            // Coverage and the set of light integrals select the forward pipelines.
            let hasSun          = .frameSun().live
            var punctualOnly    = .settings.environmentIntensity == 0 and not hasSun
            var pointLightsOnly = .lighting and
                                  not .settings.isNeutral() and
                                  not .settings.shadows.enabled and
                                  not hasSun and
                                  world.lightCount() > 0
            let viewport = pointLightsOnly and lightView ? LightViewport.from(deref lightView, world) : LightViewport{}
            for ref light in world.lights.records where light.live
            {
                let area = light.extentX > 0 or light.kind == .Tube or light.kind == .Rect or light.kind == .Disk
                punctualOnly = punctualOnly and not area
                if pointLightsOnly and (area or light.kind != .Point)
                {
                    // Use the same conservative bound as the cluster lists the shader reads.
                    pointLightsOnly = lightView and light.kind != .Directional and not viewport.boundOf(deref light).onScreen
                }

                if not punctualOnly and not pointLightsOnly
                {
                    break
                }
            }

            .punctualOnly    = punctualOnly
            .pointLightsOnly = pointLightsOnly
        }

        .visibilityFrame               = false
        .visibilityInGBuffer           = false
        let features = .device.features()
        .splitVisibilityActive = .splitVisibility and not pickOnly and not .settings.isNeutral() and
                                 .drawSamples == 1 and features.fragmentStores and not .bakedIrradianceTable.isBound() and
                                 cast(u64, width) * height <= features.maxStorageBufferBytes / #sizeof(Shading.StoredVisibilitySurface)
        if .splitVisibilityActive
        {
            if .device is Gpu.ITargetSelection as selection
            {
                var splitTarget = TargetDesc{width: width, height: height, samples: 1, format: .Rgba16Float, sampled: true}
                splitTarget = catch selection.selectTarget(splitTarget) orelse TargetDesc{format: .Rgba8}
                .splitVisibilityActive = splitTarget.format == .Rgba16Float
                if features.sampledDepth
                {
                    var depthTarget = splitTarget
                    depthTarget.sampledDepth = true
                    depthTarget = catch selection.selectTarget(depthTarget) orelse TargetDesc{format: .Rgba8}
                    .splitVisibilityActive = .splitVisibilityActive and depthTarget.format == .Rgba16Float
                }
            }
        }
        if not pickOnly
        {
            .visibilityWanted = .supportsVisibilityBuffer() and
                                VisibilityTiles.fitsPixels(width, height, .device.features().maxStorageBufferBytes)

            // A fog-only view can keep its depth and fog passes alongside a separate visibility
            // buffer. Use the combined material buffer when the screen-space lighting path needs it.
            .visibilityJoinsGBuffer = screenSpace and
                                      .settings.screenSpace.enabled and
                                      .visibilityWanted and
                                      .device.features().maxColorImages >= 4
        }

        .materialOnceActive = .materialOnce and not pickOnly and .splitVisibilityActive and .visibilityWanted and .visibilityJoinsGBuffer and
                              features.independentColorWrites and .settings.screenSpace.debugView != .Clusters

        if .splitVisibilityActive and .visibilityWanted
        {
            .prepareVisibilityLight()
        }

        // A view that draws into the visibility buffer stays there: a surface whose pipelines for it are not
        // ready waits, or keeps its classic level, rather than take the shading of every other one away.
        let keepsVisibility = not pickOnly and
                              .visibilityWanted and
                              .drawsVisibility and
                              .joinsVisibility == .visibilityJoinsGBuffer
        .visibilityFrame     = keepsVisibility
        .visibilityInGBuffer = keepsVisibility and .visibilityJoinsGBuffer

        // The resolves of the surfaces are not ready without the classification of the pixels.
        if let adoption = .pipelineAdoption where not pickOnly and .visibilityWanted
        {
            if .device.features().compute and not .visibilityTiles.ready()
            {
                .visibilityTiles.adoptPipelines(adoption)
            }
        }

        .visibilityRaster.active       = false
        .visibilityRaster.countedFrame = false
        .meshFrame                     = not pickOnly and .meshClustersFor(ref .settings)
        scope
        {
            let expand = .frameProfiler.beginJob("expand cluster draws", profileParent)
            defer .frameProfiler.endJob(expand)
            try .expandClusterDraws(world, viewProjection, screenSpace, frame, pickOnly)
        }

        .visibilityFrame = not pickOnly and .visibilityWanted
        .visibilityInGBuffer = .visibilityFrame and .visibilityJoinsGBuffer
        scope
        {
            let mark = .frameProfiler.beginJob("prepare visibility pipelines", profileParent)
            defer .frameProfiler.endJob(mark)
            if .deferredPipelines and
               .visibilityFrame and
               not keepsVisibility and
               not try .visibilityDrawsReady(world, frame)
            {
                .visibilityFrame     = false
                .visibilityInGBuffer = false
            }

            if not pickOnly
            {
                .drawsVisibility = .visibilityFrame
                .joinsVisibility = .visibilityInGBuffer
            }

            if let adoption = .pipelineAdoption where .visibilityFrame
            {
                let features = .device.features()
                if not .visibilityInGBuffer and
                   .settings.softwareRaster and
                   features.compute and
                   features.indirect and
                   features.fragmentInt64Atomics and
                   not .visibilityRaster.ready()
                {
                    .visibilityRaster.adoptPipelines(adoption)
                }
            }
        }

        let softwareRaster = .visibilityFrame and not .visibilityInGBuffer and .softwareRasterFor(ref .settings)
        .drawKeys.clear()
        .transparentKeys.clear()
        .drawPipelines.clear()
        .casterDraws.clear()
        .fadeDraws.clear()
        if advanceLevels
        {
            .levelFades.beginFrame()
        }

        .drawnTriangles  = 0
        .drawnRegions    = 0
        .shadowTriangles = 0
        var kept = 0_u64
        let drawsMark = .frameProfiler.beginJob("build camera draws", profileParent)
        defer .frameProfiler.endJob(drawsMark)
        // The views can bind different textures and attachments. Reuse selections only within this draw list.
        var readyPipelines: [16] struct {key: u64, value: CameraPipelines}
        for item, index in .drawItems where item.primitive < .primitives.count
        {
            let gpu       = ref .primitives[item.primitive]
            let pageLevel = .meshPageDrawLevels.isEmpty() ? NoLevel : .meshPageDrawLevels[index]
            if pageLevel == NoLevel and not gpu.indexCount
            {
                if not pickOnly
                {
                    .meshStreaming?.noteCameraBase(item.primitive, false)
                }

                continue
            }

            let material    = gpu.material
            let mirrored    = world.mirrored[item.instance]
            let deformed    = world.isDeformed(item.instance) and .deformation.deforms(item.primitive)
            let cellFade    = world.cellFades[item.instance]
            let transparent = .materials[material].transparent

            // A cluster of the camera's cut draws its packed page through the paged pipelines.
            let paged     = pageLevel != NoLevel and .meshLevels[pageLevel].packed
            var pipelines: CameraPipelines
            if not pickOnly
            {
                let variant      = (mirrored ? 1_u64 : 0) | (deformed ? 2_u64 : 0) |
                                   (cellFade != 0 ? 4_u64 : 0) | (paged ? 8_u64 : 0)
                let pipelineKey  = ((cast(u64, item.primitive) << 4) | variant) + 1
                let bucket       = (cast(u64, item.primitive) ^ variant) & (readyPipelines.count - 1)
                let cached       = ref readyPipelines[bucket]
                let alreadyReady = cached.key == pipelineKey
                pipelines = alreadyReady ? cached.value : try .cameraPipelines(gpu, mirrored, deformed, cellFade != 0, screenSpace, paged, profileParent: drawsMark)
                let ready = alreadyReady or try .cameraPipelinesReady(gpu, pipelines)
                if not gpu.indexCount
                {
                    .meshStreaming?.noteCameraBase(item.primitive, ready)
                }

                if not ready
                {
                    continue
                }

                // Another draw of this primitive can use the same ready pipelines. A pending
                // pipeline still gets another chance if it becomes available during the view.
                if not alreadyReady
                {
                    deref cached = {pipelineKey, pipelines}
                }
            }

            var shading    = pipelines.shading
            let depth      = pipelines.depth
            var gbuffer    = pipelines.gbuffer
            let visibility = pipelines.visibility

            // The resolve shades the draws whose triangles it can fetch: those of an undeformed
            // primitive, out of a cell fade, whatever level of detail draws them.
            let resolve = pipelines.resolve

            if pageLevel != NoLevel
            {
                .drawnRegions += 1
            }

            let choice = pageLevel == NoLevel ? .cameraLevels(world, item.instance, item.primitive, advanceLevels) : LevelChoice{level: pageLevel}
            let level  = choice.level

            // Use one complementary screen mask per group. Nested mesh transitions
            // keep advancing but draw only one of their levels during a cell fade.
            var fading = choice.next != NoLevel and cellFade == 0

            // A draw the resolve cannot shade takes its own shading in the forward pass. Until that one
            // is there, a mesh changes level at once: its look must not change for a fade.
            let isStored = resolve != PipelineCache.Missing and .visibilityStorage(gpu, level) != null
            if resolve != PipelineCache.Missing and (fading or not isStored)
            {
                let own    = try .pipelineFor(gpu, .Opaque, mirrored, false, false, paged, profileParent: drawsMark)
                let guides = try .unrecordedGBuffer(gpu, pipelines, true, mirrored, false, false, paged)
                let ready  = try .materialPipelineReady(own, ref .pipelines, optional: true)
                let isOwn  = ready and
                             .isOwnShading(own, resolve) and
                             (not .materialOnceActive or
                              guides == PipelineCache.Missing or
                              (.isOwnShading(guides, resolve) and .pipelines.key(guides).textureMask() == .pipelines.key(resolve).textureMask()))
                if isStored and not isOwn
                {
                    fading = false
                }
                else
                {
                    // The base shading, which is ready, stays until this one is.
                    shading = ready ? own : shading
                    gbuffer = guides
                }
            }

            let isRecorded = isStored and not fading and try .materialPipelineReady(resolve, ref .pipelines, optional: true)
            if isStored and not fading and not isRecorded
            {
                gbuffer = try .unrecordedGBuffer(gpu, pipelines, false, mirrored, false, false, paged)
            }

            .drawnTriangles  += (level == NoLevel ? gpu.indexCount : .meshLevels[level].indexCount) / 3
            .drawItems[kept] = deref item
            var key = 0_u64
            if transparent
            {
                let center   = world.transforms[item.instance].transformPoint(gpu.center)
                let distance = (center - eye).dot(forward)
                key = cast(u64, ~orderedBits(distance)) << 32
                .transparentKeys.add(key | kept)
            }
            else
            {
                key = ((cast(u64, shading) & PipelineMask) << PipelineShift) | ((cast(u64, item.primitive) & PrimitiveMask) << PrimitiveShift)
                .drawKeys.add(key | kept)
            }

            let pick = picking ? try .pipelineFor(gpu, .Picking, mirrored, deformed, cellFade != 0, paged, profileParent: drawsMark) : PipelineCache.Missing

            // The finer level always gets the low dither ranks, including after a reversal.
            let incomingMask = choice.next < level ? choice.fade : choice.fade - 1
            .drawPipelines.add(DrawPipelines{depth, shading, gbuffer, level, fading ? -incomingMask : cellFade, 0, pick, visibility})

            // An opaque cluster small enough for the meshlets of one mesh draw takes the mesh stages
            // in every pass of the camera that draws it.
            if .meshFrame and
               not transparent and
               not deformed and
               not fading and
               cellFade == 0 and
               level != NoLevel and
               .meshLevels[level].indexCount <= MeshClusterTable.MaxIndices
            {
                let state  = .drawPipelines.backPtr()
                let stages = try .cameraMeshPipelines(depth, shading, gbuffer, visibility)
                state.meshDepth      = stages.depth
                state.meshShading    = stages.shading
                state.meshGBuffer    = stages.gbuffer
                state.meshVisibility = stages.visibility
            }

            // The resolve shades the draws whose triangles it can fetch: the buffers of an
            // undeformed primitive or of one of its classic levels of detail, out of a crossfade.
            // The others, the packed cluster pages of the CPU's cut among them, keep their forward
            // shading.
            if isRecorded
            {
                // A masked draw whose alpha the software rasterization cannot read stays on the
                // hardware, as does a level the mesh stages draw with the clusters around it.
                let state = .drawPipelines.backPtr()
                state.resolve  = resolve
                state.software = softwareRaster and
                                 VisibilityRaster.rasterizes(.pipelines.key(resolve)) and
                                 state.meshVisibility == PipelineCache.Missing
            }

            // A crossfade draws the incoming level too, over the pixels the outgoing one leaves.
            if fading
            {
                .fadeDraws.add({source: cast(u32, kept), level: choice.next, fade: incomingMask, transparent: transparent, key: key})
                .drawnTriangles += .meshLevels[choice.next].indexCount / 3
            }

            kept += 1
        }

        .drawItems.resize(kept)

        // The incoming draws follow the compacted ones, sorted with them.
        for fade in .fadeDraws
        {
            let index = cast(u64, .drawItems.count)
            var state = .drawPipelines[fade.source]
            state.level = fade.level
            state.fade  = fade.fade
            let item = .drawItems[fade.source]
            .drawItems.add(item)
            .drawPipelines.add(state)
            if fade.transparent
            {
                .transparentKeys.add(fade.key | index)
            }
            else
            {
                .drawKeys.add(fade.key | index)
            }
        }
    }

    // Historical depth nominates candidates. Only an opaque draw retained in this
    // frame may prove that a candidate's entire projected bounds remain hidden.
    mtd cullOccludedDraws(world: *const RenderWorld, frame: *const CameraFrame, picking: bool)
        where ends .drawKeys
        where ends .drawOccluders
    {
        .viewState.occludedDraws = 0
        let feedback = ref .viewState.occlusion
        if picking or feedback.candidates.isEmpty() or not .hasStreamingDemand()
        {
            return
        }

        const MaxOccluders = 32
        .drawOccluders.clear()
        .drawOccluders.reserve(MaxOccluders)
        var smallest = 0_u64
        for key in .drawKeys
        {
            let index = key & DrawIndexMask
            let item  = .drawItems[index]
            let gpu   = ref .primitives[item.primitive]
            if not gpu.occluder.count or
               .drawPipelines[index].fade != 0 or
               world.isDeformed(item.instance) or
               .drawPipelines[index].level != NoLevel or
               feedback.candidates.contains(item.id())
            {
                continue
            }

            let proof = gpu.occluder.project(world.transforms[item.instance], frame.viewProjection, world.mirrored[item.instance], ShaderKey{gpu.key}.has(ShaderKey.DoubleSidedBit))
            if proof.score <= 0
            {
                continue
            }

            if .drawOccluders.count < MaxOccluders
            {
                if .drawOccluders.isEmpty() or proof.score < .drawOccluders[smallest].score
                {
                    smallest = .drawOccluders.count
                }

                .drawOccluders.add(proof)
                continue
            }

            // Most surfaces lose to the retained ones. Find a new cutoff only on replacement.
            if proof.score > .drawOccluders[smallest].score
            {
                .drawOccluders[smallest] = proof
                smallest = 0
                for existing, i in .drawOccluders where existing.score < .drawOccluders[smallest].score
                {
                    smallest = i
                }
            }
        }

        if .drawOccluders.isEmpty()
        {
            return
        }

        let padding = Vector2{4_f32 / frame.width, 4_f32 / frame.height}
        var kept    = 0_u64
        for key in .drawKeys
        {
            let index = key & DrawIndexMask
            let item  = .drawItems[index]
            if feedback.candidates.contains(item.id()) and not world.isDeformed(item.instance)
            {
                let gpu     = ref .primitives[item.primitive]
                let level   = .drawPipelines[index].level
                let box     = level == NoLevel ? gpu.drawBounds : .meshLevels[level].drawBounds
                let bounds  = OccludedDrawBounds.of(box, world.transforms[item.instance], frame.viewProjection)
                var covered = false
                for ref proof in .drawOccluders where proof.covers(bounds, padding)
                {
                    covered = true
                    break
                }

                if covered
                {
                    .viewState.occludedDraws += 1
                    .drawnTriangles -= (level == NoLevel ? gpu.indexCount : .meshLevels[level].indexCount) / 3
                    continue
                }
            }

            .drawKeys[kept] = key
            kept += 1
        }

        .drawKeys.resize(kept)
    }
}

// Draw indices fill the low 32 bits and are assigned in order. A stable radix sort of the high
// bytes keeps the full key order, including ties in material or distance.
internal func sortDrawKeys(keys, scratch: *Array!{u64})
    where keys keeps scratch
    where scratch keeps keys
    where ends scratch
{
    if keys.count < 4096
    {
        keys.sort()
        return
    }

    var counts: [4, 256] u64
    var varying  = 0_u32
    let firstKey = cast(u32, keys[0] >> 32)
    var previous = 0_u64
    for key in keys.toSlice()
    {
        let index = key & Renderer.DrawIndexMask
        if index < previous
        {
            keys.sort()
            return
        }

        previous = index
        let group = cast(u32, key >> 32)
        varying |= group ^ firstKey
        counts[0, group & 255]         += 1
        counts[1, (group >> 8) & 255]  += 1
        counts[2, (group >> 16) & 255] += 1
        counts[3, group >> 24]         += 1
    }

    if not varying
    {
        return
    }

    scratch.resize(keys.count)
    var source  = keys.toSlice()
    var target  = scratch.toSlice()
    var swapped = false
    for byte in 4
    {
        let shift = cast(u32, byte * 8)
        if not ((varying >> shift) & 255)
        {
            continue
        }

        // Convert the selected byte's counts into offsets and scatter in input order.
        var sum = 0_u64
        for digit in 256
        {
            let count = counts[byte, digit]
            counts[byte, digit] = sum
            sum += count
        }

        for key in source
        {
            let digit  = (key >> (32 + shift)) & 255
            let offset = ref counts[byte, digit]
            target[deref offset] = key
            deref offset         += 1
        }

        swap(ref source, ref target)
        swapped = not swapped
    }

    if swapped
    {
        swap(keys, scratch)
    }
}

// Returns bits of `value` that sort as the value does, negative values included.
internal func orderedBits(value: f32)->u32
{
    let bits = cast #bit (u32, value)
    return (bits & 0x8000_0000) ? ~bits : bits | 0x8000_0000
}

impl Renderer
{
    // Layout of an opaque draw sort key, from the most significant bit: a pipeline grouping
    // hint, a primitive grouping hint, then the draw index. Higher pipeline and primitive bits
    // may collide; recording and instance batching still compare the complete draw state.
    internal const PipelineShift = 50_u64

    internal const PipelineMask = (1_u64 << 14) - 1

    internal const PrimitiveShift = 32_u64

    internal const PrimitiveMask = (1_u64 << 18) - 1

    internal const DrawIndexMask = (1_u64 << 32) - 1
}
