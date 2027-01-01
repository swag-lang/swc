#global internal

using Core, Core.Math, Core.Math.Geometry

// Pipelines for a primitive admitted to the seeded shadow cut for this frame.
struct ShadowSeedPipelines
{
    paged:   u32 = PipelineCache.Missing
    classic: u32 = PipelineCache.Missing
}

// One draw batch of the casters culled on the GPU for the shadow views of a frame: a primitive
// drawn with its shadow pipeline, as one indexed indirect draw in each view.
struct ShadowCullBucket
{
    primitive: u32
    pipeline:  u32     // Pipeline cache index of its shadow pipeline.
    offset:    u32     // Entry of the lists of a view where the bucket's instances start.
    index:     u32     // Position of the bucket, whose arguments come in that order in each view.
}

// The casters of one shadow view culled on the GPU, as its pass records them ([[ShadowPass]]).
struct ShadowCulledDraws
{
    buckets:   [..] const ShadowCullBucket = []
    buffer:    BufferHandle     // The frame's culled buffer: arguments, then the lists of each view.
    entry:     u32     // Its buffer table entry.
    arguments: u32     // Word of the arguments of the view's first bucket.
    position:  u32     // Word of the view's lists.
}

// The slots whose casters the CPU culls in the shadow views of a frame, when the GPU culls the
// others ([[ShadowCulling]]): `active` is off when the CPU culls every slot.
struct ShadowCasterSlots
{
    active:     bool
    slots:      [..] const u32  = []     // In slot order.
    primitives: [..] const bool = []     // The primitives the GPU draws for an undeformed instance.
}

// The casters of the shadow views of a world culled on the GPU (std.prism.012).
//
// With [[Prism.RenderSettings.gpuCulling]] and [[Prism.RenderSettings.gpuShadowCulling]], the
// primitives the camera culls on the GPU ([[GpuCulling]]) cast through the GPU too, but for those
// that filter light, cast from one side or cast no shadow. The culling of the
// shadow views on the CPU ([[ShadowMaps.cull]]) then walks only the slots of a deformed instance or
// of a mesh with a primitive the GPU does not draw, tracked from the world's change log as the
// camera's are ([[CpuCullSlots]]), in slot order, so that the casters it keeps are listed as with
// every slot. The test is the frustum of each view alone, so the GPU keeps exactly the casters the
// CPU would.
//
// Each frame sorts the primitives the GPU draws into buckets, one per primitive whose shadow
// pipeline is ready, shared by every view: the shadow pipelines ignore mirroring. A single
// compute pass ([[InstanceCullPass]], phase `ShadowViews`) tests every slot against every view
// drawn again this frame, one row of the dispatch per view, and appends the kept instances to the
// view's list of their bucket. Each shadow pass then draws its view's buckets with one indirect
// draw each, after its CPU casters: the CPU records as many commands for a view whatever the
// number of instances. A view's lists hold as many entries as the world has live undeformed slots
// that place each bucket's mesh, mirrored or not, so the culled buffer holds that many words for
// every view.
//
// A streamed primitive uploaded with its whole geometry is drawn from a bucket too until its first
// level arrives: a large scene places millions of them before its meshes are cooked. One that has
// no geometry at all yet is listed by neither processor.
//
// The streamed primitives whose camera views the instance culling seeds ([[ClusterSeeding]]) are
// culled here too, and seed the cut of their casters in each view the pass culls (std.prism.098):
// the cut builds the view of each caster it is seeded with, decides between its clusters and its
// classic level as [[Renderer.shadowMeshClusters]] does, and draws either into the buckets of that
// view ([[Renderer.prepareClusterDraws]]), so no CPU code runs per caster, the pages of the
// virtual shadow maps included. The pass then runs between the reset of the cut and its traversal
// ([[Renderer.declareClusterCut]]).
struct ShadowCulling
{
    active:     bool             // Whether the shadow views of the current frame cull on the GPU.
    primitives: Array!{bool}     // Whether the GPU draws each primitive in the shadow views, or seeds the cut of its casters.
    meshes:     Array!{bool}     // Whether it draws every primitive of each mesh.
    whole:      Array!{bool}     // Whether each primitive casts its whole geometry while its first level streams ([[Renderer.castsWhole]]).
    empty:      Array!{bool}     // Whether each primitive has nothing to cast until its first level arrives ([[Renderer.castsNothing]]).
    mixed:      Array!{bool}     // Whether the world places each primitive, which casts one face, with both windings.
    seeds:      Array!{ShadowSeedPipelines}
    source:     u64              // Revision of the camera's culling lists, zero for none.
    revision:   u64              // Changes when the lists do.
    cpuSlots:   CpuCullSlots     // The slots whose casters the CPU culls.
    ordered:    Array!{u32}      // The same, in slot order.
    orderedAt:  u64              // Membership of `cpuSlots` that `ordered` lists.
    seedsCut:   bool             // Whether the pass of the current frame seeds the cut.
    declared:   bool             // Whether the graph of the current frame declared the pass.

    buffers:  Array!{GpuCullBuffer}        // One per frame slot.
    buckets:  Array!{ShadowCullBucket}     // The buckets of the current frame.
    ordinals: Array!{u32}                  // Place of each shadow view among the culled views, or `NoView`.
    entries:  u32                          // Words of the lists of one view.
    lists:    u32                          // Word of the culled buffer where the lists start.
    current:  u32                          // Frame slot of the current frame.
    pass:     InstanceCullPass
}

impl ShadowCulling
{
    // Marks a shadow view the current frame does not cull on the GPU.
    const NoView = Swag.U32.Max

    // Returns the casters of shadow view `view` of the current frame culled on the GPU, none when
    // the view is not culled on the GPU.
    mtd const drawsOf(view: u64)->ShadowCulledDraws
    {
        if .buckets.isEmpty() or view >= .ordinals.count or .ordinals[view] == NoView
        {
            return {}
        }

        let ordinal = .ordinals[view]
        let buffer  = ref .buffers[.current]
        return {.buckets.toSlice(),
                buffer.output,
                buffer.outputDescriptor.index,
                ordinal * cast(u32, .buckets.count) * cast(u32, GpuCulling.ArgumentWords),
                .lists + ordinal * .entries}
    }

    // Updates the CPU caster list after the renderer has reserved the seeded draws.
    mtd select(world: *const RenderWorld)->ShadowCasterSlots
    {
        if not .active
        {
            return {}
        }

        let primitiveSlice = .primitives.toSlice()
        let meshSlice      = .meshes.toSlice()
        let filter         = CullFilter{true, primitiveSlice, meshSlice, .revision}
        .cpuSlots.moving = true
        .cpuSlots.refresh(world, filter)
        if .orderedAt != .cpuSlots.membership
        {
            .ordered.clear()
            .ordered.add(.cpuSlots.slots.toSlice())
            .ordered.sort()
            .orderedAt = .cpuSlots.membership
        }

        return {true, .ordered.toSlice(), primitiveSlice}
    }

    // Keeps on the CPU the primitives with neither a regular draw nor an admitted seed.
    mtd refreshEligibility(renderer: *const Renderer)
        where ends .meshes
        where ends .primitives
    {
        .primitives.clear()
        .meshes.clear()
        for eligible, primitive in renderer.cullPrimitives
        {
            let material = renderer.primitives[primitive].material

            // GPU buckets merge mirrored and ordinary draws. A single-sided caster that the world
            // places with both windings needs its own in the CPU draw list.
            let surface = ref renderer.materials[material]
            let mixed   = primitive < .mixed.count and .mixed[primitive]
            let lit     = not surface.filtersLight and not surface.castsNoShadow and not mixed
            let seeded  = primitive < .seeds.count and .seeds[primitive].paged != PipelineCache.Missing
            // Fixed streamed prototypes still contribute classic caster demand on the CPU.
            let whole = primitive < .whole.count and .whole[primitive]
            let empty = primitive < .empty.count and .empty[primitive]
            .primitives.add(empty or (((eligible and not renderer.cullsFixedStream(primitive)) or whole or seeded) and lit))
        }

        for mesh in renderer.meshFirst.count - 1
        {
            var every = true
            for primitive in renderer.meshFirst[mesh] until renderer.meshFirst[mesh + 1]
            {
                every = every and .primitives[primitive]
            }

            .meshes.add(every)
        }

        .source   = renderer.cullRevision
        .revision += 1
    }

    mtd release(device: IDevice)
    {
        for ref buffer in .buffers
        {
            buffer.release(device)
        }

        .buffers.free()
        .buckets.free()
        .ordinals.free()
        .whole.free()
        .empty.free()
        .mixed.free()
        .seeds.free()
        .source   = 0
        .cpuSlots = {}
        .ordered.free()
        .orderedAt = 0
    }

    // An empty world has no casters or eligibility lists to retain.
    mtd releaseEmpty(device: IDevice)
    {
        .release(device)
        .primitives.free()
        .meshes.free()
        .active   = false
        .seedsCut = false
        .declared = false
    }
}

private struct ShadowCullLayout
{
    lists:       u64
    map:         u64
    frustum:     u64
    inputWords:  u64
    scratch:     u64
    outputWords: u64
}

private func shadowCullLayout(views, buckets, entries, primitives, treeWords: u64)->ShadowCullLayout
{
    let blocks  = buckets * views
    let lists   = blocks * GpuCulling.ArgumentWords
    let map     = lists + blocks
    let frustum = map + primitives * 2
    let inputs  = frustum + views * (#sizeof(Shading.CullPlanes) / #sizeof(u32))
    let scratch = lists + views * entries
    return {lists, map, frustum, inputs, scratch, scratch + treeWords}
}

// A bucket reserves one entry per undeformed slot of its mesh, with either winding.
private func shadowMeshCapacity(counts: [..] const u32, mesh: u64)->u64
{
    let first = mesh * 2
    let normal = first < counts.count ? cast(u64, counts[first]) : 0
    let mirrored = first + 1 < counts.count ? cast(u64, counts[first + 1]) : 0
    return normal + mirrored
}

// The culling of the shadow casters on the GPU ([[ShadowCulling]]).
impl Renderer
{
    // Admit the same seeded casters to the CPU exclusion filter and to the GPU cut.
    // Preparing their pipelines may queue work. A pending pipeline leaves the caster on the CPU.
    mtd prepareShadowSeeds(world: *const RenderWorld, frame: *const CameraFrame, enabled: bool) fail
    {
        let culling = ref .viewState.shadowCulling
        let slots = world.slotCount()
        let table = .drawTable()
        let views = enabled and slots != 0 and table.cullRecords.count == slots ? shadowRedraws(ref .shadows) : 0
        culling.active = views != 0
        if not culling.active
        {
            return
        }

        if .shadows.virtual.marking
        {
            // A page bucket's indirect arguments name its compacted list with a first instance.
            let features = .device.features()
            if not features.indirectFirstInstance and not features.indirectCount
            {
                culling.active = false
                return
            }
        }

        var candidates: [..] const bool = []
        if let source = frame.clusterSeeds where .gpuCulling.cutsOnGpu and source.count and source.seeds.count == .primitives.count
        {
            candidates = source.seeds.toSlice()
        }

        // A mesh that the world mirrors, and whose single-sided material casts one face, has two windings.
        var changed = culling.mixed.count != .primitives.count
        culling.mixed.resize(.primitives.count)
        for mesh in .meshFirst.count - 1
        {
            let isMirrored = mesh * 2 + 1 < table.meshCounts.count and table.meshCounts[mesh * 2 + 1] != 0
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1]
            {
                let mixed = isMirrored and .materials[.primitives[primitive].material].frontFaceShadow
                changed = changed or mixed != culling.mixed[primitive]
                culling.mixed[primitive] = mixed
            }
        }

        changed = changed or candidates.count != culling.seeds.count
        culling.seeds.resize(candidates.count)
        for candidate, primitive in candidates
        {
            var next: ShadowSeedPipelines
            if candidate or .waitingShadowRoot(primitive)
            {
                next = try .shadowSeedPipelines(cast(u32, primitive))
            }

            changed = changed or (next.paged == PipelineCache.Missing) != (culling.seeds[primitive].paged == PipelineCache.Missing)
            culling.seeds[primitive] = next
        }

        // A level that arrives takes the primitive out of the buckets of whole geometry, or gives
        // it something to cast.
        changed = changed or culling.whole.count != .primitives.count
        culling.whole.resize(.primitives.count)
        culling.empty.resize(.primitives.count)
        for primitive in .primitives.count
        {
            let whole = .castsWhole(primitive)
            let empty = .castsNothing(primitive)
            changed = changed or whole != culling.whole[primitive] or empty != culling.empty[primitive]
            culling.whole[primitive] = whole
            culling.empty[primitive] = empty
        }

        if changed or culling.source != .cullRevision
        {
            culling.refreshEligibility(me)
        }
        // The CPU caster filter runs after this step. Keep all casters there if the
        // replicated lists cannot be bound, even if the camera's lists still fit.
        culling.active = .fitsShadowCulling(table, views)
    }

    // Reports whether streamed primitive `primitive` draws the whole geometry it was uploaded with,
    // until its first level arrives. Without a level to choose or to ask for, the GPU culls its
    // casters as those of a primitive that does not stream.
    private mtd const castsWhole(primitive: u64)->bool
    {
        let gpu = ref .primitives[primitive]
        if let streaming = .meshStreaming
        {
            return primitive < streaming.byPrimitive.count and
                   streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed and
                   not gpu.levelCount and
                   gpu.indexCount != 0 and
                   gpu.indices.isValid() and
                   not .materials[gpu.material].transparent
        }

        return false
    }

    // Reports whether streamed primitive `primitive` has no geometry yet, neither its own nor a
    // level: no processor has a caster to list for it. A large scene places millions of such
    // instances while its meshes load.
    private mtd const castsNothing(primitive: u64)->bool
    {
        let gpu = ref .primitives[primitive]
        if let streaming = .meshStreaming
        {
            return primitive < streaming.byPrimitive.count and
                   streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed and
                   not gpu.levelCount and
                   not gpu.indexCount and
                   not .cullPrimitives[primitive]
        }

        return false
    }

    private func shadowRedraws(shadows: *const ShadowMaps)->u64
    {
        var result = 0_u64
        for index in shadows.viewCount where not shadows.views[index].retained
        {
            result += 1
        }

        return result
    }

    private mtd const fitsShadowCulling(table: *const DrawTable, views: u64)->bool
    {
        let culling = ref .viewState.shadowCulling
        let counts = table.meshCounts.toSlice()
        let limit  = .device.features().maxStorageBufferBytes / #sizeof(u32)
        var buckets, entries: u64
        for mesh in .meshFirst.count - 1
        {
            let capacity = shadowMeshCapacity(counts, mesh)
            if not capacity
            {
                continue
            }

            // Count every eligible regular bucket. A pending pipeline can only
            // reduce the actual allocation once the draw lists are prepared.
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where culling.primitives[primitive] and (.cullPrimitives[primitive] or culling.whole[primitive])
            {
                buckets += 1
                entries += capacity
            }
        }

        if entries > limit / views
        {
            return false
        }

        let layout = shadowCullLayout(views, buckets, entries, .primitives.count, table.tree.scratchWords(views))
        return layout.inputWords <= limit and layout.outputWords <= limit
    }

    // While the streaming loader fills a root, its merged base is already
    // sufficient to cast. Use the existing per-page instance lists instead
    // of sorting every placement on the CPU for every shadow view.
    private mtd const waitingShadowRoot(primitive: u64)->bool
    {
        let gpu = ref .primitives[primitive]
        if not .shadows.virtual.marking or not gpu.levelCount or gpu.levelResident + 1 != gpu.levelCount
        {
            return false
        }

        if let streaming = .meshStreaming where primitive < streaming.byPrimitive.count
        {
            let index = streaming.byPrimitive[primitive]
            if index != MeshStreaming.NotStreamed
            {
                let mesh = ref streaming.meshes[index]
                return mesh.pack and not mesh.clustersFailed and not mesh.clusters.isEmpty() and
                       not mesh.clusters.isGroupResident(mesh.clusters.root())
            }
        }

        return false
    }

    private mtd shadowSeedPipelines(primitive: u32)->ShadowSeedPipelines fail
    {
        let gpu = ref .primitives[primitive]
        if .materials[gpu.material].filtersLight or
           .materials[gpu.material].castsNoShadow or
           (primitive < .viewState.shadowCulling.mixed.count and .viewState.shadowCulling.mixed[primitive]) or
           (not .seedsClusterCut(primitive) and not .waitingShadowRoot(primitive)) or
           not gpu.indexCount or
           gpu.levelResident >= gpu.levelCount
        {
            return {}
        }

        let streaming = unwrap .meshStreaming
        if gpu.levelCount != streaming.meshes[streaming.byPrimitive[primitive]].levels.count or
           not .meshLevels[gpu.levelFirst + gpu.levelResident].indices.isValid()
        {
            return {}
        }

        let cache   = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        let paged   = try .pipelineFor(gpu, .Shadow, false, false, paged: true)
        let classic = try .pipelineFor(gpu, .Shadow, false, false)
        if not try .materialPipelineReady(paged, cache, optional: true) or
           not try .materialPipelineReady(classic, cache)
        {
            return {}
        }

        return {paged, classic}
    }

    // Numbers in `ShadowCulling.ordinals` the first `views` shadow views that the GPU culls in the
    // current frame, those drawn again, and returns how many; none when the frame's shadow views
    // do not cull on the GPU. The draw table of the frame must be uploaded.
    mtd numberShadowViews(world: *const RenderWorld, views: u64)->u32
        where ends .shadowCulling.ordinals
    {
        let culling = ref .viewState.shadowCulling
        culling.ordinals.clear()
        let table = .drawTable()
        let slots = world.slotCount()
        if not culling.active or
           not views or
           not slots or
           table.cullRecords.count != slots
        {
            return 0
        }

        culling.ordinals.reserve(views)
        var result = 0_u32
        for index in views
        {
            culling.ordinals.add(.shadows.views[index].retained ? ShadowCulling.NoView : result)
            if not .shadows.views[index].retained
            {
                result += 1
            }
        }

        return result
    }

    // Sorts the primitives the GPU draws in the shadow views into the buckets of the frame of
    // frame slot `slot`, and writes the arguments, positions, buckets and planes the culling pass
    // reads into the culling input of the slot, for the first `views` shadow views that are drawn
    // again. Leaves no bucket when the frame's shadow views do not cull on the GPU. The draw table
    // of the frame must be uploaded, and the frame's cut prepared: the primitives whose casters it
    // seeds ([[Shading.CutPrimitive.shadow]]) seed it from this pass.
    mtd prepareShadowCulledDraws(world: *const RenderWorld, slot: u32, views: u64) fail
    {
        let culling = ref .viewState.shadowCulling
        culling.buckets.clear()
        culling.seedsCut = false
        culling.declared = false
        let viewCount = .numberShadowViews(world, views)
        if not viewCount
        {
            return
        }

        // The primitives whose casters seed the cut.
        let cut   = ref .gpuCulling
        let table = .drawTable()
        let slots = world.slotCount()
        var seeds: [..] const Shading.CutPrimitive = []
        if cut.seeded and cut.instanced
        {
            seeds = cut.seeds.toSlice()
        }

        var seeding = false
        for seed in seeds where seed.shadow != Shading.CutNone
        {
            seeding = true
            break
        }

        let cache   = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        let counts  = table.meshCounts.toSlice()
        var entries = 0_u64
        for mesh in .meshFirst.count - 1
        {
            let capacity = shadowMeshCapacity(counts, mesh)
            if not capacity
            {
                continue
            }

            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where culling.primitives[primitive] and (.cullPrimitives[primitive] or culling.whole[primitive])
            {
                let pipeline = try .pipelineFor(ref .primitives[primitive], .Shadow, false, false)
                if try .materialPipelineReady(pipeline, cache)
                {
                    culling.buckets.add(ShadowCullBucket{primitive, pipeline, cast(u32, entries), cast(u32, culling.buckets.count)})
                    entries += capacity
                }
            }
        }

        if culling.buckets.isEmpty() and not seeding
        {
            return
        }

        // The input holds the arguments of each bucket for each view, the first entry of each,
        // the bucket of each primitive, then the planes of each view. The culled buffer holds the
        // arguments, then the lists of each view.
        let buckets = culling.buckets.count
        let layout  = shadowCullLayout(viewCount, buckets, entries, .primitives.count, table.tree.scratchWords(viewCount))
        let lists   = layout.lists
        let map     = layout.map
        let frustum = layout.frustum
        let words   = try GpuCullBuffer.reserve(.device, ref culling.buffers, slot, layout.inputWords, layout.outputWords)
        culling.current = slot
        culling.entries = cast(u32, entries)
        culling.lists   = cast(u32, lists)
        for index in map until frustum
        {
            words[index] = GpuCulling.NoBucket
        }

        for seed, primitive in seeds where seed.shadow != Shading.CutNone
        {
            words[map + primitive * 2]     = GpuCulling.Seed
            words[map + primitive * 2 + 1] = GpuCulling.Seed
        }

        for bucket, index in culling.buckets
        {
            words[map + cast(u64, bucket.primitive) * 2]     = cast(u32, index)
            words[map + cast(u64, bucket.primitive) * 2 + 1] = cast(u32, index)
            let indexCount = .primitives[bucket.primitive].indexCount
            for view in viewCount
            {
                let block = view * buckets + index
                let first = block * GpuCulling.ArgumentWords
                words[first]         = indexCount
                words[first + 1]     = 0
                words[first + 2]     = 0
                words[first + 3]     = 0
                words[first + 4]     = 0
                words[lists + block] = cast(u32, lists + view * entries) + bucket.offset
            }
        }

        // The planes the CPU culls each view with ([[CullPlanes.from]]).
        let planes = Swag.makeSlice(cast([*] Shading.CullPlanes, words.buffer + frustum), viewCount)
        for index in views where culling.ordinals[index] != ShadowCulling.NoView
        {
            planes[culling.ordinals[index]] = {planesOf(Frustum3.fromMatrix(.shadows.views[index].viewProjection))}
        }

        let buffer = ref culling.buffers[slot]
        try .device.flushBuffer(buffer.input, 0, layout.inputWords * #sizeof(u32))
        try .prepareInstanceCullPipelines(false)
        let hierarchy = .gpuCulling.treeCulling and table.hasHierarchy()
        with ref culling.pass
        {
            .pipelines = me.instanceCullPipelines
            .buffer    = buffer.output
            .pyramid   = {}
            .groups    = cast(u32, (slots + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)
            .firstFlat = hierarchy ? cast(u32, table.firstFlatSlot()) : 0
            .levels    = hierarchy ? table.tree.levels : 0
            .leaves    = hierarchy ? table.tree.leaves : 0
            .constants = Shading.InstanceCullPush{drawTable: table.binding(),
                                                  cullTable: table.cullBinding(),
                                                  boxes: table.primitiveBoxes.descriptor.index,
                                                  meshes: table.meshPrimitives.descriptor.index,
                                                  input: buffer.inputDescriptor.index,
                                                  output: buffer.outputDescriptor.index,
                                                  slotCount: cast(u32, slots),
                                                  bucketCount: cast(u32, buckets),
                                                  frustum: cast(u32, frustum),
                                                  phase: .ShadowViews,
                                                  viewCount: viewCount,
                                                  tree: hierarchy ? table.tree.buffer.descriptor.index : Shading.NoCullTree,
                                                  scratch: cast(u32, layout.scratch)}
            if seeding
            {
                .constants.seedBase     = cut.cut.constants.seedBase
                .constants.seedCapacity = cut.cut.constants.seedCapacity
                .constants.cutViews     = cut.cut.constants.viewCount
                .constants.seeds        = cut.cut.buffer.descriptor.index
                .constants.cutTable     = cut.cut.constants.views
                .constants.cutFrame     = cut.cut.constants.frameTable
            }
        }

        culling.seedsCut = seeding
    }

    // Declares the culling pass of the shadow views of the frame in `graph`, once, before the
    // shadow passes that draw its buckets, and returns its culled buffer, which those passes read;
    // nothing without a bucket. A pass that seeds the cut writes `cut`, the cut buffer, between the
    // reset of the cut and its traversal ([[declareClusterCut]]).
    mtd declareShadowCulling(graph: *RenderGraph, recorders: *Array!{IRenderPass}, cut: GraphResource = {})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let culling = ref .viewState.shadowCulling
        if culling.declared or (culling.buckets.isEmpty() and not culling.seedsCut)
        {
            return culling.declared and not culling.buckets.isEmpty() ? culling.pass.output : GraphResource{}
        }

        let buffer = ref culling.buffers[culling.current]
        culling.declared    = true
        culling.pass.input  = graph.importBuffer("shadow culling input", buffer.input)
        culling.pass.output = graph.importBuffer("culled shadow casters", buffer.output)
        let pass = graph.addPass("shadow culling", .Compute)
        graph.read(pass, culling.pass.input)
        graph.write(pass, culling.pass.output)
        if culling.seedsCut and cut.isValid()
        {
            graph.write(pass, cut)
        }

        recorders.add(ref culling.pass)
        return culling.buckets.isEmpty() ? GraphResource{} : culling.pass.output
    }
}

// Records the indirect draws of the buckets `buckets` of the GPU cluster cut of the frame, whose
// cut buffer `cut` names, the clusters of the casters of one shadow view, with their shadow
// pipelines: each cluster is one draw from the bucket's chunk of the page pool, whose first
// instance is its place in the bucket's slots, after which the bucket holds the distance each
// caster moves away from the light ([[ShadowClusterBucket]]), read when the renderer moves casters.
// A bucket with a mesh pipeline draws through the task and mesh stages instead, one task
// workgroup per 32 of its draws, as [[recordCutClusters]] draws the camera's. A bucket of a
// classic level draws that level's indices from its buffers, one draw per caster. With `counts`, a
// page slot of the virtual shadow maps reads the count of the draws of each bucket from `counts`,
// five words per bucket. A single indexed draw uses all five as arguments,
// other runs use the first as a count ([[Renderer.planVirtualSlotDraws]]).
func recordShadowClusterDraws(renderer: *const Renderer, cut: CulledDraws, buckets: [..] const ShadowClusterBucket, commands: *CommandList, frameRecord: u32, counts: DrawGate = {}, binBase: u32 = 0)
    where ends commands.commands
{
    let pipelines = renderer.activeView.isValid() ? ref renderer.viewState.shadowPipelines : ref renderer.pipelines
    let meshPipelines = renderer.usesViewShadowMeshPipelines() ? ref renderer.viewState.shadowMeshPipelines : ref renderer.meshPipelines
    var pipeline  = Swag.U32.Max
    var constants = renderer.recordedDraws.constants
    constants.frame        = frameRecord
    constants.drawSlots    = cut.entry
    constants.levelFade    = 0
    constants.casterOffset = 0
    // Some drivers carry the count of an indirect-count draw into a later indexed indirect
    // draw. Draw the instanced classic buckets before any cluster bucket can leave such a count.
    for round in 2
    {
        for bucket, index in buckets where (round == 0) == bucket.isInstanced()
        {
            let gpu         = ref renderer.primitives[bucket.primitive]
            let countBuffer = counts.isValid() ? counts.buffer : cut.buffer
            let countOffset = counts.isValid() ? counts.offset + index * DrawGate.ArgumentBytes : cast(u64, bucket.count) * #sizeof(u32)
            if renderer.casterOffsets
            {
                constants.casterOffset = -cast(f32, bucket.capacity)
            }

            // Through the mesh stages, the task stage reads the count and arguments of the bucket's
            // draws, and the mesh stage the distance of each caster after its slot.
            if bucket.meshPipeline != PipelineCache.Missing
            {
                meshPipelines.bind(commands, bucket.meshPipeline)
                pipeline = Swag.U32.Max
                var push = Shading.MeshletPush{forward: constants}
                push.forward.material  = gpu.material
                push.forward.draw      = bucket.position
                push.forward.drawSlots = 0
                push.clusters          = [cut.entry, bucket.arguments, bucket.capacity, bucket.count]
                push.cut               = [bucket.meshBuffers[0], bucket.meshBuffers[1], bucket.meshBuffers[2], gpu.extraStride / cast(u32, #sizeof(f32))]
                push.occlusion[0]      = counts.isValid() ? 1 : 0     // Enables packed cluster bounds testing against a virtual page.
                if binBase and bucket.pageBin != NoLevel
                {
                    let bin = binBase + bucket.pageBin
                    push.occlusion = [counts.entry, bin, 0, 0]
                    commands.setPushConstants(push)
                    commands.drawMeshTasksIndirect(counts.buffer, cast(u64, bin) * #sizeof(u32), 1)
                    continue
                }

                commands.setPushConstants(push)
                let record = cast(u64, bucket.meshRecord) * #sizeof(u32)
                if renderer.device.features().indirectCount
                {
                    commands.drawMeshTasksIndirectCount(cut.buffer, record, countBuffer, countOffset, 1)
                }
                else
                {
                    commands.drawMeshTasksIndirect(cut.buffer, record, 1)
                }

                continue
            }

            if bucket.pipeline != pipeline
            {
                pipelines.bind(commands, bucket.pipeline)
                pipeline = bucket.pipeline
            }

            let compact = binBase and bucket.pageBin != NoLevel and bucket.isInstanced()
            constants.drawSlots = compact ? counts.entry : cut.entry
            constants.draw     = compact ? binBase + bucket.pageBin + 5 : bucket.position
            constants.material = gpu.material
            if bucket.level != NoLevel
            {
                let level = ref renderer.meshLevels[bucket.level]
                commands.setVertexBuffer(0, level.vertices, cast(u32, #sizeof(Vertex)))
                if level.extras.isValid()
                {
                    commands.setVertexBuffer(1, level.extras, gpu.extraStride)
                }

                commands.setIndexBuffer(level.indices, .U32)
                commands.setPushConstants(constants)
            }
            else
            {
                // Each caster is one draw of the indices of its page.
                commands.setIndexBuffer(renderer.clusterPages.chunks[bucket.chunk].words, .U16)
                commands.setPushConstants(Shading.PagedPush{forward: constants, pages: [renderer.clusterPages.chunks[bucket.chunk].storage.index, 0, 0, 0]})
            }

            if compact
            {
                commands.drawIndexedIndirect(counts.buffer, cast(u64, binBase + bucket.pageBin) * #sizeof(u32), 1)
            }
            else if binBase and bucket.pageBin != NoLevel
            {
                let bin = cast(u64, binBase + bucket.pageBin)
                commands.drawIndexedIndirectCount(counts.buffer, (bin + 4) * #sizeof(u32), counts.buffer, (bin + 3) * #sizeof(u32), bucket.capacity)
            }
            else if counts.isValid() and (bucket.capacity == 1 or bucket.isInstanced())
            {
                commands.drawIndexedIndirect(counts.buffer, countOffset, 1)
            }
            else if bucket.isInstanced()
            {
                commands.drawIndexedIndirect(cut.buffer, cast(u64, bucket.arguments) * #sizeof(u32), 1)
            }
            else
            {
                commands.drawIndexedIndirectCount(cut.buffer, cast(u64, bucket.arguments) * #sizeof(u32), countBuffer, countOffset, bucket.capacity)
            }
        }
    }
}

// Records the indirect draws of the buckets `buckets` of `draws`, the casters of one shadow view
// culled on the GPU, with their shadow pipelines. With `gate`, a page slot of the virtual shadow
// maps draws each bucket through the arguments of `gate` instead, five words a bucket in the
// order of their `index`, whose first instance places the instances the GPU kept for its page in
// the same buffer ([[Renderer.planVirtualSlotDraws]]).
func recordShadowCulledDraws(renderer: *const Renderer, draws: ShadowCulledDraws, buckets: [..] const ShadowCullBucket, commands: *CommandList, frameRecord: u32, gate: DrawGate = {})
    where ends commands.commands
{
    let pipelines = renderer.activeView.isValid() ? ref renderer.viewState.shadowPipelines : ref renderer.pipelines
    var pipeline  = Swag.U32.Max
    var constants = renderer.recordedDraws.constants
    constants.frame        = frameRecord
    constants.drawSlots    = draws.entry
    constants.levelFade    = 0
    constants.casterOffset = 0
    for bucket in buckets
    {
        if bucket.pipeline != pipeline
        {
            pipelines.bind(commands, bucket.pipeline)
            pipeline = bucket.pipeline
        }

        let gpu = ref renderer.primitives[bucket.primitive]
        commands.setVertexBuffer(0, gpu.vertices, cast(u32, #sizeof(Vertex)))
        if gpu.extras.isValid()
        {
            commands.setVertexBuffer(1, gpu.extras, gpu.extraStride)
        }

        commands.setIndexBuffer(gpu.indices, .U32)
        constants.material = gpu.material
        if gate.isValid()
        {
            constants.draw      = 0
            constants.drawSlots = gate.entry
            commands.setPushConstants(constants)
            commands.drawIndexedIndirect(gate.buffer, gate.offset + bucket.index * DrawGate.ArgumentBytes, 1)
            continue
        }

        constants.draw = draws.position + bucket.offset
        commands.setPushConstants(constants)
        commands.drawIndexedIndirect(draws.buffer, cast(u64, draws.arguments + bucket.index * cast(u32, GpuCulling.ArgumentWords)) * #sizeof(u32), 1)
    }
}
