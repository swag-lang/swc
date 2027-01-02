#global internal

using Core, Core.Math, Core.Math.Geometry

// The camera's cluster draws cut and drawn on the GPU (std.prism.012).
//
// With [[Prism.RenderSettings.gpuCulling]] while meshes stream, the pages of the cluster
// hierarchies go to a page pool ([[ClusterPagePool]]) and the renderer keeps the tables of every
// hierarchy and the residency of its pages on the GPU ([[ClusterCutTables]]). Each frame, the camera
// draws of dense primitives that are not deformed queue a view of their instance instead of
// cutting on the CPU; a compute pass cuts every view as [[MeshClusterDag.cut]] does with the
// resident pages, and appends the clusters each draws to the indirect draws of the bucket of its
// primitive, mirroring and pool chunk. The opaque passes draw each bucket with one indexed
// indirect draw with a count.
//
// Camera cuts stay paged when the hierarchy and draw resources are available. Shadow
// casters can choose a cheaper classic level from feedback or directly in the seeded cut.
//
// The clusters a view that draws needs to stream come from the GPU too: the cut raises each
// cluster [[MeshClusterDag.demand]] lists to the value of its group, across the views, and the CPU
// adds what it reads back to the plan that follows while the sample still matches its view,
// a few frames after the draw. Draws the cut only measures, deformed instances and
// casters the GPU does not seed are still measured, and cut, on the CPU
// ([[GpuCulling.cpuClusterDraws]]).
impl Renderer
{
    // Reports whether the pages of cluster hierarchies go to the page pool, which the GPU's cut
    // draws from: once a frame has cut on the GPU, until the scene changes.
    mtd const poolsClusterPages()->bool => .poolClusterPages and .clusterCutFeatures()

    // Reports whether the device can cut cluster hierarchies and draw their clusters.
    mtd const clusterCutFeatures()->bool
    {
        let features = .device.features()
        return features.compute and
               features.indirect and
               features.indirectCount and
               features.storageBuffers and
               features.maxPushConstantBytes >= #sizeof(Shading.ClusterCutPush)
    }

    // Brings the tables of the hierarchies and the residency of their pages up to date on the GPU,
    // and reports whether the GPU can cut them this frame.
    mtd refreshClusterResidency()->bool fail
    {
        let streaming = .meshStreaming
        if not streaming or not .poolsClusterPages()
        {
            return false
        }

        let tables = ref .clusterTables
        if tables.revision != streaming.clusterRevision or tables.meshes.count != streaming.meshes.count
        {
            let publishing = .frameProfiler.beginJob("publish mesh hierarchies")
            defer .frameProfiler.endJob(publishing)
            let started = snapshotNow()
            if try tables.appendHeaders(.device, streaming)
            {
                var clusters = 0_u64
                for number in streaming.newClusterHeaders
                {
                    clusters += streaming.meshes[number].clusters.clusters.count
                }

                streaming.headerClusterNs = cast(f64, snapshotNow() - started) / cast(f64, Math.max(clusters, 1))
            }
            else
            {
                let rebuilding = .frameProfiler.beginJob("rebuild mesh hierarchies")
                defer .frameProfiler.endJob(rebuilding)
                var placements: Array!{ClusterPlacement}
                var dags:       Array!{*const MeshClusterDag}
                for ref mesh in streaming.meshes
                {
                    dags.add(ref mesh.clusters)
                }

                try tables.build(.device, dags.toSlice())
                for ref mesh, number in streaming.meshes where not mesh.clusters.isEmpty()
                {
                    tables.setPageResidency(cast(u32, number), ref mesh.clusters, ref placements)
                }
            }

            tables.revision = streaming.clusterRevision
        }

        tables.refreshPages(streaming)
        try tables.upload(.device)
        for number in streaming.newClusterHeaders
        {
            streaming.meshes[number].topology = {}
        }

        streaming.newClusterHeaders.clear()
        return true
    }

    // Marks the revisions of the culling lists with the seeded primitives.
    const SeedRevisionBit = 1_u64 << 63

    // Marks a seeded primitive among the draws whose clusters the cut asks for
    // ([[GpuCulling.demanding]]), apart from the identifiers of the draws.
    const SeedDemand = 1_u64 << 63

    // Decides into `set` which primitives the instance culling seeds the cut's views of
    // (std.prism.098): the streamed primitives whose hierarchy the GPU can cut and draw, as
    // [[queueClusterCut]] decides for one draw, with every child of their root in the page pool.
    // The camera's CPU culling of a frame that reads the set leaves out their undeformed instances
    // ([[cullFilter]]), and no CPU code runs for them in the frame: the instance culling appends a
    // seed for each instance it keeps, and the cut builds its view. A set equal to `same` takes its
    // revision, so that the CPU culling keeps its slots when frames read one set, then the other.
    //
    // It reads the residency of the hierarchies, which only the streaming of a frame changes: it
    // runs once a frame has drawn, before the next one streams, or on the calling thread when no
    // frame is in flight ([[renderFrame]]).
    mtd refreshClusterSeeds(set: *ClusterSeedSet, same: maybe *const ClusterSeedSet, settings: *const RenderSettings)
        where .seedsBefore.primitives keeps set
        where set.primitives keeps me
        where ends .seedsBefore.primitives
        where ends set.meshes
        where ends set.primitives
        where ends set.seeds
    {
        // A renderer that cuts nothing on the GPU seeds nothing, and keeps a set that says so.
        let streaming = .meshStreaming
        let seeds     = settings.gpuCulling and streaming and streaming.hasClusters and .poolsClusterPages()
        if not seeds and set.built and not set.count and set.source == .cullRevision
        {
            return
        }

        // The set the frame read may be the one it decides: its lists are kept aside to compare.
        var before: maybe *const ClusterSeedSet = same
        if same and cast(*const void, same) == cast(*const void, set)
        {
            swap(ref .seedsBefore.primitives, ref set.primitives)
            .seedsBefore.built    = set.built
            .seedsBefore.source   = set.source
            .seedsBefore.revision = set.revision
            before = ref .seedsBefore
        }

        let count = .cullPrimitives.count
        set.seeds.resize(count)
        set.count = 0
        for primitive in count
        {
            let seeded = seeds and .seedsClusterCut(cast(u32, primitive))
            set.seeds[primitive] = seeded
            if seeded
            {
                set.count += 1
            }
        }

        set.source = .cullRevision
        set.built  = true
        set.primitives.clear()
        for eligible, primitive in .cullPrimitives
        {
            set.primitives.add(eligible or set.seeds[primitive])
        }

        // The CPU leaves out a mesh only when every primitive has a classic bucket or a seed.
        set.meshes.clear()
        for mesh in Math.max(.meshFirst.count, 1) - 1
        {
            var every = true
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive >= set.primitives.count or not set.primitives[primitive]
            {
                every = false
                break
            }

            set.meshes.add(every)
        }

        // The revisions of the merged lists never meet those of the instance culling alone.
        if before and
           before.built and
           before.source == set.source and
           before.primitives.count == set.primitives.count
        {
            var equal = true
            for eligible, primitive in set.primitives where eligible != before.primitives[primitive]
            {
                equal = false
                break
            }

            if equal
            {
                set.revision = before.revision
                return
            }
        }

        .seedCullRevision = ((.seedCullRevision + 1) & ~SeedRevisionBit) | SeedRevisionBit
        set.revision      = .seedCullRevision
    }

    // Reports whether the instance culling may seed the cut's views of `primitive`: a streamed
    // opaque primitive whose hierarchy is read and whose root the GPU can refine.
    mtd const seedsClusterCut(primitive: u32)->bool
    {
        let streaming = unwrap .meshStreaming
        if primitive >= streaming.byPrimitive.count or streaming.byPrimitive[primitive] == MeshStreaming.NotStreamed
        {
            return false
        }

        let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
        if streamed.clusters.isEmpty() or
           streamed.levels.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           .materials[.primitives[primitive].material].transparent
        {
            return false
        }

        let dag = ref streamed.clusters
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget
        {
            return false
        }

        for cluster in dag.childrenOf(dag.root()) where not cluster.resident or cluster.place.chunk == ClusterPagePool.NoChunk
        {
            return false
        }

        return true
    }

    // Restore classic draws excluded by the seed filter if the root or any required paged
    // camera pass is unavailable. The cut may still measure that primitive for streaming.
    mtd restoreSeedDraws(world: *const RenderWorld, frame: *const CameraFrame, published: bool) fail
        where ends .drawItems
    {
        if not .meshStreaming or not frame.clusterSeeds or not frame.clusterSeeds.count
        {
            return
        }

        let seeds  = frame.clusterSeeds.seeds.toSlice()
        let counts = .drawTable().meshCounts.toSlice()
        var skips: [2] Array!{bool}
        var restored: Array!{bool}
        for mesh in .meshFirst.count - 1
        {
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seeds.count and
                                                                               seeds[primitive] and
                                                                               not .cullPrimitives[primitive] and
                                                                               .primitives[primitive].indexCount
            {
                var restore = 3_u8
                if published and .seedsClusterCut(primitive)
                {
                    restore = 0
                    if .deferredPipelines
                    {
                        let gpu = ref .primitives[primitive]
                        for mirror in 2_u32
                        {
                            let at = mesh * 2 + mirror
                            if at < counts.count and
                               counts[at] and
                               not try .pagedCameraReady(gpu, mirror != 0, false, false, frame.screenSpace)
                            {
                                restore |= 1_u8 << mirror
                            }
                        }
                    }

                    if restore
                    {
                        if .gpuCulling.classicCameraPages.isEmpty()
                        {
                            .gpuCulling.classicCameraPages.resize(.primitives.count)
                        }

                        .gpuCulling.classicCameraPages[primitive] = restore
                    }
                }

                for ref skip, mirror in skips where restore & (1_u8 << mirror)
                {
                    if skip.isEmpty()
                    {
                        skip.resize(.primitives.count)
                        skip.fill(true)
                    }

                    skip[primitive] = false
                    if world.still and not world.stillBlocks.isEmpty()
                    {
                        if restored.isEmpty()
                        {
                            restored.resize(.meshFirst.count - 1)
                        }

                        restored[mesh] = true
                    }
                }
            }
        }

        if skips[0].isEmpty() and skips[1].isEmpty()
        {
            return
        }

        // A missing root or pipeline often concerns only one mesh. Avoid
        // revisiting every placement of a still scene for its fallback.
        if not restored.isEmpty()
        {
            for ref block in world.stillBlocks
            {
                if (block.mesh != NoMesh and not restored[block.mesh]) or frame.planes.classify(block.box) == .Outside
                {
                    continue
                }

                for slot in block.first until block.end where not world.isDeformed(slot) and world.cellFades[slot] == 0
                {
                    let skip = ref skips[world.mirrored[slot] ? 1 : 0]
                    if not skip.isEmpty()
                    {
                        world.cullSlot(frame.planes, slot, ref .drawItems, skip.toSlice())
                    }
                }
            }

            return
        }

        for slot in world.slotCount() where not world.isDeformed(slot) and world.cellFades[slot] == 0
        {
            let skip = ref skips[world.mirrored[slot] ? 1 : 0]
            if not skip.isEmpty()
            {
                world.cullSlot(frame.planes, slot, ref .drawItems, skip.toSlice())
            }
        }
    }

    // Queues the cut of streamed primitive `meshIndex`, drawn by `item`, for the GPU, as
    // [[measureMeshClusters]] draws it, and reports whether the instance draws clusters; false
    // draws its classic level. The undeformed instances of the primitives the instance culling
    // seeds never come here ([[refreshClusterSeeds]]): this is the path of the other instances,
    // and of every instance when the frame does not cull on the GPU. The queued views share the
    // room of a pool of gated values ([[GpuClusterCut.gatedPoolLimit]]): the next ones draw their
    // classic level.
    mtd queueClusterCut(world: *const RenderWorld, item: DrawItem, viewProjection: Matrix4x4, meshIndex: u32)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
        let streaming = unwrap .meshStreaming
        let streamed  = ref streaming.meshes[meshIndex]
        if streamed.clusters.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let dag = ref streamed.clusters
        // While a root loads, most draws of a large scene stop here: decide it before any matrix.
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget or
           not .clusterTables.isResident(meshIndex, dag.root()) or
           not .gpuCulling.reserveClusterView(dag.groups.count, dag.clusters.count, GpuClusterCut.gatedPoolLimit(.deviceMemory))
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let view      = MeshClusterView{frustum: clusterFrustum(transform, viewProjection, dag.groups[dag.root()].reach, world.windReach(item.instance), padInShader: true),
                                        transform: transform,
                                        depth: clusterLodDepth(viewProjection),
                                        eye: .lodEye,
                                        pixels: .lodPixels * .clusterScale,
                                        scale: largestScale(transform),
                                        error: streaming.levelError,
                                        adaptive: true,
                                        resident: true}

        let culling = ref .gpuCulling
        var cut = Shading.CutView.of(view, meshIndex)
        cut.flags |= Shading.CutView.Draw
        cut.slot  = item.instance
        if not world.singular[item.instance] and
           not (ShaderKey{.primitives[item.primitive].key}).has(ShaderKey.DoubleSidedBit)
        {
            cut.flags |= Shading.CutView.Cone
        }

        culling.clusterViews.add(cut)
        culling.clusterItems.add({item, world.mirrored[item.instance], Swag.U64.Max})
        return true
    }

    // Queues the cut of the casters of a dense primitive drawn by `item` in shadow view `index`,
    // `view`, with shadow pipeline `pipeline`, for the GPU's cut of the frame, as
    // [[shadowMeshClusters]] cuts them on the CPU: measured in texels of the view with the error of
    // [[Prism.Renderer.setMeshShadowLevelError]], as far as the resident clusters allow. Returns
    // whether the GPU draws them; false when the primitive has no hierarchy to cut, when its root
    // is not resident, or when the GPU found the classic level within the same error cheaper in an
    // earlier frame of the same view and caster, the view being known by its stable key
    // ([[ShadowView.key]]): the caster then draws a classic level.
    //
    // The casters of the primitives the instance culling seeds never come here in a frame that
    // culls its shadow views on the GPU: the cut decides for them in the frame ([[ClusterSeeding]]).
    // Every caster comes here in a frame that cannot seed them, as while a shadow pipeline builds:
    // past the room of the queued views, which [[queueClusterCut]] shares, they draw classic levels.
    mtd queueShadowClusterCut(world: *const RenderWorld, view: *const ShadowView, index: u64, item: DrawItem, pipeline: u32)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
        let streaming = .meshStreaming
        if not streaming or
           not streaming.hasClusters or
           not .gpuCulling.cutsOnGpu or
           item.primitive >= streaming.byPrimitive.count
        {
            return false
        }

        let meshIndex = streaming.byPrimitive[item.primitive]
        if meshIndex == MeshStreaming.NotStreamed or world.isDeformed(item.instance)
        {
            return false
        }

        let streamed = ref streaming.meshes[meshIndex]
        let gpu      = ref .primitives[item.primitive]
        if streamed.clusters.isEmpty() or
           streamed.levels.isEmpty() or
           (gpu.indexCount and gpu.levelCount != streamed.levels.count) or
           not streamed.pack or
           streamed.clustersFailed or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let dag = ref streamed.clusters
        // While a root loads, most draws of a large scene stop here: decide it before any matrix.
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget or
           not .clusterTables.isResident(meshIndex, dag.root()) or
           not .gpuCulling.reserveClusterView(dag.groups.count, dag.clusters.count, GpuClusterCut.gatedPoolLimit(.deviceMemory))
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let texels    = shadowTexels(view)
        let cut       = MeshClusterView{frustum: clusterFrustum(transform, view.viewProjection, dag.groups[dag.root()].reach, world.windReach(item.instance), padInShader: true),
                                        transform: transform,
                                        depth: texels.depth,
                                        shadow: true,
                                        adaptive: dag.aggregate,
                                        pixels: texels.pixels,
                                        scale: largestScale(transform),
                                        error: .clusterShadowError(view),
                                        resident: true}

        // The classic level within the same error, as [[wantedMeshClusters]] picks it.
        let scale   = .shadowMeasure(world, view, item.instance, item.primitive).texels
        var classic = streamed.levels.count - 1
        while classic and (cut.error == 0 or streamed.levels[classic].error * scale > cut.error)
        {
            classic -= 1
        }

        let entry   = ClusterCutItem{item, false, cast(u64, streamed.levels[classic].indexCount) * 2 / 3, cast(u32, index), pipeline, view.key}
        let culling = ref .gpuCulling
        let key     = entry.gateKey()
        let draws   = culling.gate.draws(world, item, key.view)

        var record = Shading.CutView.of(cut, meshIndex)
        record.flags |= draws ? Shading.CutView.Draw : Shading.CutView.Measure
        record.slot  = item.instance
        culling.clusterViews.add(record)
        culling.clusterItems.add(entry)
        return draws
    }

    // Returns the buckets of the GPU cut of the current frame that draw casters of shadow view
    // `view`, none when the frame does not cut its casters on the GPU.
    mtd const shadowClustersOf(view: u64)->[..] const ShadowClusterBucket
    {
        let buckets = .gpuCulling.shadowBuckets.toSlice()
        var first   = 0_u64
        while first < buckets.count and buckets[first].view != view
        {
            first += 1
        }

        var end = first
        while end < buckets.count and buckets[end].view == view
        {
            end += 1
        }

        return buckets[first until end]
    }

    // Returns how the camera's views of seeded primitive `primitive`, of mesh `mesh`, decide in the
    // frame between its clusters and its classic level (std.prism.098): not ready when the
    // primitive's classic levels are not those of its stream or none is resident, or when the
    // classic pipelines are not ready for a mirroring that `table` places it with.
    // [[restoreSeedDraws]] already checked the paged camera passes for these primitives.
    //
    // In a frame drawn through the visibility buffer, a classic bucket enters the buffer as a CPU
    // draw of a level does: the visibility pass names each of its instances, and the forward pass
    // shades them over the buffer's depth, since the resolve fetches no triangle of a level.
    mtd cameraGateOf(counts: [..] const u32, mesh, primitive: u32, screenSpace: bool)->ClusterCameraGate fail
    {
        var result: #returntype
        let streaming = unwrap .meshStreaming
        let gpu       = ref .primitives[primitive]
        let streamed  = ref streaming.meshes[streaming.byPrimitive[primitive]]
        if not gpu.levelCount or
           gpu.levelResident >= gpu.levelCount or
           gpu.levelCount != streamed.levels.count
        {
            return result
        }

        for mirrored in 2_u32
        {
            let at = cast(u64, mesh) * 2 + mirrored
            result.slots[mirrored] = at < counts.count ? counts[at] : 0
            if not result.slots[mirrored]
            {
                continue
            }

            var pipelines = try .cameraPipelines(gpu, mirrored == 1, false, false, screenSpace, paged: false)
            if not try .cameraPipelinesReady(gpu, pipelines)
            {
                return {}
            }

            // The forward pass shades the level until its visibility resolve is ready.
            if not try .materialPipelineReady(pipelines.resolve, ref .pipelines, optional: true)
            {
                pipelines.resolve = PipelineCache.Missing
            }

            result.pipelines[mirrored] = pipelines
        }

        let clusters = cast(u64, .clusterTables.meshes[streaming.byPrimitive[primitive]].clusterCount)
        result.primitive = primitive
        result.room      = .gpuCulling.cameraRoomOf(primitive, Math.min(result.slots[0] + result.slots[1], .gpuCulling.startCasters) * clusters)
        result.ready     = true
        return result
    }

    // Appends to `words` the gate of primitive `primitive` ([[Shading.CutGate]]), then its classic levels: its first classic bucket in a
    // view's classic run `classicFirst`, its feedback `feedback` among the feedback of the frame's gated primitives, the room `room` of
    // each of its cluster buckets in a view, its place `ordinal` among the primitives of its runs, and its local box in `world`.
    //
    // A primitive has a gate for its casters and one for the camera's views ([[Shading.CutPrimitive.gates]]).
    // Only casters compare the cut with a classic level at the same error. A camera
    // uses a resident fallback when a seed, bucket or view allocation is unavailable.
    //
    // Each gate has a feedback ([[Shading.CutFeedback]]), read back after the wanted indices of the views. A bit of its masks for the
    // same level of two lights is conservative.
    mtd const addGateRecord(world: *const RenderWorld, words: *Array!{u32}, primitive, classicFirst, feedback, room, ordinal: u32, camera = false)
        where ends words
    {
        let streaming = unwrap .meshStreaming
        let gpu       = ref .primitives[primitive]
        let levels    = streaming.meshes[streaming.byPrimitive[primitive]].levels.toSlice()
        let box       = world.primitiveBoxes[primitive]
        let distant = camera and gpu.levelCount and .meshLevels[gpu.levelFirst + gpu.levelCount - 1].distantCount != 0
        let extra = distant ? 1_u32 : 0_u32
        let gate      = Shading.CutGate{levels: cast(u32, levels.count) + extra, resident: gpu.levelResident, classic: classicFirst + extra,
                                        feedback: feedback * cast(u32, GpuClusterCut.FeedbackWords), room: room, ordinal: ordinal,
                                        center: numbersOf(box.center), extent: numbersOf(box.extent)}
        words.add(wordsOf(ref gate))
        for level, number in levels
        {
            let drawn  = ref .meshLevels[gpu.levelFirst + number]
            let record = Shading.CutLevel{error: level.error, measure: level.indexCount, indices: drawn.indexCount, first: drawn.firstIndex}
            words.add(wordsOf(ref record))
        }

        if distant
        {
            let base = ref .meshLevels[gpu.levelFirst + gpu.levelCount - 1]
            let record = Shading.CutLevel{error: base.distantError, measure: base.distantCount, indices: base.distantCount, first: base.indexCount}
            words.add(wordsOf(ref record))
        }
    }

    // Counts the instances of each mesh that the GPU can keep in each of `views`: one run of counts per view, in
    // their order, with one count per mesh. Returns nothing for a world without blocks, which would test every
    // instance in every view.
    //
    // Views are independent, and a page of a virtual shadow map or a lamp is one view: there can be hundreds.
    mtd countShadowCasters(world: *const RenderWorld, views: [..] const u64)->Array!{u32}
    {
        var counts: #returntype
        if not world.still or world.stillBlocks.isEmpty() or .drawTable().cullRecords.count != world.slotCount()
        {
            return counts
        }

        let meshes   = .meshFirst.count - 1
        let renderer = me
        counts.resize(views.count * meshes)
        let runs = Swag.partsOf(counts.toSlice(), meshes)
        parallel for |renderer, world, views, runs| index in views.count
        {
            renderer.countViewCasters(world, ref renderer.shadows.views[views[index]], runs[index])
        }

        return counts
    }

    private mtd countViewCasters(world: *const RenderWorld, view: *const ShadowView, counts: [..] u32)
    {
        let records = ref .drawTable().cullRecords
        let planes = CullPlanes.from(view.viewProjection)
        for ref block in world.stillBlocks
        {
            let inside = planes.classify(block.box)
            if inside == .Outside
            {
                continue
            }

            for slot in block.first until block.end
            {
                let record = ref records[slot]
                if record.mesh >= counts.count
                {
                    continue
                }

                // The GPU rounds the same test otherwise.
                var box = WorldBox{record.center, record.extent}
                box.extent += box.center.absolute() * 1e-6 + box.extent * 1e-4
                if inside == .Inside or planes.classify(box) != .Outside
                {
                    counts[record.mesh] += 1
                }
            }
        }
    }

    // Decides from the wanted indices the frame slot `slot` read back which instances keep their
    // classic level, sorts the queued views into the buckets of their primitive, mirroring and
    // pool chunk, and prepares the cut of the frame of the slot. Leaves no bucket without a view.
    //
    // With occlusion ([[occludesFor]]), the cut splits the draws of the camera `frame` in two
    // phases ([[ClusterOcclusion]]); `history` tells whether the frame before occluded.
    //
    // When the frame seeds the cut's views from its instance culling ([[refreshClusterSeeds]]), each
    // seeded primitive takes a run of buckets per mirroring that `world` places it with, with room
    // for every cluster of each such instance, and no view of it is queued.
    //
    // The casters of the seeded primitives are seeded too in each shadow view the GPU culls, and
    // the cut decides for each in the frame between its clusters and its classic level, as
    // [[shadowMeshClusters]] decides: each such view takes a run of cluster buckets per primitive,
    // whose room comes from what earlier frames asked for ([[GpuCulling.casterRooms]]), and a
    // classic bucket per classic level of each primitive, with room for each instance that places
    // it. A caster whose clusters find no room draws its classic level; the frame that reads it
    // back grows the room and draws the pages of the virtual shadow maps again.
    //
    // The camera's seeded instances of a primitive whose classic levels are those of its stream
    // decide the same way ([[cameraGateOf]]), through the visibility buffer too: their run of
    // cluster buckets per mirroring holds what earlier frames asked for
    // ([[GpuCulling.cameraRooms]]), and a classic bucket per resident classic level holds each
    // instance that places it. The seeds and the camera's values of the gated views hold the share
    // of them earlier frames asked for ([[GpuCulling.seedRoom]], [[GpuCulling.cameraPool]]); an
    // instance short of them draws a classic level rather than going missing. Those of a seeded
    // primitive that is not gated follow, with room for every instance that places it.
    mtd prepareClusterDraws(world: *const RenderWorld, frame: *const CameraFrame, slot: u32, screenSpace: bool, history: bool, counts: [..] const u32) fail
    {
        let culling = ref .gpuCulling
        let cut     = ref culling.cut
        let words   = try cut.feedback(.device, slot)
        if slot < cut.frames.count
        {
            let last    = ref cut.frames[slot]
            let pending = ref last.pending
            let casters = GpuClusterCut.HeaderWords + pending.count
            let demand  = casters + last.feedbackCasters
            if words.count == demand + last.feedbackDemand
            {
                cut.visited    = words[GpuClusterCut.VisitedWord]
                cut.facingAway = words[GpuClusterCut.AwayWord]
                cut.widest     = words[GpuClusterCut.WidestWord]
                cut.viewPasses = words[GpuClusterCut.PassesWord]
                for entry, index in pending
                {
                    culling.gate.keep(world, entry, words[GpuClusterCut.HeaderWords + index] <= entry.limit)
                }

                culling.gate.endFeedback()

                .readSeedFeedback(last, words[0 until GpuClusterCut.HeaderWords], words[casters until demand])
                if last.feedbackDemand and not last.demandRead and last.demandRevision == .clusterTables.revision and
                   culling.demandView.matches(ref last.demandView)
                {
                    cut.demand.clear()
                    .readClusterDemand(ref cut.demand, words[demand until words.count], last.demandActivity)
                    cut.demandView     = last.demandView
                    cut.demandRevision = last.demandRevision
                }
            }

            last.clearFeedback()
        }

        culling.clusters    = false
        culling.cutDeclared = false
        culling.seeded      = false
        culling.shadowBuckets.clear()
        culling.demanding.clear()
        culling.seeds.clear()
        defer
        {
            culling.clusterViews.clear()
            culling.clusterItems.clear()
        }

        if not culling.cutsOnGpu
        {
            return
        }

        // A primitive of the frame's seeds whose root left the pool since they were decided keeps
        // its seeds, which the cut then drops ([[Shading.CutNone]]).
        let table = .drawTable()
        var seedFlags: [..] const bool = []
        if let seedSet = frame.clusterSeeds where seedSet.count
        {
            seedFlags = seedSet.seeds.toSlice()
        }

        let seeding = seedFlags.count == .primitives.count and
                      seedFlags.count and
                      table.cullRecords.count == world.slotCount()
        if culling.clusterViews.isEmpty() and not seeding
        {
            return
        }

        // One run of buckets for each primitive and mirroring, a bucket for each chunk of the
        // pool, each with room for the placements' resident pages in that chunk.
        let chunks = cast(u32, .clusterPages.chunks.count)
        var runs:       HashTable!{u64, u32}
        var firsts:     Array!{u32}
        var capacities: Array!{u64}
        var placements: Array!{u64}
        var heads:      Array!{ClusterCutItem}
        for entry, index in culling.clusterItems where entry.shadow == ClusterCutItem.NoShadow
        {
            let key   = cast(u64, entry.item.primitive) * 2 + (entry.mirrored ? 1 : 0)
            let found = runs.tryFind(key)
            var run   = cast(u32, firsts.count)
            if found
            {
                run = found.value
            }
            else
            {
                runs.add(key, run)
                firsts.add(ClusterPagePool.NoChunk)
                capacities.add(0)
                placements.add(0)
                heads.add(entry)
            }

            capacities[run] += .clusterTables.meshes[culling.clusterViews[index].mesh].clusterCount
            placements[run] += 1
            culling.clusterViews[index].bucket = run
        }

        // The camera's views of a seeded primitive decide in the frame between its clusters and
        // its classic level, as its casters do, when both can draw for every mirroring that places
        // it ([[cameraGateOf]]). Their clusters then share a room measured from earlier frames
        // ([[GpuCulling.cameraRooms]]); without a gate, they have room for every cluster.
        let streaming = unwrap .meshStreaming
        var cameraGates: Array!{ClusterCameraGate}
        var gateOf:      HashTable!{u32, u32}
        if seeding and culling.cut.cameraGates
        {
            for mesh in .meshFirst.count - 1
            {
                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seedFlags.count and seedFlags[primitive] and .seedsClusterCut(primitive)
                {
                    if culling.keepsClassicCamera(primitive, 3)
                    {
                        continue
                    }

                    let gate = try .cameraGateOf(counts, cast(u32, mesh), primitive, screenSpace)
                    if gate.ready
                    {
                        gateOf.add(primitive, cast(u32, cameraGates.count))
                        cameraGates.add(gate)
                    }
                }
            }
        }

        // Each seeded primitive and mirroring has room for every cluster of each instance that
        // places it so, or for its measured room when it is gated.
        if seeding
        {
            for mesh in .meshFirst.count - 1
            {
                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seedFlags.count and seedFlags[primitive] and .seedsClusterCut(primitive)
                {
                    let clusters = .clusterTables.meshes[streaming.byPrimitive[primitive]].clusterCount
                    let gated    = gateOf.tryFind(primitive)
                    for mirrored in 2_u32
                    {
                        let at    = cast(u64, mesh) * 2 + mirrored
                        let slots = cast(u64, at < counts.count ? counts[at] : 0)
                        if not slots
                        {
                            continue
                        }

                        let key   = cast(u64, primitive) * 2 + mirrored
                        let found = runs.tryFind(key)
                        var run   = cast(u32, firsts.count)
                        if found
                        {
                            run = found.value
                        }
                        else
                        {
                            runs.add(key, run)
                            firsts.add(ClusterPagePool.NoChunk)
                            capacities.add(0)
                            placements.add(0)
                            heads.add({item: {primitive: primitive}, mirrored: mirrored == 1})
                        }

                        let every = slots * clusters
                        capacities[run] += gated ? Math.min(every, cameraGates[gated.value].room) : every
                        placements[run] += slots
                    }
                }
            }
        }

        let taskCapacity = meshTaskCapacity(.device)
        let drawLimit    = GpuCullBuffer.wordLimit(.device) / (GpuClusterCut.ArgumentWords + 2)
        var buckets: Array!{ClusterCutBucket}
        for head, run in heads
        {
            if culling.keepsClassicCamera(head.item.primitive, head.mirrored ? 2 : 1)
            {
                continue
            }

            let gpu       = ref .primitives[head.item.primitive]
            let pipelines = try .cameraPipelines(gpu, head.mirrored, false, false, screenSpace, paged: true)
            if not try .cameraPipelinesReady(gpu, pipelines, optional: gpu.indexCount != 0)
            {
                if not gpu.indexCount
                {
                    streaming.noteCameraBase(head.item.primitive, false)
                }

                continue
            }

            let shading    = pipelines.shading
            let depth      = pipelines.depth
            let visibility = pipelines.visibility

            // The resolve shades the clusters of a chunk, whose pages it decodes from its storage
            // entry.
            var resolve = pipelines.resolve
            if not try .materialPipelineReady(resolve, ref .pipelines, optional: true)
            {
                resolve = PipelineCache.Missing
            }

            let gbuffer = resolve != PipelineCache.Missing ? pipelines.gbuffer : try .unrecordedGBuffer(gpu, pipelines, false, head.mirrored, false, false, true)

            // With mesh shaders, every pass of the camera draws the bucket through the task and
            // mesh stages, which read the cut's draws.
            var meshDepth, meshShading, meshGBuffer, meshVisibility = PipelineCache.Missing
            if .meshFrame and capacities[run] <= taskCapacity
            {
                let stages = try .cameraMeshPipelines(depth, shading, gbuffer, visibility)
                meshDepth      = stages.depth
                meshShading    = stages.shading
                meshGBuffer    = stages.gbuffer
                meshVisibility = stages.visibility
            }

            // A placement can draw a page only once. The limit the gate measured
            // still bounds the whole run, and the resident pages bound each chunk.
            let pages = .clusterTables.chunkPages[streaming.byPrimitive[head.item.primitive]].toSlice()
            firsts[run] = cast(u32, buckets.count)
            var drawable = false
            for chunk in chunks
            {
                let valid = chunk < pages.count and .clusterPages.chunks[chunk].words.isValid()
                let capacity = valid ? Math.min(capacities[run], placements[run] * pages[chunk]) : 0
                buckets.add({draws: {capacity: try clusterBucketCapacity(capacity, drawLimit)}})
                if capacity
                {
                    drawable = true
                    let storage  = .clusterPages.chunks[chunk].storage
                    let resolved = resolve != PipelineCache.Missing and storage.isValid() ? resolve : PipelineCache.Missing
                    .shadesForward = .shadesForward or not storage.isValid()
                    let meshBuffers: [3] u32 = [storage.index, 0, 0]
                    let whole     = storage.isValid() ? gbuffer : try .unrecordedGBuffer(gpu, pipelines, true, head.mirrored, false, false, true)
                    let meshWhole = whole == gbuffer or meshGBuffer == PipelineCache.Missing ? meshGBuffer : try .meshPipelineFor(whole)

                    culling.buckets.add(CullBucket{primitive: head.item.primitive, depth: depth, shading: shading, gbuffer: whole, chunk: chunk,
                                                   visibility: visibility, resolve: resolved,
                                                   meshDepth: meshDepth, meshShading: meshShading, meshGBuffer: meshWhole,
                                                   meshVisibility: meshVisibility, meshBuffers: meshBuffers})
                }
            }

            if not gpu.indexCount
            {
                streaming.noteCameraBase(head.item.primitive, drawable)
            }
        }

        // Then the classic levels of the gated primitives: a bucket for each level and mirroring,
        // with room for each instance that places the primitive so, drawn with its pipelines of
        // the camera as a CPU draw of the level is ([[ClusterSeeding]]).
        var classicFirsts: HashTable!{u64, u32}
        for gate in cameraGates
        {
            let gpu = ref .primitives[gate.primitive]
            for mirrored in 2_u32 where gate.slots[mirrored]
            {
                let pipelines = gate.pipelines[mirrored]
                classicFirsts.add(cast(u64, gate.primitive) * 2 + mirrored, cast(u32, buckets.count))
                let base = gpu.levelFirst + gpu.levelCount - 1
                let extra = .meshLevels[base].distantCount ? 1_u32 : 0_u32
                for level in gpu.levelCount + extra
                {
                    let entry    = gpu.levelFirst + level
                    let resident = level >= gpu.levelResident and .meshLevels[entry].indices.isValid()
                    buckets.add({draws: {capacity: resident ? cast(u32, gate.slots[mirrored]) : 0}, instanced: true, cameraInstances: true})
                    if resident
                    {
                        let isStored = pipelines.resolve != PipelineCache.Missing and .visibilityStorage(gpu, entry) != null
                        let resolve  = isStored ? pipelines.resolve : PipelineCache.Missing
                        .shadesForward = .shadesForward or (pipelines.resolve != resolve)
                        let gbuffer = isStored ? pipelines.gbuffer : try .unrecordedGBuffer(gpu, pipelines, pipelines.resolve != resolve, mirrored == 1, false, false, false)
                        culling.buckets.add(CullBucket{primitive: gate.primitive, seededClassic: true, depth: pipelines.depth, shading: pipelines.shading, gbuffer: gbuffer,
                                                       visibility: pipelines.visibility, resolve: resolve, level: entry})
                    }
                }
            }
        }

        // A pending bucket measures demand while its conventional draw can supply coverage.
        for ref view, index in culling.clusterViews where culling.clusterItems[index].shadow == ClusterCutItem.NoShadow
        {
            let first = firsts[view.bucket]
            if first == ClusterPagePool.NoChunk
            {
                view.flags  = (view.flags & ~Shading.CutView.Draw) | Shading.CutView.Measure
                view.bucket = 0
            }
            else
            {
                view.bucket = first
            }
        }

        // With occlusion, the second lists of the buckets follow the first ones, of the same
        // capacities.
        let first = buckets.count
        var occlusion: ClusterOcclusion
        if .occludesFor(screenSpace, frame.samples)
        {
            for index in first
            {
                buckets.add({draws: {capacity: buckets[index].instanced ? 0 : buckets[index].capacity}})
            }

            try .prepareInstanceCullPipelines(true)
            occlusion = {occludes: true, history: history, viewProjection: frame.viewProjection,
                         width: frame.width, height: frame.height, sampler: .clampEntry.index, buckets: cast(u32, first)}
        }

        // Then a run of buckets for each shadow view and primitive, a bucket for each chunk,
        // drawn with the caster's shadow pipeline. The casters are queued view by view, so the
        // buckets of a view lie together.
        let shadowFirst = buckets.count
        var cameraRuns:   HashTable!{u64, u32}
        var cameraFirsts: Array!{u32}
        swap(ref cameraRuns, ref runs)
        swap(ref cameraFirsts, ref firsts)
        capacities.clear()
        placements.clear()
        heads.clear()
        for entry, index in culling.clusterItems where entry.shadow != ClusterCutItem.NoShadow
        {
            let key   = (cast(u64, entry.shadow) << 32) | entry.item.primitive
            let found = runs.tryFind(key)
            var run   = cast(u32, firsts.count)
            if found
            {
                run = found.value
            }
            else
            {
                runs.add(key, run)
                firsts.add(cast(u32, buckets.count + cast(u64, run) * chunks))
                capacities.add(0)
                placements.add(0)
                heads.add(entry)
            }

            capacities[run] += .clusterTables.meshes[culling.clusterViews[index].mesh].clusterCount
            placements[run] += 1
            culling.clusterViews[index].bucket = run
        }

        for head, run in heads
        {
            let pages = .clusterTables.chunkPages[streaming.byPrimitive[head.item.primitive]].toSlice()
            for chunk in chunks
            {
                let valid    = chunk < pages.count and .clusterPages.chunks[chunk].words.isValid()
                let capacity = valid ? placements[run] * pages[chunk] : 0
                buckets.add({draws: {capacity: try clusterBucketCapacity(capacity, drawLimit)}})
            }
        }

        for ref view, index in culling.clusterViews where culling.clusterItems[index].shadow != ClusterCutItem.NoShadow
        {
            view.bucket = firsts[view.bucket]
        }

        // The casters of the seeded primitives in the shadow views the GPU culls are seeded too
        // ([[prepareShadowCulledDraws]]). Each such view takes a run of cluster buckets for each
        // such primitive, a bucket for each chunk, drawn with the primitive's paged shadow
        // pipeline, with the room earlier frames asked for ([[GpuCulling.casterRooms]]); then a
        // run of classic buckets, a bucket for each classic level of each primitive, with room for
        // each instance that places the primitive, drawn with its shadow pipeline.
        let shadowCache     = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        let shadowSeedFirst = buckets.count
        var shadowViews:   Array!{u64}
        var shadowCasters: Array!{ClusterSeedCaster}
        var classicLevels   = 0_u32
        if seeding
        {
            let shadowCulling = ref .viewState.shadowCulling
            let ordinals      = .numberShadowViews(world, .viewPreparation.shadowViews)
            if ordinals
            {
                shadowViews.resize(ordinals)
                for ordinal, index in shadowCulling.ordinals where ordinal != ShadowCulling.NoView
                {
                    shadowViews[ordinal] = index
                }

                for mesh in .meshFirst.count - 1
                {
                    let slots = cast(u64, mesh * 2 + 1 < table.meshCounts.count ? table.meshCounts[mesh * 2] + table.meshCounts[mesh * 2 + 1] : 0)
                    if not slots
                    {
                        continue
                    }

                    for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where
                        primitive < shadowCulling.seeds.count and shadowCulling.seeds[primitive].paged != PipelineCache.Missing
                    {
                        let gpu      = ref .primitives[primitive]
                        let admitted = shadowCulling.seeds[primitive]
                        let clusters = cast(u64, .clusterTables.meshes[streaming.byPrimitive[primitive]].clusterCount)
                        shadowCasters.add({mesh: cast(u32, mesh), primitive: primitive,
                                           pipeline: admitted.paged,
                                           classic: admitted.classic,
                                           slots: slots,
                                           room: cast(u32, Math.min(slots * clusters, culling.casterRoomOf(primitive, clusters))),
                                           classicFirst: classicLevels})
                        classicLevels += gpu.levelCount
                    }
                }
            }

            // Opaque depth needs only the chunk and pipeline. The instance, page and
            // depth offset travel with each draw. Keep the per-primitive reservation
            // and feedback separate, including the fallback if a reservation fails.
            var leaders: HashTable!{u32, u32}
            for ref caster, number in shadowCasters
            {
                caster.run      = cast(u32, number)
                caster.drawRoom = caster.room
                if shadowCache.key(caster.pipeline).alphaMode() != .Opaque
                {
                    continue
                }

                if let found = leaders.tryFind(caster.pipeline)
                {
                    let head = ref shadowCasters[found.value]
                    if cast(u64, head.drawRoom) + caster.room <= drawLimit
                    {
                        head.drawRoom   += caster.room
                        caster.run      = head.run
                        caster.drawRoom = 0
                        continue
                    }
                }

                leaders.add(caster.pipeline, caster.run)
            }

            // Opaque casters can share a run, while each keeps its own gate. A view has room for the
            // instances that reach it alone: a lamp sees few of those of a large scene.
            var shadowRoom:  Array!{u32}
            let casterCounts = .countShadowCasters(world, shadowViews.toSlice())
            let counted      = not casterCounts.isEmpty()
            let meshes       = .meshFirst.count - 1
            for index in shadowViews.count
            {
                let first       = index * meshes
                let viewCasters = counted ? casterCounts[first until first + meshes] : []
                shadowRoom.clear()
                shadowRoom.resize(shadowCasters.count * chunks)
                for caster in shadowCasters
                {
                    let pages  = .clusterTables.chunkPages[streaming.byPrimitive[caster.primitive]].toSlice()
                    let base   = cast(u64, caster.run) * chunks
                    let placed = counted ? cast(u64, viewCasters[caster.mesh]) : caster.slots
                    for count, chunk in pages where placed and count and chunk < chunks and .clusterPages.chunks[chunk].words.isValid()
                    {
                        shadowRoom[base + chunk] += cast(u32, Math.min(caster.room, placed * count))
                    }
                }

                for capacity in shadowRoom
                {
                    buckets.add({draws: {capacity: try clusterBucketCapacity(capacity, drawLimit)}})
                }

                // A classic level drawn from the GPU must be on it.
                for caster in shadowCasters
                {
                    let gpu    = ref .primitives[caster.primitive]
                    let placed = counted ? viewCasters[caster.mesh] : cast(u32, caster.slots)
                    for level in gpu.levelCount
                    {
                        let resident = level >= gpu.levelResident and .meshLevels[gpu.levelFirst + level].indices.isValid()
                        buckets.add({draws: {capacity: resident ? placed : 0}, instanced: true})
                    }
                }
            }
        }

        // The seeding of each primitive, with its buckets, and what its instances may take.
        var seeds = ClusterSeeding{drawTable: table.binding(), cullTable: table.cullBinding()}
        var shadowRecords: Array!{Shading.CutShadow}
        var gateWords:     Array!{u32}
        var feedback:      Array!{ClusterCasterFeedback}
        if seeding
        {
            culling.seeds.resize(.primitives.count)
            var visibility: Array!{u32}
            visibility.resize(.meshFirst.count - 1)
            seeds.slots = world.slotCount()
            seeds.visibilityLimit = GpuClusterCut.visibilityLimit(.deviceMemory)
            seeds.lateTestLimit   = GpuClusterCut.lateTestLimit(.deviceMemory)
            let poolLimit = GpuClusterCut.gatedPoolLimit(.deviceMemory)
            var ungatedSeeds, ungatedPool, cameraStart = 0_u64
            for mesh in .meshFirst.count - 1
            {
                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seedFlags.count and seedFlags[primitive] and .seedsClusterCut(primitive)
                {
                    let meshIndex = streaming.byPrimitive[primitive]
                    let entry     = .clusterTables.meshes[meshIndex]
                    let record    = ref culling.seeds[primitive]
                    let gated     = gateOf.tryFind(primitive)
                    record.mesh       = meshIndex
                    record.visibility = visibility[mesh]
                    record.classicSlot = primitive - .meshFirst[mesh]
                    if gated and .primitives[primitive].levelCount
                    {
                        seeds.classicStride = Math.max(seeds.classicStride, record.classicSlot + 1)
                    }

                    record.flags      = ShaderKey{.primitives[primitive].key}.has(ShaderKey.DoubleSidedBit) ? 0 : Shading.CutView.Cone
                    record.flags |= Shading.CutView.Adaptive
                    if streaming.meshes[meshIndex].clusters.aggregate
                    {
                        record.flags |= Shading.CutView.Aggregate
                    }

                    visibility[mesh]  += cast(u32, GpuClusterCut.VisibilityHeader) + (entry.clusterCount + 31) / 32 + (entry.groupCount + 31) / 32
                    for mirrored in 2_u32
                    {
                        record.buckets[mirrored] = Shading.CutNone
                        let at    = cast(u64, mesh) * 2 + mirrored
                        let slots = cast(u64, at < counts.count ? counts[at] : 0)
                        if not slots
                        {
                            continue
                        }

                        let bucket = cameraFirsts[cameraRuns.find(cast(u64, primitive) * 2 + mirrored).value]
                        if bucket != ClusterPagePool.NoChunk
                        {
                            record.buckets[mirrored] = bucket
                        }

                        // The views of a primitive that is not gated have room for every
                        // instance, past the room of the gated ones.
                        let words = slots * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                        seeds.testsFull += slots * cast(u64, entry.clusterCount)
                        if gated
                        {
                            seeds.seeds     += slots
                            seeds.poolWords += words
                            cameraStart     += Math.min(slots, culling.startCasters) * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                        }
                        else
                        {
                            ungatedSeeds += slots
                            ungatedPool  += words
                        }
                    }

                    culling.demanding.add(SeedDemand | primitive, true)
                }

                seeds.slotWords = Math.max(seeds.slotWords, visibility[mesh])
            }

            // A seed per seeded shadow view and instance of each primitive whose casters are
            // seeded, the room of their values, and the measure of each shadow view, as
            // [[shadowMeshClusters]] measures a caster; and the gate of each such primitive, with
            // its box and its classic levels, which its casters decide with.
            var casterPool = 0_u64
            var startPool  = 0_u64
            for caster, index in shadowCasters where shadowViews.count
            {
                let meshIndex = streaming.byPrimitive[caster.primitive]
                let entry     = .clusterTables.meshes[meshIndex]
                let slots     = caster.slots * shadowViews.count
                let record    = ref culling.seeds[caster.primitive]
                record.shadow   = caster.run * chunks
                record.gates[0] = cast(u32, gateWords.count)
                if record.mesh != Shading.CutNone
                {
                    seeds.seeds     += slots
                    casterPool      += slots * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                    startPool       += cast(u64, culling.startCasters) * shadowViews.count * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                }

                .addGateRecord(world, ref gateWords, caster.primitive, caster.classicFirst, cast(u32, index), caster.room, cast(u32, index))
                let mesh = ref streaming.meshes[streaming.byPrimitive[caster.primitive]]
                feedback.add({caster.primitive, caster.room, false, mesh.clusters.residency, .primitives[caster.primitive].levelResident, .shadows.virtual.hasLights()})
            }

            if shadowCasters.count and shadowViews.count
            {
                seeds.runs = shadowViews.count * shadowCasters.count
                seeds.casterPoolWords = Math.min(culling.casterPool.ofShare(casterPool, startPool), poolLimit)
                seeds.casterPoolFull  = casterPool
            }

            // The gate of the camera's views of each gated primitive, after those of the casters,
            // with its classic buckets and a run of cluster buckets per mirroring.
            let casterFeedback = cast(u32, feedback.count)
            for gate, ordinal in cameraGates
            {
                let record = ref culling.seeds[gate.primitive]
                record.gates[1] = cast(u32, gateWords.count)
                for mirrored in 2_u32
                {
                    if let found = classicFirsts.tryFind(cast(u64, gate.primitive) * 2 + mirrored)
                    {
                        record.classic[mirrored] = found.value
                    }
                }

                let room = cast(u32, Math.min(gate.room, cast(u64, Swag.U32.Max - 1)))
                .addGateRecord(world, ref gateWords, gate.primitive, 0, casterFeedback + cast(u32, ordinal), room, cast(u32, ordinal), camera: true)
                feedback.add({gate.primitive, room, true})
            }

            seeds.cameraRuns    = cameraGates.count * 2
            seeds.feedbackWords = feedback.count * GpuClusterCut.FeedbackWords

            // The seeds and the camera's values of the gated views, where an instance short of
            // them draws a classic level, are bounded by the share of them earlier frames asked
            // for. Those of a primitive that is not gated follow, with room for every instance:
            // the gated views cannot take them ([[ClusterSeeding.gatedSeeds]]). The same limits hold
            // for them: while the classic pipelines of a forest build, most of its instances wait
            // for a frame that gates them, rather than ask for gigabytes.
            seeds.tests      = Math.min(seeds.testsFull, culling.testRoom.of(GpuClusterCut.StartTests))
            seeds.seedsFull  = seeds.seeds
            seeds.poolFull   = seeds.poolWords
            seeds.gatedSeeds = Math.min(culling.seedRoom.ofShare(seeds.seeds), GpuClusterCut.gatedSeedLimit(.deviceMemory))
            seeds.gatedPool  = Math.min(culling.cameraPool.ofShare(seeds.poolWords, cameraStart), poolLimit)
            seeds.seeds      = seeds.gatedSeeds + Math.min(ungatedSeeds, GpuClusterCut.gatedSeedLimit(.deviceMemory))
            seeds.poolWords  = seeds.gatedPool + Math.min(ungatedPool, poolLimit)

            let viewBuckets = shadowCasters.count * cast(u64, chunks) + classicLevels
            for index, ordinal in shadowViews where shadowCasters.count
            {
                let view   = ref .shadows.views[index]
                let texels = shadowTexels(view)
                let first  = shadowSeedFirst + ordinal * viewBuckets
                shadowRecords.add({toClip: numbersOf(view.viewProjection), depth: numbersOf(texels.depth), pixels: texels.pixels, error: .clusterShadowError(view),
                                   classicError: .meshShadowError,
                                   levelBit: view.paged ? 1_u32 << cast(u32, (view.key >> 56) & 15) : 0,
                                   bucket: cast(u32, first),
                                   classic: cast(u32, first + shadowCasters.count * cast(u64, chunks)),
                                   runs: cast(u32, ordinal * shadowCasters.count)})
            }

            seeds.primitives = culling.seeds.toSlice()
            seeds.shadows    = shadowRecords.toSlice()
            seeds.gates      = gateWords.toSlice()

            // The normal cut tests individual clusters. When its history cannot fit, retest
            // gated instances against the first G-buffer and draw survivors at a resident level.
            if screenSpace and occlusion.occludes and
               not GpuClusterCut.visibilityFits(0, seeds.slots, seeds.slotWords, Math.min(seeds.visibilityLimit, GpuCullBuffer.wordLimit(.device)))
            {
                occlusion.lateClassic = true
                for index in first where buckets[index].instanced
                {
                    buckets[first + index] = buckets[index]
                }
            }
        }

        // The frame's camera: its eye and projection for the normal cones, and how the seeded
        // views measure their error, as [[queueClusterCut]] measures a draw.
        let perspective = frame.viewProjection.m[0, 3] != 0 or
                          frame.viewProjection.m[1, 3] != 0 or
                          frame.viewProjection.m[2, 3] != 0
        let inverse = frame.viewProjection.inverted()
        let camera  = ClusterCutCamera{eye: .lodEye,
                                       perspective: perspective,
                                       direction: {inverse.m[2, 0], inverse.m[2, 1], inverse.m[2, 2]},
                                       viewProjection: frame.viewProjection,
                                       lodEye: .lodEye,
                                       pixels: .lodPixels * .clusterScale,
                                       error: streaming.levelError,
                                       hysteresis: .levelFades.hysteresis}
        try cut.prepare(.device, ref .clusterTables, slot, culling.clusterViews.toSlice(), buckets.toSlice(), occlusion, seeds, camera)
        let occludes = cut.constants.occlusion != 0
        swap(ref cut.frames[slot].casters, ref feedback)
        cut.frames[slot].demandActivity = streaming.clusterActivity
        cut.frames[slot].demandView     = culling.demandView
        cut.frames[slot].shadowPlan     = .shadows.frame
        cut.frames[slot].retainsShadows = .shadows.retainsViews() or .shadows.virtual.stats.waiting != 0

        // The buckets of valid chunks, in order, take the words the preparation gave them, and
        // the identifiers of their draws in the visibility buffer, one per cluster it may hold.
        var next    = 0_u64
        var entries = 0_u64
        for index in first where buckets[index].capacity
        {
            let bucket = buckets[index]
            let drawn  = ref culling.buckets[next]
            drawn.position   = bucket.slots
            drawn.arguments  = bucket.commands
            drawn.count      = bucket.count
            drawn.capacity   = bucket.capacity
            drawn.meshRecord = bucket.meshRecord
            drawn.entry      = cast(u32, entries)
            entries          += bucket.capacity
            if occludes
            {
                let second = buckets[first + index]
                drawn.secondPosition   = second.slots
                drawn.secondArguments  = second.capacity ? second.commands : 0
                drawn.secondCount      = second.count
                drawn.secondMeshRecord = second.meshRecord
            }

            next += 1
        }

        // With mesh shaders, the casters' buckets draw through the task and mesh stages, which
        // read the cut's draws as the camera's buckets do.
        culling.shadowBuckets.clear()
        let shadowMeshes = .meshShadowClustersFor(ref .settings)
        for head, run in heads
        {
            var meshPipeline = PipelineCache.Missing
            if shadowMeshes and capacities[run] <= taskCapacity
            {
                meshPipeline = try .meshPipelineOfKey(shadowCache.key(head.pipeline))
            }

            for chunk in chunks
            {
                let bucket = buckets[shadowFirst + cast(u64, run) * chunks + chunk]
                if bucket.capacity
                {
                    let meshBuffers: [3] u32 = [.clusterPages.chunks[chunk].storage.index, 0, 0]

                    culling.shadowBuckets.add({view: head.shadow, primitive: head.item.primitive, pipeline: head.pipeline, chunk: chunk,
                                               position: bucket.slots, arguments: bucket.commands, count: bucket.count, capacity: bucket.capacity,
                                               meshRecord: bucket.meshRecord, meshPipeline: meshPipeline, meshBuffers: meshBuffers})
                }
            }
        }

        // Then the buckets of the seeded casters, view by view: their clusters, then their
        // classic levels.
        if shadowCasters.count
        {
            var meshPipelines: Array!{u32}
            for caster in shadowCasters
            {
                meshPipelines.add(shadowMeshes ? try .meshPipelineOfKey(shadowCache.key(caster.pipeline)) : PipelineCache.Missing)
            }

            // The camera does not determine the classic level of a directional
            // shadow. Bound each mesh's possible scales once per level, then omit
            // commands for levels that the GPU cannot select. A large instance
            // population keeps the entirely GPU-driven path.
            var scales: Array!{Vector2}
            let bounded = table.cullRecords.count == world.slotCount() and
                          world.slotCount() * shadowViews.count <= 65536 and
                          .meshFirst.count <= 65536
            if bounded
            {
                scales.resize(.meshFirst.count)
            }

            var at = shadowSeedFirst
            for view in shadowViews
            {
                let shadow = ref .shadows.views[view]
                let narrow = bounded and shadow.paged
                if narrow
                {
                    scales.fill(Vector2{Swag.F32.Max, -1})
                    let planes = CullPlanes.from(shadow.viewProjection)
                    let pixels = shadowTexels(shadow).pixels
                    for record, instance in table.cullRecords where record.mesh != NoMesh and record.mesh < scales.count
                    {
                        if planes.classify({record.center, record.extent}) == .Outside
                        {
                            continue
                        }

                        let scale = largestScale(world.transforms[instance]) * pixels
                        scales[record.mesh].x = Math.min(scales[record.mesh].x, scale)
                        scales[record.mesh].y = Math.max(scales[record.mesh].y, scale)
                    }
                }

                for caster, index in shadowCasters
                {
                    for chunk in chunks
                    {
                        let bucket = buckets[at]
                        at += 1
                        if bucket.capacity
                        {
                            let meshBuffers: [3] u32 = [.clusterPages.chunks[chunk].storage.index, 0, 0]

                            let meshPipeline = bucket.capacity <= taskCapacity ? meshPipelines[index] : PipelineCache.Missing
                            culling.shadowBuckets.add({view: cast(u32, view), primitive: caster.primitive, pipeline: caster.pipeline, chunk: chunk,
                                                       position: bucket.slots, arguments: bucket.commands, count: bucket.count, capacity: bucket.capacity,
                                                       meshRecord: bucket.meshRecord, meshPipeline: meshPipeline, meshBuffers: meshBuffers})
                        }
                    }
                }

                for caster in shadowCasters
                {
                    let gpu   = ref .primitives[caster.primitive]
                    let scale = narrow ? scales[caster.mesh] : Vector2{}
                    var first = gpu.levelResident
                    var last  = gpu.levelCount - 1
                    if narrow and scale.y >= 0 and not world.primitiveBoxes[caster.primitive].isEmpty()
                    {
                        let levels = streaming.meshes[streaming.byPrimitive[caster.primitive]].levels.toSlice()

                        // The shader searches from the coarsest level down. Include
                        // both sides of any floating-point threshold. A seed
                        // shortage uses the same tolerance in instancecull.
                        while last > gpu.levelResident and (.meshShadowError == 0 or levels[last].error * scale.x * 0.9999 > .meshShadowError)
                        {
                            last -= 1
                        }

                        first = last
                        while first > gpu.levelResident and (.meshShadowError == 0 or levels[first].error * scale.y * 1.0001 > .meshShadowError)
                        {
                            first -= 1
                        }
                    }

                    for level in gpu.levelCount
                    {
                        let bucket = buckets[at]
                        at += 1
                        if bucket.capacity and (not narrow or (scale.y >= 0 and (level >= first and level <= last)))
                        {
                            culling.shadowBuckets.add({view: cast(u32, view), primitive: caster.primitive, pipeline: caster.classic, chunk: ClusterPagePool.NoChunk,
                                                       position: bucket.slots, arguments: bucket.commands, count: bucket.count, capacity: bucket.capacity,
                                                       meshRecord: bucket.meshRecord, level: gpu.levelFirst + level})
                        }
                    }
                }
            }

            // The buckets of a view lie together ([[shadowClustersOf]]), whether its casters were
            // queued or seeded, in the order of their words.
            culling.shadowBuckets.sort(func(left, right: ShadowClusterBucket)->s32 => left.view != right.view ? left.view <=> right.view : left.position <=> right.position)
        }

        // A frame of more draws and clusters than the texels of the visibility buffer name
        // leaves it ([[VisibilityPass.MaxIds]]).
        if .visibilityFrame and .drawKeys.count + entries > VisibilityPass.MaxIds
        {
            try .leaveVisibilityBuffer()
        }

        // The clusters the views that draw need stream from what the GPU reads back; the CPU no
        // longer measures them ([[measureMeshDemand]]).
        let pending = ref cut.frames[slot].pending
        for entry, index in culling.clusterItems
        {
            let slot = entry.item.instance
            pending.add({entry.gateKey(), entry.limit, slot, world.generations[slot]})
            if entry.shadow == ClusterCutItem.NoShadow and culling.clusterViews[index].flags & Shading.CutView.Draw
            {
                culling.demanding.add(entry.item.id(), true)
            }
        }

        culling.entries  = cast(u32, entries)
        culling.clusters = true
        culling.occludes = occludes
        culling.seeded   = seeding
    }

    private func clusterBucketCapacity(draws, limit: u64)->u32 fail
    {
        if draws > limit
        {
            fail Errors.OverflowError{"a cluster bucket exceeds the storage binding"}
        }

        return cast(u32, draws)
    }

    // Reads the feedback `words` of the gated primitives of the cut of frame `last`, casters then
    // camera views ([[GpuClusterCut.FeedbackWords]]), and the counters of its `header`: the
    // seeds and the words of the value pools it asked for. The classic levels they drew stream as
    // those of the CPU's draws do ([[shadowLevel]], [[cameraLevels]]). Each room takes what that
    // frame asked for ([[MeasuredRoom]]): one that held less grows past it and one that held far
    // more for several frames shrinks. A shadow view that lacked room can have cached classic
    // geometry in place of clusters. Camera-only pools have no effect on that cache.
    mtd readSeedFeedback(last: *const ClusterCutFrame, header, words: [..] const u32)
    {
        let culling = ref .gpuCulling
        culling.classicCasters  = 0
        culling.overflowCasters = 0
        culling.classicCameras  = 0
        culling.overflowCameras = 0
        // Seeds or a pool at their limit give all they can: what does not fit there is no shortage
        // to repair, and drawing the shadows again would find the same room.
        let seedLimit = GpuClusterCut.gatedSeedLimit(.deviceMemory)
        let unseeded  = last.gatedSeeds >= seedLimit ? 0 : header[GpuClusterCut.UnseededWord]
        culling.overflowSeeds = unseeded & ~GpuClusterCut.ShadowFallback
        if last.casters.count * GpuClusterCut.FeedbackWords != words.count
        {
            return
        }

        let poolLimit      = GpuClusterCut.gatedPoolLimit(.deviceMemory)
        let castersFull    = last.gatedSeeds >= seedLimit or last.casterPoolWords >= poolLimit
        let shadowUnseeded = (unseeded & GpuClusterCut.ShadowFallback) != 0
        func asked(words: u32, given, limit: u64)->u64 => given >= limit ? Math.min(words, limit) : words
        var shortSeeds, shortCamera, shortShadow = false
        // A close view can contain far fewer instances than the return
        // trip. Keep measuring shortages during motion, but only shrink
        // camera allocations on a run of stable projections.
        let moving = (.settings.resolution.isAdaptive() and (.dynamicResolution.roomy != 0 or .dynamicResolution.settle != 0)) or
                     not StreamingOcclusion.sameProjection(culling.demandView.outputProjection, last.demandView.outputProjection)
        if moving
        {
            culling.seedRoom.low = 0
            culling.cameraPool.low = 0
            culling.testRoom.low = 0
        }

        // A frame without room for a test only draws a cluster early: nothing is repaired.
        if last.testsFull
        {
            discard culling.testRoom.observe(Math.min(header[GpuClusterCut.TestedWord], last.testsFull), last.tests, GpuClusterCut.StartTests)
        }

        // The pages that wait ask for their seeds in the frames that draw them, not in those between.
        if last.retainsShadows
        {
            culling.seedRoom.low = 0
        }

        if last.seedsFull
        {
            shortSeeds  = culling.seedRoom.observeShare(asked(header[GpuClusterCut.SeedsWord], last.gatedSeeds, seedLimit), last.gatedSeeds, last.seedsFull)
            shortCamera = culling.cameraPool.observeShare(asked(header[GpuClusterCut.CameraPoolWord], last.gatedPool, poolLimit), last.gatedPool, last.poolFull)
        }

        if last.casterPoolFull and (not last.retainsShadows or header[GpuClusterCut.CasterPoolWord] > last.casterPoolWords)
        {
            shortShadow = culling.casterPool.observeShare(asked(header[GpuClusterCut.CasterPoolWord], last.casterPoolWords, poolLimit), last.casterPoolWords, last.casterPoolFull)
        }

        let reports   = Swag.makeSlice(cast([*] const Shading.CutFeedback, words.buffer), last.casters.count)
        let streaming = .meshStreaming
        for caster, index in last.casters
        {
            // A room of the camera never shrinks below every cluster of one instance, so that each
            // run of buckets holds a draw. That of a caster, which every shadow view reserves,
            // keeps what few clusters take.
            let feedback = reports[index]
            var clusters = 1_u64
            if streaming and
               caster.primitive < streaming.byPrimitive.count and
               streaming.byPrimitive[caster.primitive] != MeshStreaming.NotStreamed
            {
                clusters = streaming.meshes[streaming.byPrimitive[caster.primitive]].clusters.clusters.count
            }

            if caster.camera
            {
                culling.classicCameras  += feedback.classic
                culling.overflowCameras += feedback.overflow
                let room = culling.cameraRoom(caster.primitive)
                if moving
                {
                    room.low = 0
                }
                shortCamera = room.observe(feedback.run, caster.room, clusters) or shortCamera
            }
            else
            {
                // Keep the masks until an arrival consumes them. Feedback may
                // arrive after an upload, in which case schedule the repair now.
                if caster.paged and streaming and caster.primitive < streaming.byPrimitive.count
                {
                    let index = streaming.byPrimitive[caster.primitive]
                    if index < .shadows.virtual.geometry.count
                    {
                        let held = ref .shadows.virtual.geometry[index]
                        held.tracked = true
                        if held.observeClusterFeedback(caster.stamp, feedback.lacksClusters)
                        {
                            .shadows.virtual.repeatedFeedback += 1
                        }

                        if held.resident < caster.resident
                        {
                            held.dirty |= feedback.lacksLevels
                        }
                        else
                        {
                            held.classic |= feedback.lacksLevels
                        }
                    }
                }

                // Casters that lack only seeds or values, at their limit, keep the classic level
                // they drew: their pages drawn again would find the same room. Seeds below their
                // limit get more room, even when the values cannot.
                culling.classicCasters += feedback.classic
                if feedback.overflow and (feedback.run > caster.room or shadowUnseeded or not castersFull)
                {
                    culling.overflowCasters += feedback.overflow
                    .redrawOverflow(caster, feedback.lacksRoom)
                }

                if not last.retainsShadows or feedback.run > caster.room
                {
                    shortShadow = culling.casterRoom(caster.primitive).observe(feedback.run, caster.room, Math.min(clusters, GpuCulling.LeastCasterRoom)) or shortShadow
                }
            }

            // A primitive whose levels changed since keeps its demand from the draws to come.
            if not feedback.classic or
               not streaming or
               caster.primitive >= streaming.byPrimitive.count or
               streaming.byPrimitive[caster.primitive] == MeshStreaming.NotStreamed or
               feedback.level > .primitives[caster.primitive].levelCount
            {
                continue
            }

            // The camera's classic instances measure the screen as [[measureMeshDemand]] does.
            .noteDrawnLevel(caster.primitive, .primitives[caster.primitive].levelCount - feedback.level)
            let index = streaming.byPrimitive[caster.primitive]
            if caster.camera and not streaming.meshes[index].seen
            {
                streaming.touchCameraDemand(index)
            }
            let streamed = ref streaming.meshes[index]
            if caster.camera
            {
                streamed.scale = Math.max(streamed.scale, cast #bit (f32, feedback.texels))
                streamed.seen  = true

                // Even when the gate chose the classic draw, it still needs the
                // root to make the same choice next frame. Otherwise expiration
                // switches a visible instance back to CPU LOD selection. Refresh
                // only resident pages, leaving their eviction priority unchanged.
                let dag = ref streamed.clusters
                if not dag.isEmpty()
                {
                    let root = dag.groups[dag.root()]
                    for child in root.firstChild until root.firstChild + root.childCount
                    {
                        if dag.clusters[child].resident
                        {
                            dag.clusters[child].needed = streaming.plans
                        }
                    }
                }
            }

            // A caster that found no room for its clusters draws a level that is already there. A finer one would
            // hold the mesh in both forms, for the frames that its room takes to grow.
        }

        if shortSeeds or
           shortCamera or
           shortShadow or
           culling.overflowCasters or
           culling.overflowCameras or
           culling.overflowSeeds
        {
            culling.overflows += 1
        }

        // A caster short of room drew its classic level, which its view must not retain. The views of earlier
        // plans had their room and keep what they drew.
        if culling.overflowCasters or shortShadow or shadowUnseeded
        {
            .shadows.shortPlan    = .shadows.castersShort ? Math.min(.shadows.shortPlan, last.shadowPlan) : last.shadowPlan
            .shadows.castersShort = true
        }

        // The per-primitive counters identify the affected casters. Only a shortage
        // without that feedback needs to revisit the entire cache.
        if not culling.overflowCasters and (shortShadow or shadowUnseeded)
        {
            .shadows.virtual.redrawDrawn()
        }
    }

    // Draws again the pages where instances of `caster` found no room for their clusters: those of
    // `levels`, or every page of a primitive that names none.
    private mtd redrawOverflow(caster: ClusterCasterFeedback, levels: u32)
    {
        let virtual = ref .shadows.virtual
        if let streaming = .meshStreaming where levels and caster.primitive < streaming.byPrimitive.count
        {
            let mesh = streaming.byPrimitive[caster.primitive]
            if mesh < virtual.geometry.count
            {
                virtual.geometry[mesh].dirty |= levels
                return
            }
        }

        discard virtual.fallbackCasters.add(caster.primitive)
    }

    // The cluster cut and its occlusion pass run on the graphics queue. Service can
    // consume their feedback without waiting for a future frame to recycle the slot.
    mtd recordClusterDemandSubmission(ticket: SubmitTicket)
    {
        let culling = ref .gpuCulling
        if let streaming = .meshStreaming where culling.cutDeclared
        {
            let cut   = ref culling.cut
            let frame = ref cut.frames[cut.current]
            if frame.feedbackDemand
            {
                frame.demandBatch  = streaming.plans
                frame.demandTicket = ticket
            }
        }
    }

    // Checks the last camera batch while no frame can be writing its state. Pending native
    // submissions keep service awake without making the device thread wait for readback.
    mtd collectLastClusterDemand()->bool fail
    {
        if let streaming = .meshStreaming where streaming.hasClusters and streaming.plans
        {
            if .device is VulkanDevice as device
            {
                var waiting = try .collectClusterDemand(device, streaming, ref .viewState.gpuCulling)
                for view in .views where view.state
                {
                    let pending = try .collectClusterDemand(device, streaming, ref view.state!.gpuCulling)
                    waiting = waiting or pending
                }

                return waiting
            }
        }

        return false
    }

    private mtd collectClusterDemand(device: *VulkanDevice, streaming: *MeshStreaming, culling: *GpuCulling)->bool fail
    {
        let cut = ref culling.cut
        if cut.current >= cut.frames.count
        {
            return false
        }

        let frame = ref cut.frames[cut.current]
        if not frame.feedbackDemand or not frame.demandTicket.isValid() or frame.demandRead or frame.demandBatch != streaming.plans or
           frame.demandRevision != .clusterTables.revision or frame.demandActivity != streaming.clusterActivity or
           not culling.demandView.matches(ref frame.demandView)
        {
            return false
        }

        if not (try device.pollTicket(frame.demandTicket))
        {
            return true
        }

        let words = try cut.feedback(device, cut.current)
        let first = cast(u64, GpuClusterCut.HeaderWords) + frame.feedbackViews + frame.feedbackCasters
        frame.demandRead = true
        if words.count == first + frame.feedbackDemand
        {
            let previous = cut.demand.count
            .readClusterDemand(ref cut.demand, words[first to], frame.demandActivity)
            if cut.demand.count != previous
            {
                streaming.addClusterDemand(cut.demand.toSlice()[previous to])
                cut.demand.resize(previous)
                streaming.clusterFeedbackPending = true
            }
        }

        return false
    }

    // Decodes the clusters a frame's cuts needed, `words` holding the
    // value each needs for every cluster of every mesh of the tables, in order
    // ([[GpuClusterCut.feedback]]), as [[measureMeshClusters]] would for the same views.
    private mtd readClusterDemand(demands: *Array!{MeshClusterDemand}, words: [..] const u32, activity: u64)
        where ends demands
    {
        let streaming = .meshStreaming
        if not streaming or
           activity != streaming.clusterActivity or
           .clusterTables.revision != streaming.clusterRevision or
           .clusterTables.meshes.count != streaming.meshes.count
        {
            return
        }

        var base = 0_u64
        for mesh, number in .clusterTables.meshes
        {
            let streamed = ref streaming.meshes[number]
            if streamed.stage == .Dormant
            {
                base += mesh.clusterCount
                continue
            }

            for cluster in mesh.clusterCount where words[base + cluster]
            {
                let value = cast #bit (f32, words[base + cluster])
                demands.add({cast(u32, number), cast(u32, cluster), Math.min(value, MeshClusterDag.RootPriority) * streamed.priority})
            }

            base += mesh.clusterCount
        }
    }

    // Declares the cut of the frame in `graph` before the passes that draw its buckets, and returns
    // its cut buffer, which those passes read.
    mtd declareClusterCut(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let culling = ref .gpuCulling
        if culling.cutDeclared
        {
            return culling.cutPass.output
        }

        culling.cutDeclared      = true
        culling.cutPass.cut      = ref culling.cut
        culling.cutPass.output   = graph.importBuffer("cluster cut", culling.cut.output())
        culling.cutPass.readback = graph.importBuffer("cluster feedback", culling.cut.frames[culling.cut.current].readback, .CopyDest)
        culling.cutPass.stage    = .Whole

        // Seeded views come from the instance culling of the camera and of the shadow views,
        // between the reset of the cut and its traversal (std.prism.098).
        if culling.seeded and culling.instanced
        {
            culling.cutReset.cut    = ref culling.cut
            culling.cutReset.output = culling.cutPass.output
            culling.cutReset.stage  = .Reset
            let reset = graph.addPass("cluster cut reset", .Compute)
            graph.write(reset, culling.cutReset.output)
            recorders.add(ref culling.cutReset)
            .declareInstancePass(graph, recorders, culling.cutPass.output)
            if .viewState.shadowCulling.seedsCut
            {
                discard .declareShadowCulling(graph, recorders, culling.cutPass.output)
            }

            culling.cutPass.stage = .Traversal
        }

        let pass = graph.addPass("cluster cut", .Compute)
        graph.write(pass, culling.cutPass.output)
        graph.use(pass, culling.cutPass.readback, .CopyDest)
        culling.cutPass.visibility = {}
        if culling.occludes
        {
            culling.cutPass.visibility = graph.importBuffer("cluster visibility", culling.cut.visibility)
            graph.read(pass, culling.cutPass.visibility)
            graph.write(pass, culling.cutPass.visibility)
        }

        if culling.cut.classicActive
        {
            let levels = graph.importBuffer("classic camera levels", culling.cut.classicHistory)
            graph.read(pass, levels)
            graph.write(pass, levels)
        }

        recorders.add(ref culling.cutPass)
        return culling.cutPass.output
    }
}
