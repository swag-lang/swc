#global internal

using Core, Core.Math

// The depth pyramid of the frame's first phase of occlusion ([[GpuCulling]]), which the task stage
// of the opaque forward pass tests the clusters of the CPU cut against. It carries the texture
// table entry, the first mip's dimensions, the mip count and the dimensions of the source depth.
// Each dimension occupies 16 bits.
//
// The pyramid holds, over each square of pixels, the farthest depth of what the first phase drew,
// every CPU draw included. The forward pass tests depth for equality against a depth that is at
// least as near, so a cluster whose box lies wholly behind the pyramid would draw no pixel.
struct MeshOcclusion
{
    texture:     u32
    pyramidSize: u32
    levels:      u32
    depthSize:   u32
}

// Draws the clusters of the cut through task and mesh stages instead of indexed draws
// (std.prism.012), behind [[Prism.RenderSettings.meshShaders]].
//
// Every pass of the camera that draws the opaque clusters (the depth prepass, the visibility
// pass, the G-buffer pass and the opaque forward pass) draws a run of consecutive cluster draws
// with the same pipelines and material as one `drawMeshTasks`: one task invocation per cluster
// tests its box against the frustum, its normal cone against the eye in the passes that cull back
// faces, and, in the opaque forward pass of a frame that occludes, its box against the depth
// pyramid ([[MeshOcclusion]]); it launches a mesh workgroup per meshlet of at most
// [[MeshClusterTable.MeshletTriangles]] triangles, which fetches the cluster's vertices and
// indices from the storage entries of its page and shades them as the forward vertex stage does.
// The visibility pass writes from the mesh stage the draw and the triangle the indexed draws
// would store, and the G-buffer pass the motion of each vertex.
// The clusters come from the CPU cut, one record per position of the frame's opaque draws, in an
// upload table per frame slot. When the GPU cuts the camera's clusters ([[GpuClusterCut]]), each
// bucket of the cut is one indirect mesh task draw instead, whose task stage reads the cut's draws
// ([[recordCutClusters]]).
//
// The task stage counts the clusters of these runs it tests in [[MeshClusterCounts]], which
// accumulate from the creation of the table.
struct MeshClusterTable
{
    buffers:  Array!{MeshClusterBuffer}
    entry:    u32     // Buffer table entry of the current frame's records, zero when the frame has none.
    counters: BufferHandle     // The counts, made with the first records, in device memory.
    counted:  Descriptor
}

// The clusters of the CPU cut the task stage tested, by outcome, in every pass that drew them
// through the mesh stages, as the words of [[MeshClusterTable.counters]] add them up.
struct MeshClusterCounts
{
    launched:  u32     // Drawn: their meshlets were launched.
    outside:   u32     // Outside the frustum.
    backFaces: u32     // Facing away from the camera, by their normal cone.
    occluded:  u32     // Behind the depth pyramid.
}

// The records of one frame slot, and the storage entries of the page buffers they name, made
// for that frame and released when the slot comes back.
struct MeshClusterBuffer
{
    buffer:      BufferHandle
    descriptor:  Descriptor
    records:     [..] Shading.MeshCluster = []
    capacity:    u64
    pages:       Array!{BufferHandle}     // Buffers of the pages the frame draws.
    descriptors: Array!{Descriptor}       // Their storage entries, in the same order.
    pageIndices: HashTable!{u64, u32}      // Page identity to position, once the list is large.
}

impl MeshClusterTable
{
    // Clusters one task workgroup tests, triangles of one meshlet, and meshlets of one cluster, as
    // the shaders fix them. A draw takes the mesh stages when it has at most
    // `MeshletTriangles * ClusterMeshlets` triangles.
    const TaskClusters     = Shading.TaskClusters
    const MeshletTriangles = Shading.MeshletTriangles
    const ClusterMeshlets  = Shading.ClusterMeshlets
    const MaxIndices       = MeshletTriangles * ClusterMeshlets * 3

    // Small lists are cheaper to scan than to index.
    const MinIndexedPages = 32_u64

    // Returns `count` writable records of the table of frame slot `slot`, whose work is complete,
    // after releasing the storage entries that slot's last frame made.
    mtd begin(device: IDevice, slot: u32, count: u64)->[..] Shading.MeshCluster fail
        where ends .buffers
    {
        .entry = 0
        if not count and slot >= .buffers.count
        {
            return []
        }

        if .buffers.count <= slot
        {
            .buffers.resize(slot + 1)
        }

        let table = ref .buffers[slot]
        table.releaseEntries(device)
        if not count
        {
            return []
        }

        if not .counters.isValid()
        {
            let zero: [4] u32 = [0, 0, 0, 0]
            .counters = try device.createBuffer(BufferDesc{size: #sizeof(MeshClusterCounts), usage: .Storage}, Swag.makeSlice(cast([*] const u8, ref zero[0]), #sizeof(MeshClusterCounts)))
            .counted  = try device.createBufferDescriptor(.counters, 0, 0)
        }

        if table.capacity < count
        {
            table.release(device)
            let capacity = Math.max(count + count / 2, 256)
            table.buffer     = try device.createBuffer(BufferDesc{size: capacity * #sizeof(Shading.MeshCluster), usage: .Storage, memory: .Upload}, [])
            table.descriptor = try device.createBufferDescriptor(table.buffer, 0, 0)
            var bytes = try device.mapBuffer(table.buffer)
            table.records  = Swag.makeSlice(cast([*] Shading.MeshCluster, bytes.buffer), capacity)
            table.capacity = capacity
        }

        .entry = table.descriptor.index
        return table.records[0 until count]
    }

    // Returns the storage entry of `buffer` for the frame of slot `slot`, made on first use.
    #[Swag.Inline]
    mtd pageEntry(device: IDevice, slot: u32, buffer: BufferHandle)->u32 fail
    {
        if not buffer.isValid()
        {
            return 0
        }

        let table = ref .buffers[slot]
        if table.pages.count >= MinIndexedPages
        {
            if let found = table.pageIndices.tryFind(buffer.id)
            {
                return table.descriptors[found.value].index
            }
        }
        else
        {
            for page, index in table.pages where page.id == buffer.id
            {
                return table.descriptors[index].index
            }
        }

        return try addPageEntry(device, table, buffer)
    }

    // Creates the descriptor once, and indexes the pages when their list grows.
    #[Swag.NoInline]
    private func addPageEntry(device: IDevice, table: *MeshClusterBuffer, buffer: BufferHandle)->u32 fail
    {
        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        let position = cast(u32, table.pages.count)
        table.pages.add(buffer)
        table.descriptors.add(descriptor)
        if table.pages.count == MinIndexedPages
        {
            table.pageIndices.reserve(table.pages.count * 2)
            for page, index in table.pages
            {
                table.pageIndices[page.id] = cast(u32, index)
            }
        }
        else if table.pages.count > MinIndexedPages
        {
            table.pageIndices[buffer.id] = position
        }

        return descriptor.index
    }

    // Makes the first `count` records of the table of frame slot `slot` visible to the GPU.
    mtd flush(device: IDevice, slot: u32, count: u64) fail
    {
        if count
        {
            try device.flushBuffer(.buffers[slot].buffer, 0, count * #sizeof(Shading.MeshCluster))
        }
    }

    // Retires the per-frame uploads without losing the cumulative GPU counters.
    mtd releaseRecords(device: IDevice)
        where ends .buffers
    {
        for ref table in .buffers
        {
            table.releaseEntries(device)
            table.release(device)
        }

        .buffers.free()
        .entry = 0
    }

    mtd release(device: IDevice)
        where ends .buffers
    {
        .releaseRecords(device)
        if .counters.isValid()
        {
            device.destroyDescriptor(.counted)
            device.destroyBuffer(.counters)
        }

        .counters = {}
        .counted  = {}
    }
}

impl MeshClusterBuffer
{
    // Releases the records' buffer.
    mtd release(device: IDevice)
    {
        if .buffer.isValid()
        {
            device.destroyDescriptor(.descriptor)
            device.destroyBuffer(.buffer)
        }

        .buffer   = {}
        .records  = []
        .capacity = 0
    }

    // Releases the storage entries of the pages the slot's last frame drew.
    mtd releaseEntries(device: IDevice)
    {
        for descriptor in .descriptors
        {
            device.destroyDescriptor(descriptor)
        }

        .pages.clear()
        .descriptors.clear()
        .pageIndices.clear()
    }
}

impl Renderer
{
    // Reports whether the opaque cluster draws of a frame of `settings` take the mesh stages: on a
    // device with mesh shaders. Every pass of the camera that draws a cluster then draws it through
    // them, since they must all place each vertex alike.
    mtd const meshClustersFor(settings: *const RenderSettings)->bool
    {
        let features = .device.features()
        return settings.meshShaders and
               features.meshShaders and
               features.maxMeshTaskGroups != 0 and
               features.storageBuffers
    }

    // Returns the index in `meshPipelines` of the mesh permutation of pipeline `index` of
    // `pipelines`, compiling it on first use.
    mtd meshPipelineFor(index: u32)->u32 fail => try .meshPipelineOfKey(.pipelines.key(index))

    // A view whose device bakes shadow bias needs its own mesh shadow pipelines.
    mtd const usesViewShadowMeshPipelines()->bool => .activeView.isValid() and not .device.features().dynamicDepthBias

    // Returns the index of the mesh permutation of the pipeline of `key`, compiling it on first use.
    mtd meshPipelineOfKey(key: ShaderKey)->u32 fail
    {
        let cache = key.pass() == .Shadow and .usesViewShadowMeshPipelines() ? ref .viewState.shadowMeshPipelines : ref .meshPipelines
        var index = cache.find(key)
        if index == PipelineCache.Missing
        {
            let mirrored = key.has(ShaderKey.MirroredBit) and .device.features().dynamicFrontFace
            let normal   = mirrored ? ShaderKey{key.bits & ~ShaderKey.MirroredBit, key.drawPages, key.virtualBaseColor, key.materialShader, key.storedSurface, key.relief, key.wind} : key
            let found    = mirrored ? cache.find(normal) : PipelineCache.Missing
            let original = found != PipelineCache.Missing ? found : cache.add(normal, try .compile(normal, mesh: true))
            index = mirrored ? cache.mirroredIndex(original) : original
        }

        return try .materialPipelineReady(index, cache, optional: true) ? index : PipelineCache.Missing
    }

    // A draw must use the same vertex path for its depth, coverage and
    // shading. Keep indexed draws until all required mesh stages are ready.
    mtd cameraMeshPipelines(depth, shading, gbuffer, visibility: u32)->struct {depth, shading, gbuffer, visibility: u32} fail
    {
        let missing = PipelineCache.Missing
        let d       = try .meshPipelineFor(depth)
        let s       = try .meshPipelineFor(shading)
        let g       = gbuffer != missing ? try .meshPipelineFor(gbuffer) : missing
        let v       = visibility != missing ? try .meshPipelineFor(visibility) : missing
        if d == missing or
           s == missing or
           (gbuffer != missing and g == missing) or
           (visibility != missing and v == missing)
        {
            return {missing, missing, missing, missing}
        }

        return {d, s, g, v}
    }

    // Reports whether the casters of the shadow views that the GPU cuts take the mesh stages: on a
    // device with mesh shaders, with [[Prism.RenderSettings.meshShaders]] or
    // [[Prism.RenderSettings.shadowMeshShaders]]. Each caster of the cut
    // draws through them in every frame where it does, so its depth never mixes the two stages.
    mtd const meshShadowClustersFor(settings: *const RenderSettings)->bool
    {
        let features = .device.features()
        return (settings.meshShaders or settings.shadowMeshShaders) and
               features.meshShaders and
               features.maxMeshTaskGroups != 0 and
               features.storageBuffers
    }

    // Writes the record of every cluster draw of the frame's opaque draws into the table of frame
    // slot `slot`, at the position of its draw.
    mtd writeMeshClusters(slot: u32) fail
    {
        .meshRuns = 0
        let records = try .meshClusters.begin(.device, slot, .meshFrame ? .drawKeys.count : 0)
        if records.count == 0
        {
            return
        }

        for key, position in .drawKeys
        {
            let index = key & DrawIndexMask
            let state = .drawPipelines[index]
            if state.meshDepth == PipelineCache.Missing
            {
                continue
            }

            let level = ref .meshLevels[state.level]
            let gpu   = ref .primitives[.drawItems[index].primitive]
            let box   = level.drawBounds
            records[position] = {instance: .drawItems[index].instance,
                                 vertices: level.packed ? level.storage : try .meshClusters.pageEntry(.device, slot, level.vertices),
                                 indices: level.packed ? 0 : try .meshClusters.pageEntry(.device, slot, level.indices),
                                 extras: try .meshClusters.pageEntry(.device, slot, level.extras),
                                 firstIndex: level.packed ? level.page : level.firstIndex,
                                 triangles: level.indexCount / 3,
                                 extraFloats: gpu.extraStride / cast(u32, #sizeof(f32)),
                                 center: [box.center.x, box.center.y, box.center.z, 0],
                                 extent: [box.extent.x, box.extent.y, box.extent.z, 0],
                                 cone: vectorOf(level.cone)}
            .meshRuns += 1
        }

        try .meshClusters.flush(.device, slot, records.count)
    }
}

// Largest bucket that fits in one indirect task draw.
func meshTaskCapacity(device: IDevice)->u64
{
    return cast(u64, device.features().maxMeshTaskGroups) * MeshClusterTable.TaskClusters
}

// Draws a run of cluster draws from `keys[first]` on that take the same mesh pipeline in `pass`
// and the same material as one `drawMeshTasks`, and returns how many draws it took.
//
// `position` is the position of `keys[first]` in the frame's opaque draws, where the run's first
// record lies in the frame's cluster table. `occlusion` is the pyramid the task stage of the
// opaque pass tests the clusters against, zero for none.
func recordMeshClusters(renderer: *const Renderer, keys: [..] const u64, first: u64, pass: ShadingPass, constants: Shading.ForwardPush, position: u32, commands: *CommandList, occlusion: MeshOcclusion)->u64
    where ends commands.commands
{
    let draws = ref renderer.recordedDraws
    func materialOf(renderer: *const Renderer, key: u64)->u32 => renderer.primitives[renderer.recordedDraws.items[key & Renderer.DrawIndexMask].primitive].material
    func pipelineOf(draws: *const FrameDraws, key: u64, pass: ShadingPass)->u32 => meshPipelineOf(draws.pipelines[key & Renderer.DrawIndexMask], pass)

    let material = materialOf(renderer, keys[first])
    let pipeline = pipelineOf(draws, keys[first], pass)
    let end      = Math.min(keys.count, first + meshTaskCapacity(renderer.device))
    var next     = first + 1
    while next < end and
          pipelineOf(draws, keys[next], pass) == pipeline and
          materialOf(renderer, keys[next]) == material
    {
        next += 1
    }

    let count = cast(u32, next - first)
    var push  = Shading.MeshletPush{forward: constants}
    push.forward.material     = material
    push.forward.draw         = 0
    push.forward.drawSlots    = 0
    push.forward.levelFade    = 0
    push.forward.casterOffset = 0
    push.clusters             = [draws.meshClusters, position, count, renderer.meshClusters.counted.index]
    push.occlusion            = [occlusion.texture, occlusion.pyramidSize, occlusion.levels, occlusion.depthSize]
    commands.setPushConstants(push)
    commands.drawMeshTasks(1 + (count - 1) / MeshClusterTable.TaskClusters)
    return next - first
}

// Draws the clusters the GPU cut appended to `bucket` through the bound mesh pipeline: one task
// workgroup per 32 of them, from the mesh task arguments the cut wrote for the bucket
// (`shaders/clustercut.swg`), skipped when the bucket drew nothing on a device with indirect
// counts.
//
// The task stage reads the count of the bucket's draws, then the triangles and first index of each
// from its indexed arguments and its instance from its slots; the mesh stage fetches its
// triangles from the storage entries of the bucket's chunk of the page pool. The cut has already
// tested each cluster against the frustum. With `second`, it draws the second list of the bucket,
// which the second phase of occlusion fills. The visibility pass names each cluster by the
// identifier of the bucket's first draw, `constants.visibilityDraw`, plus its place in the first
// list.
func recordCutClusters(renderer: *const Renderer, bucket: CullBucket, constants: Shading.ForwardPush, commands: *CommandList, second = false)
    where ends commands.commands
{
    let draws = ref renderer.recordedDraws
    let gpu   = ref renderer.primitives[bucket.primitive]
    var push  = Shading.MeshletPush{forward: constants}
    push.forward.material = gpu.material
    let count = second ? bucket.secondCount : bucket.count
    push.forward.draw      = second ? bucket.secondPosition : bucket.position
    push.forward.drawSlots = 0
    push.clusters          = [draws.culled.entry, second ? bucket.secondArguments : bucket.arguments, bucket.capacity, count]
    push.cut               = [bucket.meshBuffers[0], bucket.meshBuffers[1], bucket.meshBuffers[2], gpu.extraStride / cast(u32, #sizeof(f32))]
    commands.setPushConstants(push)
    let record = cast(u64, second ? bucket.secondMeshRecord : bucket.meshRecord) * #sizeof(u32)
    if renderer.device.features().indirectCount
    {
        commands.drawMeshTasksIndirectCount(draws.culled.buffer, record, draws.culled.buffer, cast(u64, count) * #sizeof(u32), 1)
    }
    else
    {
        commands.drawMeshTasksIndirect(draws.culled.buffer, record, 1)
    }
}

// Returns the mesh pipeline a draw of `state` takes in `pass`, `PipelineCache.Missing` for none.
func meshPipelineOf(state: DrawPipelines, pass: ShadingPass)->u32
{
    switch pass
    {
    case .Depth:      return state.meshDepth
    case .Opaque:     return state.meshShading
    case .GBuffer:    return state.meshGBuffer
    case .Visibility: return state.meshVisibility
    default:          return PipelineCache.Missing
    }
}
