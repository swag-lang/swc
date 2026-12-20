#global internal

using Core, Core.Math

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
// whose material filters light, which the thin-caster pass draws from the CPU. The culling of the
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
    seeding:    Array!{bool}     // Whether it seeds the cut of the casters of each primitive.
    source:     u64              // Revision of the camera's culling the lists above follow, zero for none,
    seedSource: u64              // and of the seeds they count, zero for none.
    revision:   u64              // Changes when the lists do.
    cpuSlots:   CpuCullSlots     // The slots whose casters the CPU culls.
    ordered:    Array!{u32}      // The same, in slot order.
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

    // Words of the frustum of one view in the culling input: six planes.
    const FrustumWords = 24_u64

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

    // Decides whether the shadow views of a frame cull on the GPU, with `active`, and brings the
    // slots the CPU culls up to date with `world`; the primitives of `seeds`, whose camera views
    // the frame seeds, leave the CPU's culling too. Returns what the CPU culls.
    mtd select(renderer: *const Renderer, world: *const RenderWorld, active: bool, seeds: maybe *const ClusterSeedSet = null)->ShadowCasterSlots
    {
        .active = active
        if not active
        {
            return {}
        }

        let seedSource = seeds ? seeds.revision : 0
        if .source != renderer.cullRevision or .seedSource != seedSource
        {
            .refreshEligibility(renderer, seeds)
        }

        let primitiveSlice = .primitives.toSlice()
        let meshSlice      = .meshes.toSlice()
        let filter         = CullFilter{true, primitiveSlice, meshSlice, .revision}
        .cpuSlots.moving = true
        .cpuSlots.refresh(world, filter)
        .ordered.clear()
        .ordered.add(.cpuSlots.slots.toSlice())
        .ordered.sort()
        return {true, .ordered.toSlice(), primitiveSlice}
    }

    // Decides which primitives the GPU draws in the shadow views: those of the camera's culling
    // and of `seeds` whose material does not filter light.
    private mtd refreshEligibility(renderer: *const Renderer, seeds: maybe *const ClusterSeedSet)
    {
        .primitives.clear()
        .meshes.clear()
        .seeding.clear()
        for eligible, primitive in renderer.cullPrimitives
        {
            let material = renderer.primitives[primitive].material
            let lit      = not renderer.materials[material].filtersLight
            let seeded   = seeds and primitive < seeds.seeds.count and seeds.seeds[primitive]
            .primitives.add((eligible or seeded) and lit)
            .seeding.add(seeded and lit)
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

        .source     = renderer.cullRevision
        .seedSource = seeds ? seeds.revision : 0
        .revision   += 1
    }

    mtd release(device: IDevice)
    {
        for ref buffer in .buffers
        {
            buffer.release(device)
        }

        .buffers.clear()
        .buckets.clear()
        .ordinals.clear()
        .source     = 0
        .seedSource = 0
        .cpuSlots   = {}
    }
}

// The culling of the shadow casters on the GPU ([[ShadowCulling]]).
impl Renderer
{
    // Numbers in `ShadowCulling.ordinals` the first `views` shadow views that the GPU culls in the
    // current frame, those drawn again, and returns how many; none when the frame's shadow views
    // do not cull on the GPU. The draw table of the frame must be uploaded.
    mtd numberShadowViews(world: *const RenderWorld, views: u64)->u32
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
    // seeds ([[ClusterSeedPrimitive.shadow]]) seed it from this pass.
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
        var seeds: [..] const ClusterSeedPrimitive = []
        if cut.seeded and cut.instanced
        {
            seeds = cut.seeds.toSlice()
        }

        var seeding = false
        for seed in seeds where seed.shadow != ClusterSeedPrimitive.NoBucket
        {
            seeding = true
            break
        }

        // A bucket holds an entry for every undeformed slot that places its mesh, mirrored or not.
        func countOf(counts: [..] const u32, index: u64)->u64 => index < counts.count ? counts[index] : 0

        let cache   = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        let counts  = table.meshCounts.toSlice()
        var entries = 0_u64
        for mesh in .meshFirst.count - 1
        {
            let capacity = countOf(counts, cast(u64, mesh) * 2) + countOf(counts, cast(u64, mesh) * 2 + 1)
            if not capacity
            {
                continue
            }

            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where culling.primitives[primitive] and .cullPrimitives[primitive]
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
        let buckets = cast(u64, culling.buckets.count)
        let blocks  = buckets * viewCount
        let lists   = blocks * GpuCulling.ArgumentWords
        let map     = lists + blocks
        let frustum = map + .primitives.count * 2
        let inputs  = frustum + viewCount * ShadowCulling.FrustumWords
        let scratch = lists + viewCount * entries
        let words   = try GpuCullBuffer.reserve(.device, ref culling.buffers, slot, inputs, scratch + table.tree.scratchWords(viewCount))
        culling.current = slot
        culling.entries = cast(u32, entries)
        culling.lists   = cast(u32, lists)
        for index in map until frustum
        {
            words[index] = GpuCulling.NoBucket
        }

        for seed, primitive in seeds where seed.shadow != ClusterSeedPrimitive.NoBucket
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
        for index in views where culling.ordinals[index] != ShadowCulling.NoView
        {
            let planes = Frustum3.fromMatrix(.shadows.views[index].viewProjection)
            let base   = frustum + culling.ordinals[index] * ShadowCulling.FrustumWords
            for plane, side in [planes.left, planes.right, planes.bottom, planes.top, planes.near, planes.far]
            {
                let first = base + side * 4
                words[first]     = cast #bit (u32, plane.normal.x)
                words[first + 1] = cast #bit (u32, plane.normal.y)
                words[first + 2] = cast #bit (u32, plane.normal.z)
                words[first + 3] = cast #bit (u32, plane.distance)
            }
        }

        let buffer = ref culling.buffers[slot]
        try .device.flushBuffer(buffer.input, 0, inputs * #sizeof(u32))
        try .prepareInstanceCullPipelines(false)
        with ref culling.pass
        {
            .pipelines = me.instanceCullPipelines
            .buffer    = buffer.output
            .pyramid   = {}
            .groups    = cast(u32, (slots + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)
            .levels    = me.gpuCulling.treeCulling ? table.tree.levels : 0
            .constants = InstanceCullConstants{drawTable: table.buffer.descriptor.index,
                                               cullTable: table.cullBuffer.descriptor.index,
                                               boxes: table.primitiveBoxes.descriptor.index,
                                               meshes: table.meshPrimitives.descriptor.index,
                                               input: buffer.inputDescriptor.index,
                                               output: buffer.outputDescriptor.index,
                                               slotCount: cast(u32, slots),
                                               bucketCount: cast(u32, buckets),
                                               frustum: cast(u32, frustum),
                                               phase: InstanceCullConstants.ShadowViews,
                                               viewCount: viewCount,
                                               tree: me.gpuCulling.treeCulling ? table.tree.buffer.descriptor.index : GpuCulling.NoTree,
                                               scratch: cast(u32, scratch)}
            if seeding
            {
                .constants.seedBase     = cut.cut.constants.seedBase
                .constants.seedCapacity = cut.cut.constants.seedCapacity
                .constants.cutViews     = cut.cut.constants.viewCount
                .constants.seeds        = cut.cut.frames[cut.cut.current].outputDescriptor.index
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
{
    let pipelines = renderer.activeView.isValid() ? ref renderer.viewState.shadowPipelines : ref renderer.pipelines
    var pipeline  = Swag.U32.Max
    var constants = renderer.recordedDraws.constants
    constants.frameRecord  = frameRecord
    constants.drawSlots    = cut.entry
    constants.levelFade    = 0
    constants.casterOffset = 0
    for bucket, index in buckets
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
            commands.setPipeline(renderer.meshPipelines.handle(bucket.meshPipeline))
            pipeline = Swag.U32.Max
            var push = MeshForwardConstants{forward: constants}
            push.forward.materialIndex = gpu.material
            push.forward.drawIndex     = bucket.position
            push.forward.drawSlots     = 0
            push.clusters              = [cut.entry, bucket.arguments, bucket.capacity, bucket.count]
            push.cut                   = [bucket.meshBuffers[0], bucket.meshBuffers[1], bucket.meshBuffers[2], gpu.extraStride / cast(u32, #sizeof(f32))]
            push.occlusion[0]          = counts.isValid() ? 1 : 0     // Enables packed cluster bounds testing against a virtual page.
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
            commands.setPipeline(pipelines.handle(bucket.pipeline))
            pipeline = bucket.pipeline
        }

        constants.drawIndex     = bucket.position
        constants.materialIndex = gpu.material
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
            // Each caster is one draw of the corners of its page.
            commands.setIndexBuffer(renderer.clusterPages.corners, .U32)
            commands.setPushConstants(PagedConstants{constants, [renderer.clusterPages.chunks[bucket.chunk].storage.index, 0, 0, 0]})
        }

        if counts.isValid() and bucket.capacity == 1
        {
            commands.drawIndexedIndirect(counts.buffer, countOffset, 1)
        }
        else if binBase and bucket.pageBin != NoLevel
        {
            let bin = cast(u64, binBase + bucket.pageBin)
            commands.drawIndexedIndirectCount(counts.buffer, (bin + 4) * #sizeof(u32), counts.buffer, (bin + 3) * #sizeof(u32), bucket.capacity)
        }
        else
        {
            commands.drawIndexedIndirectCount(cut.buffer, cast(u64, bucket.arguments) * #sizeof(u32), countBuffer, countOffset, bucket.capacity)
        }
    }
}

// Records the indirect draws of the buckets `buckets` of `draws`, the casters of one shadow view
// culled on the GPU, with their shadow pipelines. With `gate`, a page slot of the virtual shadow
// maps draws each bucket through the arguments of `gate` instead, five words a bucket in the
// order of their `index`, whose first instance places the instances the GPU kept for its page in
// the same buffer ([[Renderer.planVirtualSlotDraws]]).
func recordShadowCulledDraws(renderer: *const Renderer, draws: ShadowCulledDraws, buckets: [..] const ShadowCullBucket, commands: *CommandList, frameRecord: u32, gate: DrawGate = {})
{
    let pipelines = renderer.activeView.isValid() ? ref renderer.viewState.shadowPipelines : ref renderer.pipelines
    var pipeline  = Swag.U32.Max
    var constants = renderer.recordedDraws.constants
    constants.frameRecord  = frameRecord
    constants.drawSlots    = draws.entry
    constants.levelFade    = 0
    constants.casterOffset = 0
    for bucket in buckets
    {
        if bucket.pipeline != pipeline
        {
            commands.setPipeline(pipelines.handle(bucket.pipeline))
            pipeline = bucket.pipeline
        }

        let gpu = ref renderer.primitives[bucket.primitive]
        commands.setVertexBuffer(0, gpu.vertices, cast(u32, #sizeof(Vertex)))
        if gpu.extras.isValid()
        {
            commands.setVertexBuffer(1, gpu.extras, gpu.extraStride)
        }

        commands.setIndexBuffer(gpu.indices, .U32)
        constants.materialIndex = gpu.material
        if gate.isValid()
        {
            constants.drawIndex = 0
            constants.drawSlots = gate.entry
            commands.setPushConstants(constants)
            commands.drawIndexedIndirect(gate.buffer, gate.offset + bucket.index * DrawGate.ArgumentBytes, 1)
            continue
        }

        constants.drawIndex = draws.position + bucket.offset
        commands.setPushConstants(constants)
        commands.drawIndexedIndirect(draws.buffer, cast(u64, draws.arguments + bucket.index * cast(u32, GpuCulling.ArgumentWords)) * #sizeof(u32), 1)
    }
}
