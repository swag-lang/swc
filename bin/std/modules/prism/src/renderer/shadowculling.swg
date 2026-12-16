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
struct ShadowCulling
{
    active:     bool             // Whether the shadow views of the current frame cull on the GPU.
    primitives: Array!{bool}     // Whether the GPU draws each primitive in the shadow views.
    meshes:     Array!{bool}     // Whether it draws every primitive of each mesh.
    revision:   u64              // Revision of the camera's culling the two lists above follow, zero for none.
    cpuSlots:   CpuCullSlots     // The slots whose casters the CPU culls.
    ordered:    Array!{u32}      // The same, in slot order.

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
    // slots the CPU culls up to date with `world`. Returns what the CPU culls.
    mtd select(renderer: *const Renderer, world: *const RenderWorld, active: bool)->ShadowCasterSlots
    {
        .active = active
        if not active
        {
            return {}
        }

        if .revision != renderer.cullRevision
        {
            .refreshEligibility(renderer)
        }

        let filter = CullFilter{true, .primitives.toSlice(), .meshes.toSlice(), .revision}
        .cpuSlots.refresh(world, filter)
        .ordered.clear()
        .ordered.add(.cpuSlots.slots.toSlice())
        .ordered.sort()
        return {true, .ordered.toSlice(), .primitives.toSlice()}
    }

    // Decides which primitives the GPU draws in the shadow views: those of the camera's culling
    // whose material does not filter light.
    private mtd refreshEligibility(renderer: *const Renderer)
    {
        .primitives.clear()
        .meshes.clear()
        for eligible, primitive in renderer.cullPrimitives
        {
            let material = renderer.primitives[primitive].material
            .primitives.add(eligible and not renderer.materials[material].filtersLight)
        }

        for mesh in renderer.meshFirst.count - 1
        {
            var every = true
            for primitive in renderer.meshFirst[mesh] until renderer.meshFirst[mesh + 1] where not .primitives[primitive]
            {
                every = false
                break
            }

            .meshes.add(every)
        }

        .revision = renderer.cullRevision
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
        .revision = 0
        .cpuSlots = {}
    }
}

// The culling of the shadow casters on the GPU ([[ShadowCulling]]).
impl Renderer
{
    // Sorts the primitives the GPU draws in the shadow views into the buckets of the frame of
    // frame slot `slot`, and writes the arguments, positions, buckets and planes the culling pass
    // reads into the culling input of the slot, for the first `views` shadow views that are drawn
    // again. Leaves no bucket when the frame's shadow views do not cull on the GPU. The draw table
    // of the frame must be uploaded.
    mtd prepareShadowCulledDraws(world: *const RenderWorld, slot: u32, views: u64) fail
    {
        let culling = ref .viewState.shadowCulling
        culling.buckets.clear()
        culling.ordinals.clear()
        let table = .drawTable()
        if not culling.active or
           not views or
           not world.slotCount() or
           table.cullRecords.count != world.slotCount()
        {
            return
        }

        var viewCount = 0_u32
        for index in views
        {
            culling.ordinals.add(.shadows.views[index].retained ? ShadowCulling.NoView : viewCount)
            if not .shadows.views[index].retained
            {
                viewCount += 1
            }
        }

        if not viewCount
        {
            return
        }

        // A bucket holds an entry for every undeformed slot that places its mesh, mirrored or not.
        func countOf(counts: [..] const u32, index: u64)->u64 => index < counts.count ? counts[index] : 0

        let cache   = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        var entries = 0_u64
        for mesh in .meshFirst.count - 1
        {
            let counts   = table.meshCounts.toSlice()
            let capacity = countOf(counts, cast(u64, mesh) * 2) + countOf(counts, cast(u64, mesh) * 2 + 1)
            if not capacity
            {
                continue
            }

            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where culling.primitives[primitive]
            {
                let pipeline = try .pipelineFor(ref .primitives[primitive], .Shadow, false, false)
                if try .materialPipelineReady(pipeline, cache)
                {
                    culling.buckets.add(ShadowCullBucket{primitive, pipeline, cast(u32, entries), cast(u32, culling.buckets.count)})
                    entries += capacity
                }
            }
        }

        if culling.buckets.isEmpty()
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
        let words   = try GpuCullBuffer.reserve(.device, ref culling.buffers, slot, inputs, lists + viewCount * entries)
        culling.current = slot
        culling.entries = cast(u32, entries)
        culling.lists   = cast(u32, lists)
        for index in map until frustum
        {
            words[index] = GpuCulling.NoBucket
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
            .groups    = cast(u32, (world.slotCount() + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)
            .constants = InstanceCullConstants{drawTable: table.buffer.descriptor.index,
                                               cullTable: table.cullBuffer.descriptor.index,
                                               boxes: table.primitiveBoxes.descriptor.index,
                                               meshes: table.meshPrimitives.descriptor.index,
                                               input: buffer.inputDescriptor.index,
                                               output: buffer.outputDescriptor.index,
                                               slotCount: cast(u32, world.slotCount()),
                                               bucketCount: cast(u32, buckets),
                                               frustum: cast(u32, frustum),
                                               phase: InstanceCullConstants.ShadowViews,
                                               viewCount: viewCount}
        }
    }

    // Declares the culling pass of the shadow views of the frame in `graph`, before the shadow
    // passes that draw its buckets, and returns its culled buffer, which those passes read;
    // nothing without a bucket.
    mtd declareShadowCulling(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
    {
        let culling = ref .viewState.shadowCulling
        if culling.buckets.isEmpty()
        {
            return {}
        }

        let buffer = ref culling.buffers[culling.current]
        culling.pass.input  = graph.importBuffer("shadow culling input", buffer.input)
        culling.pass.output = graph.importBuffer("culled shadow casters", buffer.output)
        let pass = graph.addPass("shadow culling", .Compute)
        graph.read(pass, culling.pass.input)
        graph.write(pass, culling.pass.output)
        recorders.add(ref culling.pass)
        return culling.pass.output
    }
}

// Records the indirect draws of the buckets `buckets` of the GPU cluster cut of the frame, whose
// cut buffer `cut` names, the clusters of the casters of one shadow view, with their shadow
// pipelines: each cluster is one draw from the bucket's chunk of the page pool, whose first
// instance is its place in the bucket's slots, after which the bucket holds the distance each
// caster moves away from the light ([[ShadowClusterBucket]]), read when the renderer moves casters.
// A bucket with a mesh pipeline draws through the task and mesh stages instead, one task
// workgroup per 32 of its draws, as [[recordCutClusters]] draws the camera's.
func recordShadowClusterDraws(renderer: *const Renderer, cut: CulledDraws, buckets: [..] const ShadowClusterBucket, commands: *CommandList, frameRecord: u32)
{
    let pipelines = renderer.activeView.isValid() ? ref renderer.viewState.shadowPipelines : ref renderer.pipelines
    var pipeline  = Swag.U32.Max
    var constants = renderer.recordedDraws.constants
    constants.frameRecord  = frameRecord
    constants.drawSlots    = cut.entry
    constants.levelFade    = 0
    constants.casterOffset = 0
    for bucket in buckets
    {
        let gpu = ref renderer.primitives[bucket.primitive]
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
            commands.setPushConstants(push)
            let record = cast(u64, bucket.meshRecord) * #sizeof(u32)
            if renderer.device.features().indirectCount
            {
                commands.drawMeshTasksIndirectCount(cut.buffer, record, cut.buffer, cast(u64, bucket.count) * #sizeof(u32), 1)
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

        let pages = ref renderer.clusterPages.chunks[bucket.chunk]
        commands.setVertexBuffer(0, pages.vertices, cast(u32, #sizeof(Vertex)))
        if pages.extras.isValid()
        {
            commands.setVertexBuffer(1, pages.extras, gpu.extraStride)
        }

        commands.setIndexBuffer(pages.indices, .U32)
        constants.drawIndex     = bucket.position
        constants.materialIndex = gpu.material
        commands.setPushConstants(constants)
        commands.drawIndexedIndirectCount(cut.buffer, cast(u64, bucket.arguments) * #sizeof(u32), cut.buffer, cast(u64, bucket.count) * #sizeof(u32), bucket.capacity)
    }
}

// Records the indirect draws of the buckets `buckets` of `draws`, the casters of one shadow view
// culled on the GPU, with their shadow pipelines.
func recordShadowCulledDraws(renderer: *const Renderer, draws: ShadowCulledDraws, buckets: [..] const ShadowCullBucket, commands: *CommandList, frameRecord: u32)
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
        constants.drawIndex     = draws.position + bucket.offset
        constants.materialIndex = gpu.material
        commands.setPushConstants(constants)
        commands.drawIndexedIndirect(draws.buffer, cast(u64, draws.arguments + bucket.index * cast(u32, GpuCulling.ArgumentWords)) * #sizeof(u32), 1)
    }
}
