#global public

using Core, Core.Math

impl Renderer
{
    // Returns the counters of the virtual shadow maps for the newest frame the GPU completed.
    //
    // The GPU allocates and draws the pages in the frame that asks for them; the counters reach
    // the CPU once that frame completed, which waiting for its output ensures. They are zero
    // when the frame shadowed its directional lights through cascades
    // ([[Prism.VirtualShadowSettings]]).
    mtd virtualShadowStats()->VirtualShadowStats
    {
        .shadows.virtual.poll(.device, .profileCapture)
        return .shadows.virtual.stats
    }
}

internal impl Renderer
{
    // Redraw the atlas with the new bias and update pipelines that bake that bias.
    // Caster indices stay valid across a replacement.
    mtd refreshShadowBias() fail
    {
        let bias = Vector2{.settings.shadows.depthBias, .settings.shadows.slopeBias}
        if .shadowBiasValid and bias.x == .shadowBias.x and bias.y == .shadowBias.y
        {
            return
        }

        // Retry the whole set if a pipeline fails midway, even if the caller
        // changes back to the previous settings before the next frame.
        .shadowBiasValid       = false
        .shadows.dropsViews = true
        .shadows.virtual.redrawDrawn()
        if not .device.features().dynamicDepthBias
        {
            let indexed = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
            let meshed  = .activeView.isValid() ? ref .viewState.shadowMeshPipelines : ref .meshPipelines
            try .rebuildShadowBias(indexed, mesh: false)
            try .rebuildShadowBias(meshed, mesh: true)
        }

        .shadowBias      = bias
        .shadowBiasValid = true
    }

    private mtd rebuildShadowBias(cache: *PipelineCache, mesh: bool) fail
    {
        for index in cast(u32, cache.count()) where cache.key(index).pass() == .Shadow and cache.canonicalIndex(index) == index
        {
            .device.destroyPipeline(cache.replace(index, try .compile(cache.key(index), mesh)))
        }
    }

    // Returns the cascades the frame draws for the directional light whose shadow it traces.
    //
    // The opaque surfaces take the traced shadow; a multisampled edge that shades another surface
    // than its pixel holds takes it from the neighbor pixel of the nearest depth. The transparent
    // surfaces sample the shadow at points the traced shadow does not hold, so they keep the
    // cascades of the settings. Fog cells and water caustics also sample light away from the
    // visible surfaces. They keep one cascade over the whole depth.
    mtd const tracedCascades(prepared: *const ViewPreparation, water: [..] const WaterSurface)->TracedCascades
    {
        if not prepared.tracesShadow or not .transparentKeys.isEmpty()
        {
            return {}
        }

        let slot = .lightGrid.brightestDirectional()
        if prepared.fogShadows
        {
            return {slot, .settings.shadows.cascadeSize, 1}
        }

        for ref body in water where body.rippleStrength > 0 or body.simulation.texture.isValid()
        {
            return {slot, .settings.shadows.cascadeSize, 1}
        }

        return {slot}
    }

    // Lists the changed instances with a light-filtering caster, while the filter pools hold tints.
    private mtd movedShadowFilters(world: *const RenderWorld)
    {
        let virtual = ref .shadows.virtual
        virtual.filtering.clear()
        if not virtual.filterPool.isValid() or not virtual.cursor.origin
        {
            return
        }

        if not virtual.changedCasters(world, ref virtual.filtering)
        {
            virtual.filtering.clear()
            return
        }

        var kept = 0_u64
        for index in virtual.filtering.count
        {
            let slot = virtual.filtering[index]
            if .castsShadowFilter(world, slot)
            {
                virtual.filtering[kept] = slot
                kept += 1
            }
        }

        virtual.filtering.resize(kept)
    }

    mtd const castsShadowFilter(world: *const RenderWorld, slot: u32)->bool
    {
        if slot >= world.meshes.count or world.meshes[slot] == NoMesh
        {
            return false
        }

        let mesh = world.meshes[slot]
        for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1]
        {
            if .materials[.primitives[primitive].material].filtersLight
            {
                return true
            }
        }

        return false
    }

    // Returns what the virtual shadow maps of the frame need, after taking the newest marks the GPU
    // completed: inactive unless the settings ask for them and the device can draw them. Each view
    // of the renderer has virtual shadow maps of its own, in its state. A light whose pages serve
    // the frame draws no cascade: the volumetric fog and the transparent surfaces read and mark
    // the pages too, unless the device cannot write from fragment shaders, where the light keeps
    // its cascades for the transparent surfaces. The filter pools exist while the scene holds
    // casters that filter light.
    mtd prepareVirtualShadows(world: *const RenderWorld, fogTile: u32, samples = 0_u32)->VirtualShadowFrame fail
        where result from me or world
        where ends .shadows
    {
        if not VirtualShadowMaps.supports(.settings.shadows, samples ? samples : .settings.samples, .device.features())
        {
            return {}
        }

        // The cascades serve an interactive view until its first pages can draw.
        let maps = ref .shadows.virtual
        if .pipelineAdoption and maps.buildsGpu(.device)
        {
            return {}
        }

        let settings = .settings.shadows.virtual
        let size     = VirtualShadowMaps.poolColumns(settings.poolSize) * VirtualShadowMaps.PageTexels
        if maps.poolSize != size
        {
            let now = Time.monotonicMilliseconds()
            if size != maps.poolRetrySize or now >= maps.poolRetryAt
            {
                catch maps.prepare(.device, settings) as error
                {
                    if not .lightingFallbacks or not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }

                    // Keep the resident pages on a denied resize. A cold view uses cascades
                    // until it can afford a pool, without requesting it again every frame.
                    maps.poolRetrySize = size
                    maps.poolRetryAt   = now + VirtualShadowMaps.PoolRetryMs
                }
            }

            if not maps.pool.isValid()
            {
                return {}
            }
        }

        try .shadows.virtual.prepareGpu(.device)
        try .shadows.virtual.prepareFilters(.device, .thinShadows)
        .shadows.virtual.filterSampler = .clampEntry.index
        .shadows.virtual.poll(.device, .profileCapture)
        if .streamScheduler and not .fixedFrameSeconds
        {
            let rows = .frameProfiler.hasFrameStats() ? .frameProfiler.frameStats().passMs("virtual shadow row") : 0
            let allocation = .frameProfiler.hasFrameStats() ? .frameProfiler.frameStats().passMs("virtual shadow allocation") : 0
            // Enough room to filter each page even when every grant goes to
            // the densest view. Time feedback alone reacts after a spike.
            let pages = shadowBinPages(shadowBinRoom(.deviceMemory), maps.binPeak, settings.fullPagesPerFrame)
            maps.pacePages(world.lifetime, pages, rows + allocation, .settings.targetMs())
        }
        else
        {
            maps.fullQuota = 0
        }
        .streamedCasterChanges(world, StreamingFrameBudget.start(maps.fullQuota != 0, .settings.targetMs()))
        maps.materialTime = .viewPreparation.frame.materialTime
        .movedShadowFilters(world)

        // The volumetric fog reads and marks the pages, and so do the transparent surfaces where
        // fragment shaders write; elsewhere they keep the cascades. The fog marks its cells before
        // the allocation, each asking for the level of its tile of pixels, as far as the fog
        // reaches; the transparent surfaces mark after it, for the next frame.
        let cascades: u32 = not .transparentKeys.isEmpty() and not .device.features().fragmentStores ? Swag.U32.Max : 0
        let fog           = .settings.volumetricFog
        let fogged        = fogTile != 0 and fog.hasMedium(world.fogVolumeCount())
        let lateReach     = fogged ? cast(u32, Math.ceil(Math.log2(cast(f32, fogTile)))) : 0
        let lateFar       = fogged ? Math.max(fog.maxDistance, 0.01) : 0
        return {active: true, world: world, cascades: cascades, lateReach: lateReach, lateFar: lateFar, streamed: .shadows.virtual.streamed.toSlice(),
                filtering: .shadows.virtual.filtering.toSlice()}
    }

    // A replacement mask or filter changes every shadow level of the
    // primitive, even when its geometry was resident from the start.
    mtd streamedCasterChanges(world: *const RenderWorld, slice: StreamingFrameBudget = {})
    {
        let virtual = ref .shadows.virtual
        virtual.streamed.clear()
        virtual.streamedParts.clear()

        // The pages drawn coarser than now needed stay until they are drawn again.
        let casterScale = .meshStreaming ? .meshStreaming.shadowScale.scale : 1
        if casterScale < virtual.casterScale
        {
            virtual.redrawDrawn()
        }

        virtual.casterScale = casterScale
        let changed = ref virtual.fallbackCasters
        defer changed.clear()
        if .meshStreaming
        {
            .streamedGeometryChanges()
        }

        if virtual.streamWorld != world.lifetime
        {
            virtual.streamWorld = world.lifetime
            virtual.streamPartUs = 0
            virtual.streamSlot = 0
            virtual.streamPrimitive = 0
            virtual.streamLevels.clear()
            virtual.repeatLevels.clear()
        }

        // Coalesce arrivals by primitive. A second sweep covers placements
        // already visited when another level arrived. Never queue transforms.
        if changed.count or virtual.retextured.count
        {
            let levels = virtual.streamLevels.count ? ref virtual.repeatLevels : ref virtual.streamLevels
            levels.resize(.primitives.count)
            for primitive, index in .primitives
            {
                if virtual.retextured.contains(primitive.material)
                {
                    levels[index] = Swag.U32.Max
                }
                else if .meshStreaming and changed.contains(cast(u32, index))
                {
                    let mesh = .meshStreaming.byPrimitive[index]
                    levels[index] |= mesh < virtual.geometry.count ? virtual.geometry[mesh].dirty : Swag.U32.Max
                }
            }

            virtual.retextured.clear()
            for ref entry in virtual.geometry
            {
                entry.dirty = 0
            }
        }

        if not virtual.streamLevels.count
        {
            return
        }

        // Most slots place nothing that changed: the clock, slower than such a slot, is read once for several.
        const ClockSlots = 64_u64
        let initial = virtual.streamSlot
        while virtual.streamSlot < world.meshes.count
        {
            let visited = virtual.streamSlot - initial
            if visited and visited % ClockSlots == 0 and not slice.hasRoom(virtual.streamPartUs * cast(f64, virtual.streamedParts.count))
            {
                return
            }

            let slot = virtual.streamSlot
            let mesh = world.meshes[slot]
            if mesh == NoMesh or mesh + 1 >= world.meshFirst.count
            {
                virtual.streamSlot += 1
                virtual.streamPrimitive = 0
                continue
            }

            let first = virtual.streamedParts.count
            let start = Math.max(virtual.streamPrimitive, world.meshFirst[mesh])
            for primitive in start until world.meshFirst[mesh + 1] where primitive < virtual.streamLevels.count
            {
                let levels = virtual.streamLevels[primitive]
                if not levels
                {
                    continue
                }

                let box = world.primitiveBoxes[primitive]
                virtual.streamedParts.add({world.windBox(box.isEmpty() ? world.localBox(slot) : box, slot), world.transforms[slot], levels})
                if not slice.hasRoom(virtual.streamPartUs * cast(f64, virtual.streamedParts.count))
                {
                    virtual.streamed.add(cast(u32, slot))
                    virtual.streamPrimitive = primitive + 1
                    return
                }
            }

            if virtual.streamedParts.count != first
            {
                virtual.streamed.add(cast(u32, slot))
            }

            virtual.streamPrimitive = 0
            virtual.streamSlot += 1
        }

        if virtual.streamSlot >= world.meshes.count
        {
            virtual.streamSlot = 0
            virtual.streamPrimitive = 0
            virtual.streamLevels = #move virtual.repeatLevels
        }
    }

    // A finer level or new cluster can improve the depth. Eviction alone
    // leaves that depth usable without its source.
    private mtd streamedGeometryChanges()
    {
        let virtual   = ref .shadows.virtual
        let changed   = ref virtual.fallbackCasters
        let streaming = unwrap .meshStreaming
        virtual.geometry.resize(streaming.meshes.count)
        for mesh, index in streaming.meshes where mesh.primitive < .primitives.count
        {
            let gpu     = ref .primitives[mesh.primitive]
            let held    = VirtualGeometry{gpu.levelResident, gpu.indexCount, mesh.clusters.residency}
            let last    = ref virtual.geometry[index]
            let tracked = last.tracked and
                          .settings.gpuCulling and
                          .settings.gpuShadowCulling and
                          .seedsClusterCut(mesh.primitive)
            if changed.contains(mesh.primitive)
            {
                last.dirty = Swag.U32.Max
            }

            if held.resident < last.resident or (held.resident == last.resident and held.indexCount != last.indexCount)
            {
                last.dirty   |= tracked ? last.classic : Swag.U32.Max
                last.classic = 0
            }

            if held.clusters != last.clusters
            {
                last.clusterArrived(held.clusters, tracked)
            }

            if last.dirty
            {
                discard changed.add(mesh.primitive)
            }

            last.resident   = held.resident
            last.indexCount = held.indexCount
            last.tracked    = tracked
        }
    }

    // Leaves retained, among the planned views of the shadow atlas, those that show what a new
    // draw would: an arrival of streamed geometry or of a texture that masks or filters light
    // draws the views that see its casters again, and so does a change of the texels their
    // levels are chosen from.
    //
    // A caster asks for its geometry where it is drawn. The views of a streamed scene thus draw
    // [[ShadowView.SettledDraws]] times before they are retained, then again every
    // [[ShadowView.RetainedPlans]] plans, which keeps that demand alive and takes the detail that
    // arrived for a lamp. Those of the local lights take turns, a few each frame: their tiles hold a
    // complete shadow meanwhile. While the mesh memory is tight, nothing renews that demand, and only a
    // lamp whose casters gained detail draws again.
    mtd retainSettledShadows(world: *const RenderWorld)
        where ends .shadows
    {
        if not .viewPreparation.retainShadows
        {
            return
        }

        let shadows   = ref .shadows
        let views     = shadows.views.toSlice()[0 until shadows.viewCount]
        let short     = shadows.castersShort
        let streaming = .meshStreaming
        let streams   = streaming and streaming.active.items.count != 0
        shadows.castersShort = false
        if streams
        {
            let stale = shadows.cutsOnGpu != .gpuCulling.cutsOnGpu or
                        shadows.levelError != .meshShadowError
            shadows.cutsOnGpu  = .gpuCulling.cutsOnGpu
            shadows.levelError = .meshShadowError
            for ref view in views where not view.paged
            {
                let texels = shadowTexels(view).pixels
                if stale or view.texels != texels
                {
                    view.draws = 0
                }
                else if short and view.drawnFrame >= shadows.shortPlan
                {
                    // The room has already grown to what this view asked for: one more draw completes it.
                    view.draws = Math.min(view.draws, ShadowView.SettledDraws - 1)
                }

                view.texels = texels
            }

            .improvedCasters()
        }

        // The views of lights out of sight change with their casters too.
        .dropChangedCasters(world, shadows.views.toSlice())
        let settled = streams ? ShadowView.SettledDraws : 1
        let plan    = streams ? streaming!.plans : 0
        let renews  = streams and not .isMeshMemoryTight()
        shadows.redraws.clear()
        for ref view, index in views where view.retained and not view.paged
        {
            if view.draws < settled or ((renews or view.gained) and plan - view.drawnPlan >= ShadowView.RetainedPlans)
            {
                // What the tile of a lamp holds serves until its turn comes. A cascade moves with the
                // camera: it has no such turn.
                view.retained = streams and view.light != 0
                if view.retained
                {
                    shadows.redraws.add(cast(u32, index))
                }
            }
        }

        shadows.redraws.sort(func|views|(a, b: u32)->s32 => views[a].drawnFrame != views[b].drawnFrame ? views[a].drawnFrame <=> views[b].drawnFrame : a <=> b)
        for index in Math.min(shadows.redraws.count, cast(u64, Math.max(.settings.shadows.localViews / ShadowView.RedrawShare, 1)))
        {
            views[shadows.redraws[index]].retained = false
        }

        shadows.frame += 1
        for ref view in views where not view.paged and not view.retained
        {
            view.draws      += 1
            view.drawnPlan  = plan
            view.gained     = false
            view.drawnFrame = shadows.frame
        }
    }

    // Lists in `shadows.changedCasters` the primitives whose streamed geometry improved since the
    // last call.
    private mtd improvedCasters()
    {
        let shadows   = ref .shadows
        let streaming = unwrap .meshStreaming
        shadows.geometry.resize(streaming.meshes.count)
        for ref mesh, index in streaming.meshes where mesh.primitive < .primitives.count
        {
            let gpu  = ref .primitives[mesh.primitive]
            let next = CasterGeometry{gpu.levelResident, gpu.indexCount, mesh.clusters.residency}
            if shadows.geometry[index].improves(next)
            {
                discard shadows.changedCasters.add(mesh.primitive)
            }

            shadows.geometry[index] = next
        }
    }

    // Makes `views` draw again where they see a caster of `shadows.changedCasters` or one of a
    // material of `retexturedCasters`, and clears both.
    private mtd dropChangedCasters(world: *const RenderWorld, views: [..] ShadowView)
    {
        let changed     = ref .shadows.changedCasters
        let retextured  = ref .retexturedCasters
        let materialChanged = world.hasDisplacement and .shadows.materialTime != .viewPreparation.frame.materialTime
        .shadows.materialTime = .viewPreparation.frame.materialTime
        let windy       = world.hasWind()
        let windChanged = .shadows.windRevision != world.windRevision and (windy or .shadows.windActive)
        .shadows.windActive   = windy
        .shadows.windRevision = world.windRevision
        if .shadows.meshWindRevision != world.meshWindRevision
        {
            .shadows.meshWindRevision = world.meshWindRevision
            for ref view in views where not view.paged
            {
                view.draws = 0
            }
        }

        if not changed.count and not retextured.count and not windChanged and not materialChanged
        {
            return
        }

        // Virtual pages track changes independently. Only existing atlas draws can
        // be invalidated here, and once the last one is gone the sweep is done.
        defer changed.clear()
        defer retextured.clear()
        var remaining = 0_u64
        for ref view in views where view.draws and not view.paged
        {
            remaining += 1
        }

        let moves = windChanged or materialChanged
        if not remaining and not moves
        {
            return
        }

        for mesh, slot in world.meshes where mesh != NoMesh and mesh + 1 < world.meshFirst.count
        {
            let bent  = windChanged and world.windReach(slot) > 0
            var casts = false
            var moved = bent
            var recut = false
            for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1] where primitive < .primitives.count
            {
                let material = .primitives[primitive].material
                let displaced = materialChanged and .materials[material].displaced
                moved = moved or displaced
                recut = recut or (not .materials[material].castsNoShadow and retextured.contains(material))
                casts = casts or
                        (not .materials[material].castsNoShadow and
                         (bent or displaced or changed.contains(primitive) or retextured.contains(material)))
            }

            if not casts
            {
                continue
            }

            // The shadow of a lamp takes the detail that arrived at its next renewal. While the camera moves, some
            // caster gains detail at every frame: to draw again for each would leave every lamp unsettled.
            for ref view in views where (view.draws or moved) and not view.paged
            {
                if view.planes.classify(world.boxes[slot]) != .Outside
                {
                    if view.light and not moved and not recut
                    {
                        view.gained = true
                        continue
                    }

                    // The shadow of a caster that moved is wrong at once. That of one which gained
                    // detail serves until the view draws again.
                    view.retained = view.retained and not moved
                    view.drawn    = view.drawn and not moved
                    remaining     -= view.draws ? 1 : 0
                    view.draws    = 0
                    if not remaining and not moves
                    {
                        return
                    }
                }
            }
        }
    }

    mtd uploadLights(world: *const RenderWorld, views: u64) fail
    {
        for index in views
        {
            let shadow = ref .shadows.views[index]
            try .addShadowDraws(world, shadow, index)

            // A page whose light-filtering casters overlap peels them into the second filter pool.
            if shadow.paged
            {
                if shadow.filterKeys.count > 1
                {
                    try .shadows.virtual.prepareSecondFilter(.device)
                }

                continue
            }

            if shadow.filtered
            {
                if not shadow.retained
                {
                    try shadow.prepareFilter(.device)
                }

                .lightGrid.shadowViews[index].filter.x = shadow.filterEntry.index
                .lightGrid.shadowViews[index].filter.y = .clampEntry.index
                .lightGrid.shadowViews[index].second.x = shadow.secondEntry.isValid() ? shadow.secondEntry.index : 0
            }
        }

        // Surfaces under the volumetric fog receive the directional light its height profile lets
        // through, up to the same reach as the fog's own light.
        let fog = ref .settings.volumetricFog
        .lightGrid.header.medium = fog.enabled and fog.dimsSunlight and fog.density > 0
                                   ? cast(Shading.F32x4, [fog.density, fog.baseHeight, Math.max(fog.heightFalloff, 0), Math.max(fog.maxDistance, 0.01)])
                                   : cast(Shading.F32x4, [0, 0, 0, 0])
    }

    // Writes the light data of the frame in frame slot `slot`, once the GPU has finished the frame
    // that last used it, with the pipelines of the GPU cluster build when it lists the clusters.
    mtd writeLightData(slot: u32) fail
    {
        try .lightGrid.upload(.device, slot, .frames.frameCount())
        if .lightGrid.clustersOnGpu
        {
            try .lightGrid.prepareClusters(.device)
        }
    }

    // Allocates the probe volume of the frame when the settings ask for it, or releases
    // it. The shading passes read it, so their pipelines are resolved again when that changes.
    mtd prepareGlobalIllumination() fail
    {
        if .wantsGlobalIllumination()
        {
            // An interactive view draws without its probes rather than wait for their passes.
            if .pipelineAdoption and not .globalIllumination.active and .globalIllumination.buildsPasses(.device, .settings.globalIllumination)
            {
                return
            }

            var settings  = .settings.globalIllumination
            let automatic = settings.probeSpacing <= 0
            settings.retainScrolledProbes = settings.retainScrolledProbes or automatic
            settings.probeSpacing         = sceneProbeSpacing(settings, .probeSceneBounds)
            try .globalIllumination.prepare(.device, settings, automatic)
            .globalIllumination.active = true
        }
        else if .globalIllumination.active
        {
            .globalIllumination.release(.device)
        }
    }

    // Whether a frame without neutral lighting runs the probe volume: when the settings ask for
    // it, the renderer lights the scene and the device supports it.
    mtd const wantsGlobalIllumination()->bool
    {
        return .settings.globalIllumination.enabled and
               .lighting and
               GlobalIllumination.isSupported(.device)
    }

    // Whether a frame with screen-space lighting traces its reflections through the scene: when
    // the settings ask for them, the device can, and the scene was uploaded for tracing.
    mtd const tracesReflections()->bool
    {
        return .settings.tracedReflections.enabled and
               TracedReflections.supports(.device.features()) and
               .rayScene.uploaded
    }

    // Whether the frame runs the emissive lighting: when the settings ask for it and the traced
    // scene holds emissive triangles.
    mtd const tracesEmissive()->bool => .settings.emissiveLights and .rayScene.uploaded and .rayScene.hasLights()

    // While streamed acceleration structures come online, leave GPU time for the base view
    // and its uploads.
    mtd const awaitsStreamedAcceleration()->bool
    {
        return .deferredPipelines and
               .meshStreaming and
               .rayStructures.isBuilt() and
               not .rayStructures.incompleteProxies and
               not .rayScene.frame.hasTop()
    }

    // Whether the frame has no top level yet while the device prepares one. The passes that
    // trace whole materials wait for it: their software variants take longer to compile.
    mtd const awaitsTopLevel()->bool => .topPending or .awaitsStreamedAcceleration()

    // Sends the constants of the probe volume of the frame seen through `frame`, and prepares the
    // traced scene for its trace unless the emissive lighting, when `prepared`, already did.
    // Returns whether the probes are traced: when the volume is on and the scene was uploaded for
    // tracing, which needs the settings to ask for the volume before the upload.
    mtd prepareProbeTracing(world: *const RenderWorld, frame: Shading.FrameConstants, toLight: Vector3, prepared: bool)->bool fail
    {
        if not .globalIllumination.active
        {
            return false
        }

        if not .tracesProbes()
        {
            try .globalIllumination.writeConstants(.device)
            return false
        }

        if not prepared
        {
            try .prepareStillTracedFrame(world, frame, toLight)
        }

        if not try .globalIllumination.prepareTrace(.device, ref .rayScene, .probeRayQueries, prepared, .activity, .meshStreaming != null, .awaitsTopLevel(), .deferredPipelines)
        {
            try .globalIllumination.writeConstants(.device)
            return false
        }

        let screen = .settings.screenSpace
        if screen.enabled and screen.diffuse.enabled and screen.diffuse.finalGather == .Adaptive
        {
            .globalIllumination.limitSettledUpdates()
        }

        if .meshStreaming and
           .probeRayQueries and
           not .globalIllumination.traceRayQuery and
           .rayStructures.isBuilt()
        {
            // While the hardware path starts, spread software probe updates over more frames.
            let probes = ref .globalIllumination
            probes.constants.rays[2] = Math.min(probes.constants.rays[2], 8 * probes.volume.raysPerProbe)
        }

        try .globalIllumination.writeConstants(.device)
        return true
    }

    // Prepares the traced reflections of a frame of `width` by `height` pixels seen through
    // `frame`, and the traced scene for their trace unless the emissive lighting or the probes,
    // when `prepared`, already did. Returns whether the frame traces them: when the settings ask
    // for them, the device can, and the scene was uploaded for tracing.
    mtd prepareReflectionTracing(world: *const RenderWorld, frame: Shading.FrameConstants, toLight: Vector3, prepared: bool, width, height: u32)->bool fail
    {
        if not .tracesReflections()
        {
            return false
        }

        if not prepared
        {
            try .prepareStillTracedFrame(world, frame, toLight)
        }

        if .awaitsTopLevel()
        {
            return false
        }

        let hardware = .rayScene.frame.hasTop()
        let virtualBaseColor = not .virtualTextureMounts.isEmpty()
        let factors = not virtualBaseColor and GlobalIllumination.factorTrace(ref .rayScene)
        let unlit    = not virtualBaseColor and .rayScene.onlyUnlitSurfaces()
        let emitters = not virtualBaseColor and GlobalIllumination.emitterFactorTrace(ref .rayScene)
        if let device = .deferredPipelines where not .tracedReflections.adoptPipelines(device, hardware, .rayScene.traceMaterials,
                                                                                     virtualBaseColor, factors: factors, unlit: unlit, emitterFactors: emitters)
        {
            return false
        }

        try .tracedReflections.prepare(.device, .settings.tracedReflections, .settings.screenSpace, width, height, hardware, .deferredPipelines != null,
                                       .rayScene.traceMaterials, virtualBaseColor, factors: factors, unlit: unlit, emitterFactors: emitters)
        return true
    }

    // Prepares the emissive lighting of a frame seen through `frame` with the sub-pixel offset `jitter`,
    // whose headlight shines toward -`toLight`. Returns whether the frame runs it: when the settings ask for it and the
    // traced scene holds emissive triangles and there is room for the lighting grid.
    mtd prepareEmissiveLighting(world: *const RenderWorld, frame: Shading.FrameConstants, jitter: Vector2, toLight: Vector3, width, height: u32)->bool fail
    {
        if not .tracesEmissive()
        {
            .emissiveLighting.restart()
            return false
        }

        var traced: Shading.TraceFrame
        traced.viewProjection         = frame.viewProjection
        traced.inverseViewProjection  = frame.inverseViewProjection
        traced.previousViewProjection = columnsOf(.emissiveLighting.previous(matrixOf(frame.viewProjection)))
        traced.jitterStep             = .emissiveLighting.jitterStep(jitter)
        traced.counts[3]              = Shading.FrameEmittersLit
        traced.cameraPosition         = [frame.cameraPosition.x, frame.cameraPosition.y, frame.cameraPosition.z, .settings.exposure.scale]
        traced.lens                   = frame.lens
        try .prepareTracedFrame(world, traced, toLight)
        if .awaitsStreamedAcceleration()
        {
            .emissiveLighting.restart()
            return false
        }

        if not .emissiveLighting.isCreated()
        {
            if let device = .deferredPipelines
            {
                for ref pipeline, pass in .emissiveLighting.pipelines where not pipeline.isValid()
                {
                    deref pipeline = device.adoptCompute(EmissiveLighting.pipelineDesc(device, cast(u32, pass)))
                }

                if not .emissiveLighting.isCreated()
                {
                    .emissiveLighting.restart()
                    return false
                }
            }
            else
            {
                .emissiveLighting = try EmissiveLighting.create(.device)
            }
        }

        if not try .emissiveLighting.prepare(.device, width, height)
        {
            .emissiveLighting.restart()
            return false
        }

        .emissiveLighting.advance(ref .rayScene, matrixOf(frame.viewProjection), jitter)
        return true
    }
}

// One caster of a shadow view, as [[Renderer.addShadowDraws]] finds it.
struct ShadowCaster
{
    item:     DrawItem
    pipeline: u32
    level:    u32     // Entry of `Renderer.meshLevels`, or `NoLevel`.
    offset:   f32     // Distance it moves away from the light, a value of [[casterOffsetStep]].
    filters:  bool
    moving:   bool
}

// Returns the distance a caster moves away from the light for an error of `offset`: the next of
// four steps an octave, at most a quarter farther.
//
// The error follows the scale of the instance. Without the steps, the instances of one level
// scaled at random would each need a draw of their own.
func casterOffsetStep(offset: f32)->f32 => Shading.steppedCasterOffset(offset)

private impl Renderer
{
    // Adds the depth and filter casters culled against `view`, shadow view `index`, to the draw
    // lists of the frame, with their shadow pipelines, and lists them in the view's keys, by
    // pipeline and primitive. Deformed instances cast the shape the camera sees. When the frame
    // cuts its clusters on the GPU, the casters of dense primitives go to the GPU's cut instead
    // ([[queueShadowClusterCut]]). A page of a virtual shadow map lists the casters of its moving
    // instances apart, in `dynamicKeys`, which it draws over the static depths of its page.
    mtd addShadowDraws(world: *const RenderWorld, view: *ShadowView, index: u64) fail
    {
        view.keys.clear()
        view.filterKeys.clear()
        view.dynamicKeys.clear()
        if view.retained
        {
            return
        }

        view.filtered = false
        .shadowCasters.clear()
        defer .listShadowCasters(view)
        for item in view.items where item.primitive < .primitives.count
        {
            let gpu      = ref .primitives[item.primitive]
            let material = ref .materials[gpu.material]
            if material.castsNoShadow
            {
                continue
            }

            // A page of a virtual shadow map draws its light-filtering casters into the filter
            // pools, when they exist.
            let deformed = world.isDeformed(item.instance) and .deformation.deforms(item.primitive)
            let filters  = material.filtersLight
            if filters and view.paged and not .shadows.virtual.filterPool.isValid()
            {
                continue
            }

            let cache  = not filters and .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
            let moving = view.paged and not filters and world.isMoving(item.instance)

            // A dense primitive casts the clusters of a cut of its hierarchy where that is cheaper,
            // cut on the GPU when the frame cuts there, through the paged pipeline that decodes
            // their packed pages.
            let mirrored = material.frontFaceShadow and world.mirrored[item.instance]
            let paged    = not moving and
                           not filters and
                           not mirrored and
                           not deformed and
                           .clusterCasters(item.primitive) ? try .pipelineFor(gpu, .Shadow, false, false, paged: true) : PipelineCache.Missing
            // Whether the cut took this caster in, whatever it then chose to draw.
            var measured = false
            if paged != PipelineCache.Missing and try .materialPipelineReady(paged, cache, optional: true)
            {
                let cutItems = .gpuCulling.clusterItems.count
                if .gpuCulling.cutsOnGpu and .queueShadowClusterCut(world, view, index, deref item, paged)
                {
                    continue
                }

                measured = .gpuCulling.clusterItems.count > cutItems

                if not .gpuCulling.cutsOnGpu and .shadowMeshClusters(world, view, deref item)
                {
                    let worldScale = largestScale(world.transforms[item.instance])
                    let dag        = ref (unwrap .meshStreaming).meshes[.meshStreaming.byPrimitive[item.primitive]].clusters
                    for cluster in .meshClusterDraws
                    {
                        let slot = dag.clusters[cluster].slot
                        .addShadowCaster(view, deref item, paged, slot, .casterOffsets ? .meshLevels[slot].error * worldScale : 0, false)
                    }

                    continue
                }
            }

            if not gpu.indexCount
            {
                continue
            }

            let pipeline = try .pipelineFor(gpu, filters ? .ShadowFilter : .Shadow, mirrored, deformed)
            if try .materialPipelineReady(pipeline, cache)
            {
                // A caster that waits for its clusters asks for no finer level. One whose cut chose the
                // classic level asks for it: nothing else would bring that level.
                let waits = paged != PipelineCache.Missing and .gpuCulling.cutsOnGpu and not measured
                let level = .shadowLevel(world, view, item.instance, item.primitive, streams: not waits)
                .addShadowCaster(view, deref item, pipeline, level.level, level.offset, filters, moving: moving)
            }
            else
            {
                // The view shows this caster once its pipeline is ready.
                view.draws = 0
            }
        }
    }

    // Adds a caster of `item` drawing level `level`, moved by `offset` away from the light, to
    // those of shadow view `view`: a light-filtering caster with `filters`, the caster of a moving
    // instance of a page with `moving`. [[listShadowCasters]] gives them their draws.
    mtd addShadowCaster(view: *ShadowView, item: DrawItem, pipeline: u32, level: u32, offset: f32, filters: bool, moving = false)
    {
        .shadowCasters.add({item, pipeline, level, casterOffsetStep(offset), filters, moving})
        view.filtered = view.filtered or filters
    }

    // Lists the casters added for shadow view `view` in the draws of the frame and in the keys of
    // the view: its filter keys for a light-filtering caster, its dynamic keys for the caster of a
    // moving instance of a page.
    //
    // The keys order the draws of a primitive by their index, so the casters are listed by level
    // and offset: those that differ only by their instance follow each other, and record as one
    // draw ([[recordDraws]]).
    mtd listShadowCasters(view: *ShadowView)
        where ends .drawItems
        where ends .casterDraws
    {
        Swag.assert(.drawItems.count == .drawPipelines.count + .casterDraws.count, "the casters follow the draws of the camera")
        .shadowCasterKeys.clear()
        .shadowCasterKeys.reserve(.shadowCasters.count)
        for ref caster, index in .shadowCasters
        {
            let level = cast(u64, caster.level & ((1_u32 << 21) - 1))
            let step  = cast(u64, LightGrid.bits(caster.offset) >> Shading.CasterOffsetShift)
            .shadowCasterKeys.add((level << 43) | (step << 32) | index)
        }

        sortDrawKeys(ref .shadowCasterKeys, ref .shadowCasterScratch)
        for order in .shadowCasterKeys
        {
            let caster = .shadowCasters[order & Renderer.DrawIndexMask]
            let index  = cast(u64, .drawItems.count)
            .drawItems.add(caster.item)
            .casterDraws.add({caster.pipeline, caster.level, caster.offset})
            .shadowTriangles += (caster.level == NoLevel ? .primitives[caster.item.primitive].indexCount : .meshLevels[caster.level].indexCount) / 3
            let key = ((cast(u64, caster.pipeline) & PipelineMask) << PipelineShift) |
                      ((cast(u64, caster.item.primitive) & PrimitiveMask) << PrimitiveShift) |
                      index
            if caster.filters
            {
                view.filterKeys.add(key)
            }
            else if caster.moving
            {
                view.dynamicKeys.add(key)
            }
            else
            {
                view.keys.add(key)
            }
        }
    }

    // Prepares the traced scene for a frame seen through `frame` as if the camera had not moved.
    mtd prepareStillTracedFrame(world: *const RenderWorld, frame: Shading.FrameConstants, toLight: Vector3) fail
    {
        var traced: Shading.TraceFrame
        traced.viewProjection         = frame.viewProjection
        traced.inverseViewProjection  = frame.inverseViewProjection
        traced.previousViewProjection = frame.viewProjection
        traced.cameraPosition         = [frame.cameraPosition.x, frame.cameraPosition.y, frame.cameraPosition.z, .settings.exposure.scale]
        traced.lens = frame.lens
        try .prepareTracedFrame(world, traced, toLight)
    }

    // Prepares the traced scene for a frame seen through `traced`, whose headlight shines toward
    // -`toLight`: its instances and lights, and on a device with ray queries its top level, which
    // the frame constants then name.
    internal mtd prepareTracedFrame(world: *const RenderWorld, traced: Shading.TraceFrame, toLight: Vector3) fail
    {
        var headlight: TracedLight
        headlight.direction = -toLight
        headlight.kind      = cast(u32, LightKind.Directional)
        headlight.radiance  = {.settings.headlight, .settings.headlight, .settings.headlight}
        var frame = traced
        if .panoramaSelected and .frameEnvironment == .environment
        {
            frame.counts[3] |= Shading.FramePanorama
        }

        if .targetTextures.count
        {
            frame.counts[3] |= Shading.FrameViewTextures
        }

        frame.materialTable = .materialBuffers[.drawTableSlot].descriptor.index
        frame.irradiance.x  = .bakedIrradianceTable.buffer.descriptor.index
        frame.irradiance.z = .reflectionCaptureTable.buffer.descriptor.index
        frame.irradiance.w = .bakedLightVolume.buffer.descriptor.index
        try .rayScene.prepareFrame(.device, world, frame, unwrap .frameEnvironment, .clampSampler, .baker.brdfTable, headlight, .frameSun())
        let top = try .prepareTracedStructures()
        try .rayScene.writeFrame(.device, top)
    }

    // Selects the top level, or the software hierarchy while native structures are preparing.
    mtd prepareTracedStructures()->u64 fail
    {
        .topPending = .rayStructures.isBuilt()
        if not .rayStructures.isBuilt()
        {
            return 0
        }

        if let vulkan = .deferredPipelines
        {
            let cook = ref .rayStructures.cook
            if not cook.bytes.isEmpty()
            {
                try .rayStructures.prepareFrame(.device, ref .rayScene)
                let started = catch .rayStructures.startAccelerationCookRestore(vulkan, ref .rayScene, .activity) orelse false
                if started
                {
                    // A driver with its copy kernels cached can restore before the first frame.
                    // A cold compiler must not hold that frame.
                    // Fixed pacing joins the restore, so that every machine draws with the same structures.
                    let restore = unwrap cook.pending
                    var ready   = .fixedFrameSeconds > 0
                    if not ready
                    {
                        ready = catch restore.waitForReadiness(Time.Duration.fromMilliseconds(20)) orelse false
                    }

                    if ready
                    {
                        restore.waitForRecording()
                    }
                }
                else
                {
                    catch vulkan.prepareAccelerationWarmup(viewPipelineObserver(.activity), .rayStructures.preferFastBuild)
                }
            }

            if let restore = cook.pending
            {
                if restore.isRecording()
                {
                    return 0
                }

                let restored = catch .rayStructures.finishAccelerationCookRestore(vulkan, ref .rayScene) orelse false
                if restored
                {
                    reportViewAccelerationRestore(.activity)
                    .topPending = false
                    return .rayStructures.frameTopAddress()
                }

                catch vulkan.prepareAccelerationWarmup(viewPipelineObserver(.activity), .rayStructures.preferFastBuild)
            }

            if cook.restored and .rayStructures.instanceRevision != .rayScene.instanceRevision
            {
                cook.restored = false
                catch vulkan.prepareAccelerationWarmup(viewPipelineObserver(.activity), .rayStructures.preferFastBuild)
            }

            if not vulkan.accelerationReady() and not cook.restored
            {
                return 0
            }

            if not cook.restored and
               .rayStructures.building.count and
               vulkan.accelerationIsWarming() and
               not vulkan.hasWarmedBottomStructures()
            {
                catch vulkan.prepareAccelerationWarmup(viewPipelineObserver(.activity), .rayStructures.preferFastBuild)
                if not vulkan.accelerationReady()
                {
                    return 0
                }
            }
        }

        .topPending = false
        try .rayStructures.prepareFrame(.device, ref .rayScene)
        return .rayStructures.frameTopAddress()
    }

    // Whether the probe volume of the frame traces the scene: when it is on and the scene was
    // uploaded for tracing.
    mtd const tracesProbes()->bool => .globalIllumination.active and .rayScene.uploaded
}
