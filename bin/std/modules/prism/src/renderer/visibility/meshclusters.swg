#global internal

using Core, Core.Math

// One cluster drawn through the mesh stages, as `renderer/shaders/meshclusters.glsl` reads it, at the
// position of its draw in the frame's opaque draws.
struct MeshClusterRecord
{
    instance:      u32     // Draw record of its instance.
    vertices:      u32     // Buffer table entry of the first vertex stream of its page.
    indices:       u32     // Buffer table entry of the indices of its page.
    extras:        u32     // Buffer table entry of the second vertex stream, zero for none.
    firstIndex:    u32
    triangleCount: u32
    extraFloats:   u32     // Floats per vertex of the second stream.
    unused:        u32
    center:        Vector4     // Center of its box in the primitive's space.
    extent:        Vector4     // Half edges of the box, negative when it has none: never culled.
}

#assert(#sizeof(MeshClusterRecord) == 4 * #sizeof(Vector4))

// The push constants of a run of clusters drawn through the mesh stages: the forward constants,
// then the table of the frame's clusters, the record of the first cluster of the run and its
// length.
struct MeshForwardConstants
{
    forward:  ForwardConstants
    clusters: [4] u32
    cut:      [4] u32     // For the draws of a bucket of the GPU cut: see [[recordCutClusters]]; zero otherwise.
}

#assert(#sizeof(MeshForwardConstants) <= 128)

// Draws the clusters of the cut through task and mesh stages instead of indexed draws
// (std.prism.012), behind [[Prism.RenderSettings.meshShaders]].
//
// The depth prepass and the opaque forward pass draw a run of consecutive cluster draws with the
// same pipelines and material as one `drawMeshTasks`: one task invocation per cluster tests its
// box against the frustum and launches a mesh workgroup per meshlet of at most
// [[MeshClusterTable.MeshletTriangles]] triangles, which fetches the cluster's vertices and
// indices from the storage entries of its page and shades them as the forward vertex stage does.
// The clusters come from the CPU cut, one record per position of the frame's opaque draws, in an
// upload table per frame slot. When the GPU cuts the camera's clusters ([[GpuClusterCut]]), each
// bucket of the cut is one indirect mesh task draw instead, whose task stage reads the cut's draws
// ([[recordCutClusters]]).
struct MeshClusterTable
{
    buffers: Array!{MeshClusterBuffer}
    entry:   u32     // Buffer table entry of the current frame's records, zero when the frame has none.
}

// The records of one frame slot, and the storage entries of the page buffers they name, made
// for that frame and released when the slot comes back.
struct MeshClusterBuffer
{
    buffer:      BufferHandle
    descriptor:  Descriptor
    records:     [..] MeshClusterRecord = []
    capacity:    u64
    pages:       Array!{BufferHandle}     // Buffers of the pages the frame draws.
    descriptors: Array!{Descriptor}       // Their storage entries, in the same order.
}

impl MeshClusterTable
{
    // Clusters one task workgroup tests, triangles of one meshlet, and meshlets of one cluster, as
    // the shaders fix them. A draw takes the mesh stages when it has at most
    // `MeshletTriangles * ClusterMeshlets` triangles.
    const TaskClusters     = 32_u32
    const MeshletTriangles = 64_u32
    const ClusterMeshlets  = 3_u32
    const MaxIndices       = MeshletTriangles * ClusterMeshlets * 3

    // Returns `count` writable records of the table of frame slot `slot`, whose work is complete,
    // after releasing the storage entries that slot's last frame made.
    mtd begin(device: IDevice, slot: u32, count: u64)->[..] MeshClusterRecord fail
    {
        .entry = 0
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

        if table.capacity < count
        {
            table.release(device)
            let capacity = Math.max(count + count / 2, 256)
            table.buffer     = try device.createBuffer(BufferDesc{size: capacity * #sizeof(MeshClusterRecord), usage: .Storage, memory: .Upload}, [])
            table.descriptor = try device.createBufferDescriptor(table.buffer, 0, 0)
            var bytes = try device.mapBuffer(table.buffer)
            table.records  = Swag.makeSlice(cast([*] MeshClusterRecord, bytes.buffer), capacity)
            table.capacity = capacity
        }

        .entry = table.descriptor.index
        return table.records[0 until count]
    }

    // Returns the storage entry of `buffer` for the frame of slot `slot`, made on first use.
    mtd pageEntry(device: IDevice, slot: u32, buffer: BufferHandle)->u32 fail
    {
        if not buffer.isValid()
        {
            return 0
        }

        let table = ref .buffers[slot]
        for page, index in table.pages where page.id == buffer.id
        {
            return table.descriptors[index].index
        }

        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        table.pages.add(buffer)
        table.descriptors.add(descriptor)
        return descriptor.index
    }

    // Makes the first `count` records of the table of frame slot `slot` visible to the GPU.
    mtd flush(device: IDevice, slot: u32, count: u64) fail
    {
        if count
        {
            try device.flushBuffer(.buffers[slot].buffer, 0, count * #sizeof(MeshClusterRecord))
        }
    }

    mtd release(device: IDevice)
    {
        for ref table in .buffers
        {
            table.releaseEntries(device)
            table.release(device)
        }

        .buffers.clear()
        .entry = 0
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
    }
}

impl Renderer
{
    // Reports whether the opaque cluster draws of a frame of `settings` take the mesh stages: on a
    // device with mesh shaders, in a frame whose depth prepass and opaque pass are the only passes
    // that draw them, since both must place every vertex alike. The G-buffer and visibility passes
    // draw through the vertex stage.
    mtd const meshClustersFor(settings: *const RenderSettings, screenSpace: bool)->bool
    {
        return settings.meshShaders and
               .device.features().meshShaders and
               .device.features().storageBuffers and
               not screenSpace and
               not .visibilityBufferFor(settings)
    }

    // Returns the index in `meshPipelines` of the mesh permutation of pipeline `index` of
    // `pipelines`, compiling it on first use.
    mtd meshPipelineFor(index: u32)->u32 fail => try .meshPipelineOfKey(.pipelines.key(index))

    // Returns the index in `meshPipelines` of the mesh permutation of the pipeline of `key`,
    // compiling it on first use.
    mtd meshPipelineOfKey(key: ShaderKey)->u32 fail
    {
        let found = .meshPipelines.find(key)
        return found != PipelineCache.Missing ? found : .meshPipelines.add(key, try .compile(key, mesh: true))
    }

    // Reports whether the casters of the shadow views that the GPU cuts take the mesh stages: on a
    // device with mesh shaders, with [[Prism.RenderSettings.meshShaders]]. Each caster of the cut
    // draws through them in every frame where it does, so its depth never mixes the two stages.
    mtd const meshShadowClustersFor(settings: *const RenderSettings)->bool
    {
        return settings.meshShaders and
               .device.features().meshShaders and
               .device.features().storageBuffers
    }

    // Writes the record of every cluster draw of the frame's opaque draws into the table of frame
    // slot `slot`, at the position of its draw.
    mtd writeMeshClusters(slot: u32) fail
    {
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
                                 vertices: try .meshClusters.pageEntry(.device, slot, level.vertices),
                                 indices: try .meshClusters.pageEntry(.device, slot, level.indices),
                                 extras: try .meshClusters.pageEntry(.device, slot, level.extras),
                                 firstIndex: level.firstIndex,
                                 triangleCount: level.indexCount / 3,
                                 extraFloats: gpu.extraStride / cast(u32, #sizeof(f32)),
                                 center: {box.center.x, box.center.y, box.center.z, 0},
                                 extent: {box.extent.x, box.extent.y, box.extent.z, 0}}
        }

        try .meshClusters.flush(.device, slot, records.count)
    }
}

// Draws the run of cluster draws from `keys[first]` on that take the same mesh pipeline in `pass`
// and the same material as one `drawMeshTasks`, and returns how many draws it took.
//
// `position` is the position of `keys[first]` in the frame's opaque draws, where the run's first
// record lies in the frame's cluster table.
func recordMeshClusters(renderer: *const Renderer, keys: [..] const u64, first: u64, pass: ShadingPass, constants: ForwardConstants, position: u32, commands: *CommandList)->u64
{
    let draws = ref renderer.recordedDraws
    func materialOf(renderer: *const Renderer, key: u64)->u32 => renderer.primitives[renderer.recordedDraws.items[key & Renderer.DrawIndexMask].primitive].material
    func pipelineOf(draws: *const FrameDraws, key: u64, pass: ShadingPass)->u32 => meshPipelineOf(draws.pipelines[key & Renderer.DrawIndexMask], pass)

    let material = materialOf(renderer, keys[first])
    let pipeline = pipelineOf(draws, keys[first], pass)
    var next     = first + 1
    while next < keys.count and pipelineOf(draws, keys[next], pass) == pipeline and materialOf(renderer, keys[next]) == material
    {
        next += 1
    }

    let count = cast(u32, next - first)
    var push  = MeshForwardConstants{forward: constants}
    push.forward.materialIndex = material
    push.forward.drawIndex     = 0
    push.forward.drawSlots     = 0
    push.forward.levelFade     = 0
    push.forward.casterOffset  = 0
    push.clusters              = [draws.meshClusters, position, count, 0]
    commands.setPushConstants(push)
    commands.drawMeshTasks((count + MeshClusterTable.TaskClusters - 1) / MeshClusterTable.TaskClusters)
    return next - first
}

// Draws the clusters the GPU cut appended to `bucket` through the bound mesh pipeline: one task
// workgroup per 32 of them, from the mesh task arguments the cut wrote for the bucket
// (`shaders/clustercut.comp`), skipped when the bucket drew nothing on a device with indirect
// counts.
//
// The task stage reads the count of the bucket's draws, then the triangles and first index of each
// from its indexed arguments and its instance from its slots; the mesh stage fetches its
// triangles from the storage entries of the bucket's chunk of the page pool. The cut has already
// tested each cluster against the frustum. With `second`, it draws the second list of the bucket,
// which the second phase of occlusion fills.
func recordCutClusters(renderer: *const Renderer, bucket: CullBucket, constants: ForwardConstants, commands: *CommandList, second = false)
{
    let draws = ref renderer.recordedDraws
    let gpu   = ref renderer.primitives[bucket.primitive]
    var push  = MeshForwardConstants{forward: constants}
    push.forward.materialIndex = gpu.material
    let count = second ? bucket.secondCount : bucket.count
    push.forward.drawIndex     = second ? bucket.secondPosition : bucket.position
    push.forward.drawSlots     = 0
    push.clusters              = [draws.culled.entry, second ? bucket.secondArguments : bucket.arguments, bucket.capacity, count]
    push.cut                   = [bucket.meshBuffers[0], bucket.meshBuffers[1], bucket.meshBuffers[2], gpu.extraStride / cast(u32, #sizeof(f32))]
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
    case .Depth:  return state.meshDepth
    case .Opaque: return state.meshShading
    default:      return PipelineCache.Missing
    }
}
