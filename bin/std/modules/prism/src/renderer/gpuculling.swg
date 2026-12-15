#global internal

using Core, Core.Math

// What the instance culling pass reads of one instance slot, in the draw table ([[DrawTable]]):
// its world box, the mesh it places and how it is drawn, in two four-float elements.
struct CullRecord
{
    center: Vector3
    mesh:   u32 = NoMesh     // Mesh the slot places; `NoMesh` for a free slot.
    extent: Vector3          // Half the edge lengths; negative for an empty box.
    flags:  u32              // `Mirrored` and `Deformed`.
}

#assert(#sizeof(CullRecord) == 32)

impl CullRecord
{
    const Mirrored = 1_u32     // The transform mirrors the geometry: the draws take the mirrored pipelines.
    const Deformed = 2_u32     // Skinned or morphed: the slot is culled and drawn on the CPU.

    // Returns the record of slot `slot` of `world`.
    func of(world: *const RenderWorld, slot: u64)->CullRecord
    {
        let box   = world.boxes[slot]
        var flags = world.mirrored[slot] ? Mirrored : 0
        if world.isDeformed(slot)
        {
            flags |= Deformed
        }

        return {box.center, world.meshes[slot], box.extent, flags}
    }
}

// What the camera culling of a frame leaves to the instance culling pass: the primitives that
// the pass draws for an undeformed instance, and whether the frame culls on the GPU at all.
//
// The renderer decides once per upload which primitives the GPU culls: those drawn at full
// detail by the opaque passes ([[Renderer.refreshCullEligibility]]). The camera culling of a frame
// that culls on the GPU walks only the slots that place another primitive or are deformed
// ([[CpuCullSlots]]), and keeps only those draws.
struct CullFilter
{
    active:     bool                     // Whether the frame culls the eligible instances on the GPU.
    primitives: [..] const bool = []     // Whether the GPU draws each primitive of an undeformed instance.
    meshes:     [..] const bool = []     // Whether it draws every primitive of each mesh.
    revision:   u64                      // Changes when the two lists do.
    clusters:   bool                     // Whether the frame cuts the camera's cluster hierarchies on the GPU ([[GpuClusterCut]]).
}

// The instance slots whose draws the camera culls on the CPU while the GPU culls the others:
// those of a deformed instance, or of a mesh with a primitive the GPU does not draw.
//
// The set follows the world's change log, so that a frame walks the slots it holds and the
// slots that changed, never every slot. Its order is that of insertion, not of the slots.
struct CpuCullSlots
{
    slots:    Array!{u32}      // The slots of the set.
    position: Array!{u32}      // Position of each slot in `slots`, or `None`.
    cursor:   ChangeCursor     // Change log of the world, read up to here.
    changes:  Array!{u32}
    revision: u64     // Revision of the filter the set was built with, zero for none.
}

impl CpuCullSlots
{
    const None = Swag.U32.Max

    // Brings the set up to date with `world` and `filter`, then appends to `items` the draws of
    // its slots that `planes` may see and that the GPU does not draw.
    mtd cull(world: *const RenderWorld, filter: CullFilter, planes: CullPlanes, items: *Array!{DrawItem})
    {
        let count = world.slotCount()
        .changes.clear()
        if .revision != filter.revision or not world.changedSlots(.cursor, ref .changes)
        {
            .slots.clear()
            .position.clear()
            .position.resize(count)
            for ref position in .position
            {
                deref position = None
            }

            for slot in count
            {
                .place(world, filter, cast(u32, slot))
            }
        }
        else
        {
            for slot in .changes
            {
                .place(world, filter, slot)
            }

            // Slots dropped from the end of the world were removed first, which took them out.
            .position.resize(count)
        }

        .revision = filter.revision
        .cursor   = world.changeCursor()
        world.cullSlots(planes, .slots.toSlice(), filter.primitives, items)
    }

    // Adds slot `slot` to the set when its draws are culled on the CPU, and takes it out
    // otherwise.
    private mtd place(world: *const RenderWorld, filter: CullFilter, slot: u32)
    {
        let count = world.slotCount()
        var wants = false
        if slot < count
        {
            let mesh = world.meshes[slot]
            wants = mesh != NoMesh and (world.isDeformed(slot) or mesh >= filter.meshes.count or not filter.meshes[mesh])
        }

        if slot >= .position.count
        {
            let first = .position.count
            .position.resize(slot + 1)
            for index in first until .position.count
            {
                .position[index] = None
            }
        }

        let position = .position[slot]
        if wants and position == None
        {
            .position[slot] = cast(u32, .slots.count)
            .slots.add(slot)
        }
        else if not wants and position != None
        {
            // The last slot takes the place of the removed one.
            let last = .slots.back()
            .slots[position] = last
            .position[last]  = position
            .position[slot]  = None
            .slots.removeBack()
        }
    }
}

// One draw batch of the instances culled on the GPU: a primitive drawn with one set of
// pipelines, as one indexed indirect draw whose instance count the culling pass writes.
struct CullBucket
{
    primitive: u32
    depth:     u32     // Pipeline cache index in the depth prepass.
    shading:   u32     // In the opaque forward pass.
    gbuffer:   u32     // In the G-buffer pass, `PipelineCache.Missing` without one.
    position:  u32     // Word of the frame's culled buffer where its instances start.
    arguments: u32     // Word where its indirect arguments start.
    chunk:     u32 = ClusterPagePool.NoChunk     // For clusters the GPU cut, the chunk of the page pool they draw from.
    count:     u32     // For clusters, the word holding the count of its draws,
    capacity:  u32     // and the most draws it holds.
}

// The draws a frame culls on the GPU, as its passes record them ([[FrameDraws]]).
struct CulledDraws
{
    buckets: [..] const CullBucket = []
    buffer:  BufferHandle     // The frame's culled buffer: arguments, then the instance lists.
    entry:   u32     // Its buffer table entry.
}

// The push constants of `shaders/instancecull.comp`.
struct InstanceCullConstants
{
    planes:      [6] Vector4     // Inward planes of the view frustum: normal, then distance.
    drawTable:   u32             // Buffer table entries of the draw records,
    cullTable:   u32             // of the culling records,
    boxes:       u32             // of the local box of each primitive,
    meshes:      u32             // of the primitives of each mesh,
    input:       u32             // of the frame's culling input,
    output:      u32             // and of its culled buffer.
    slotCount:   u32             // Slots the pass culls; words the reset copies.
    bucketCount: u32
}

#assert(#sizeof(InstanceCullConstants) == 128)

// The instances of a world culled on the GPU for the opaque passes of a view (std.prism.012).
//
// With [[Prism.RenderSettings.gpuCulling]], each frame of the view sorts the primitives the GPU
// may draw into buckets, one per primitive and mirroring whose pipelines are ready, and writes
// them into the culling input of the frame slot, in upload memory: the indexed indirect
// arguments of each bucket with no instance, the word where its instances start, and the bucket
// of each primitive. A compute pass ([[InstanceCullPass]]) copies the arguments into the culled
// buffer of the slot, in device memory, then tests every slot of the draw table against the view
// frustum, as [[Prism.RenderWorld]] culling does, and appends each visible instance to the list of
// its bucket, counting it in the bucket's arguments. The depth prepass, the G-buffer pass and the
// opaque forward pass draw each bucket as one indirect draw that reads its instances from the
// list, as an instanced draw reads its draw slots ([[DrawSlotTable]]); the CPU records one draw
// a bucket, whatever the number of instances.
//
// Each bucket holds as many entries as the world has live undeformed slots that place its mesh
// with its mirroring, which the draw table counts from the change log. The order of the instances
// within a bucket is that of the GPU's atomics.
struct GpuCulling
{
    buffers: Array!{GpuCullBuffer}     // One per frame slot.
    buckets: Array!{CullBucket}        // The buckets of the current frame.
    current: u32     // Frame slot of the current frame.
    pass:    InstanceCullPass          // What the current frame dispatches.

    // The cut of cluster hierarchies on the GPU, whose buckets replace those of the instances when
    // the frame cuts (std.prism.012).
    clusters:     bool     // Whether the buckets of the current frame are those of the cut.
    cut:          GpuClusterCut
    cutPass:      ClusterCutPass
    clusterViews: Array!{ClusterCutView}     // The views the current frame cuts,
    clusterItems: Array!{ClusterCutItem}     // and the draw of each.
    gate:         HashTable!{u64, bool}      // Whether each draw cut before draws clusters rather than its classic level.
}

// The buffers of one frame slot: the culling input, in upload memory, which the CPU writes, and
// the culled buffer, in device memory, which the pass writes and the draws read as storage and as
// indirect arguments. A copy can read the culled buffer back, as the tests do.
struct GpuCullBuffer
{
    input:            BufferHandle
    inputDescriptor:  Descriptor
    data:             [..] u32 = []     // The mapped input.
    inputCapacity:    u64     // Words.
    output:           BufferHandle
    outputDescriptor: Descriptor
    outputCapacity:   u64
}

impl GpuCulling
{
    // Words of the indirect arguments of one bucket: index count, instance count, first index,
    // vertex offset, first instance.
    const ArgumentWords = 5_u64

    // Invocations of the culling shader in a group.
    const GroupSize = 64_u32

    // Marks a primitive the frame does not draw from the GPU's lists.
    const NoBucket = Swag.U32.Max

    // Returns the draws of the current frame for its passes; none when the frame has no bucket.
    mtd const captured()->CulledDraws
    {
        if .clusters
        {
            return {.buckets.toSlice(), .cut.output(), .cut.frames[.cut.current].outputDescriptor.index}
        }

        if .buckets.isEmpty()
        {
            return {}
        }

        let buffer = ref .buffers[.current]
        return {.buckets.toSlice(), buffer.output, buffer.outputDescriptor.index}
    }

    // Returns `inputWords` writable words of the culling input of frame slot `slot`, whose work is
    // complete, and makes its culled buffer hold at least `outputWords` words.
    mtd begin(device: IDevice, slot: u32, inputWords, outputWords: u64)->[..] u32 fail
    {
        if .buffers.count <= slot
        {
            .buffers.resize(slot + 1)
        }

        let buffer = ref .buffers[slot]
        if buffer.inputCapacity < inputWords
        {
            buffer.releaseInput(device)
            let capacity = Math.max(inputWords + inputWords / 2, 1024)
            buffer.input = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage, memory: .Upload}, [])
            buffer.inputDescriptor = try device.createBufferDescriptor(buffer.input, 0, 0)
            var bytes = try device.mapBuffer(buffer.input)
            buffer.data = Swag.makeSlice(cast([*] u32, bytes.buffer), capacity)
            buffer.inputCapacity = capacity
        }

        if buffer.outputCapacity < outputWords
        {
            buffer.releaseOutput(device)
            let capacity = Math.max(outputWords + outputWords / 2, 1024)
            buffer.output           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            buffer.outputDescriptor = try device.createBufferDescriptor(buffer.output, 0, 0)
            buffer.outputCapacity   = capacity
        }

        .current = slot
        return buffer.data[0 until inputWords]
    }

    mtd release(device: IDevice)
    {
        for ref buffer in .buffers
        {
            buffer.release(device)
        }

        .buffers.clear()
        .buckets.clear()
        .cut.release(device)
        .clusters = false
        .clusterViews.clear()
        .clusterItems.clear()
        .gate.clear()
    }
}

impl GpuCullBuffer
{
    mtd release(device: IDevice)
    {
        .releaseInput(device)
        .releaseOutput(device)
    }

    mtd releaseInput(device: IDevice)
    {
        if .input.isValid()
        {
            device.destroyDescriptor(.inputDescriptor)
            device.destroyBuffer(.input)
        }

        .input           = {}
        .inputDescriptor = {}
        .data            = []
        .inputCapacity   = 0
    }

    mtd releaseOutput(device: IDevice)
    {
        if .output.isValid()
        {
            device.destroyDescriptor(.outputDescriptor)
            device.destroyBuffer(.output)
        }

        .output           = {}
        .outputDescriptor = {}
        .outputCapacity   = 0
    }
}

// The compute pass that culls the instances of a frame into the lists of its buckets
// ([[GpuCulling]]), before the passes that draw them: a dispatch copies the arguments of the
// buckets from the input into the culled buffer, then a dispatch culls the slots.
struct InstanceCullPass
{
    pipelines: [2] PipelineHandle     // The reset, then the culling.
    input:     GraphResource          // The frame's culling input, imported.
    output:    GraphResource          // Its culled buffer, imported.
    buffer:    BufferHandle           // The culled buffer.
    groups:    u32
    constants: InstanceCullConstants
}

impl IRenderPass for InstanceCullPass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var reset = .constants
        reset.slotCount = .constants.bucketCount * cast(u32, GpuCulling.ArgumentWords)
        commands.setPipeline(.pipelines[0])
        commands.setPushConstants(reset)
        commands.dispatch((reset.slotCount + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)

        var barrier = Barrier.ofBuffer(.buffer, .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)
        commands.setPipeline(.pipelines[1])
        commands.setPushConstants(.constants)
        commands.dispatch(.groups)
    }
}

// Records the indirect draws of the buckets `buckets` of `draws` with the pipeline each bucket has
// for `pass`: the depth prepass, the G-buffer pass or the opaque forward pass.
func recordCulledDraws(renderer: *const Renderer, buckets: [..] const CullBucket, pass: ShadingPass, commands: *CommandList, frameRecord: u32)
{
    let draws     = ref renderer.recordedDraws
    var pipeline  = Swag.U32.Max
    var constants = draws.constants
    constants.frameRecord  = frameRecord
    constants.drawSlots    = draws.culled.entry
    constants.levelFade    = 0
    constants.casterOffset = 0
    for bucket in buckets
    {
        var drawn = bucket.shading
        switch pass
        {
        case .Depth:   drawn = bucket.depth
        case .GBuffer: drawn = bucket.gbuffer
        default:       break
        }

        if drawn != pipeline
        {
            commands.setPipeline(renderer.pipelines.handle(drawn))
            pipeline = drawn
        }

        let gpu = ref renderer.primitives[bucket.primitive]
        if bucket.chunk != ClusterPagePool.NoChunk
        {
            // Each cluster is one draw from the chunk, whose first instance is its place in the
            // slots of the bucket.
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
            commands.drawIndexedIndirectCount(draws.culled.buffer, cast(u64, bucket.arguments) * #sizeof(u32), draws.culled.buffer, cast(u64, bucket.count) * #sizeof(u32), bucket.capacity)
            continue
        }

        commands.setVertexBuffer(0, gpu.vertices, cast(u32, #sizeof(Vertex)))
        if gpu.extras.isValid()
        {
            commands.setVertexBuffer(1, gpu.extras, gpu.extraStride)
        }

        commands.setIndexBuffer(gpu.indices, .U32)
        constants.drawIndex     = bucket.position
        constants.materialIndex = gpu.material
        commands.setPushConstants(constants)
        commands.drawIndexedIndirect(draws.culled.buffer, cast(u64, bucket.arguments) * #sizeof(u32), 1)
    }
}

// The instance culling of the camera's opaque draws on the GPU ([[GpuCulling]]).
impl Renderer
{
    private const InstanceCullSource = #include("shaders/instancecull.comp")

    // Returns what the camera culling of a frame with `settings` leaves to the GPU: nothing when
    // the settings or the device do not cull on the GPU, when the frame picks, or while images or
    // meshes stream, whose streaming reads the camera's draws, and when the frame draws through
    // the visibility buffer (std.prism.028), which names its draws by their CPU position.
    mtd const cullFilter(settings: *const RenderSettings, picking: bool)->CullFilter
    {
        let features = .device.features()
        let active   = settings.gpuCulling and
                       not picking and
                       not .visibilityBufferFor(settings) and
                       features.compute and
                       features.indirect and
                       features.storageBuffers and
                       features.maxPushConstantBytes >= #sizeof(InstanceCullConstants) and
                       not .imageStreaming and
                       not .meshStreaming and
                       not .cullPrimitives.isEmpty()
        let clusters = settings.gpuCulling and
                       not picking and
                       not .visibilityBufferFor(settings) and
                       .meshStreaming and
                       .meshStreaming.hasClusters and
                       .clusterCutFeatures()
        return {active, .cullPrimitives.toSlice(), .cullMeshes.toSlice(), .cullRevision, clusters}
    }

    // Decides which primitives of the uploaded scene the GPU culls and draws: those the opaque
    // passes draw at full detail, without levels of detail.
    mtd refreshCullEligibility()
    {
        .cullPrimitives.clear()
        .cullMeshes.clear()
        .cullRevision += 1
        for gpu in .primitives
        {
            .cullPrimitives.add(gpu.indexCount != 0 and not gpu.levelCount and not .materials[gpu.material].transparent)
        }

        for mesh in .meshFirst.count - 1
        {
            var every = true
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where not .cullPrimitives[primitive]
            {
                every = false
                break
            }

            .cullMeshes.add(every)
        }
    }

    // Sorts the primitives the GPU draws into the buckets of the frame of frame slot `slot`, and
    // writes the arguments, positions and buckets the culling pass reads into the culling input
    // of the slot. Leaves no bucket when the frame does not cull on the GPU. The draw table of the
    // frame must be uploaded and the draws prepared, which chose the pipelines' sampling.
    mtd prepareCulledDraws(world: *const RenderWorld, frame: *const CameraFrame, slot: u32, screenSpace: bool) fail
    {
        let culling = ref .gpuCulling
        culling.buckets.clear()
        culling.clusters = false
        if frame.gpuClusters
        {
            try .prepareClusterDraws(slot, screenSpace)
            return
        }

        let table = .drawTable()
        if not frame.gpuCulling or not world.slotCount() or table.cullRecords.count != world.slotCount()
        {
            return
        }

        // A bucket holds an entry for every undeformed slot that places its mesh with its
        // mirroring. Its position is relative to the instance lists until they are placed.
        var entries = 0_u64
        var mirrors: Array!{bool}
        for mesh in .meshFirst.count - 1
        {
            for mirrored in 2
            {
                let index    = cast(u64, mesh) * 2 + mirrored
                let capacity = index < table.meshCounts.count ? table.meshCounts[index] : 0
                if not capacity
                {
                    continue
                }

                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where .cullPrimitives[primitive]
                {
                    let gpu     = ref .primitives[primitive]
                    let shading = try .pipelineFor(gpu, .Opaque, mirrored == 1, false)
                    let depth   = try .pipelineFor(gpu, .Depth, mirrored == 1, false)
                    let gbuffer = screenSpace ? try .pipelineFor(gpu, .GBuffer, mirrored == 1, false) : PipelineCache.Missing
                    if not try .materialPipelineReady(shading, ref .pipelines) or
                       not try .materialPipelineReady(depth, ref .pipelines) or
                       not try .materialPipelineReady(gbuffer, ref .pipelines)
                    {
                        continue
                    }

                    culling.buckets.add(CullBucket{primitive, depth, shading, gbuffer, cast(u32, entries), 0})
                    mirrors.add(mirrored == 1)
                    entries += capacity
                }
            }
        }

        if culling.buckets.isEmpty()
        {
            return
        }

        // The input holds the arguments of each bucket with no instance, the first entry of each,
        // then the bucket of each primitive. The culled buffer holds the arguments, then the
        // instance lists.
        let buckets = cast(u64, culling.buckets.count)
        let lists   = buckets * GpuCulling.ArgumentWords
        let map     = lists + buckets
        let inputs  = map + .primitives.count * 2
        let words   = try culling.begin(.device, slot, inputs, lists + entries)
        for index in map until inputs
        {
            words[index] = GpuCulling.NoBucket
        }

        for ref bucket, index in culling.buckets
        {
            let arguments = index * GpuCulling.ArgumentWords
            bucket.position      += cast(u32, lists)
            bucket.arguments     = cast(u32, arguments)
            words[arguments]     = .primitives[bucket.primitive].indexCount
            words[arguments + 1] = 0
            words[arguments + 2] = 0
            words[arguments + 3] = 0
            words[arguments + 4] = 0
            words[lists + index] = bucket.position
            words[map + cast(u64, bucket.primitive) * 2 + (mirrors[index] ? 1 : 0)] = cast(u32, index)
        }

        let buffer = ref culling.buffers[slot]
        try .device.flushBuffer(buffer.input, 0, inputs * #sizeof(u32))
        try .prepareInstanceCullPipelines()

        // The planes of the camera culling, so that both keep the same instances.
        let frustum = Frustum3.fromMatrix(frame.viewProjection)
        let planes  = [frustum.left, frustum.right, frustum.bottom, frustum.top, frustum.near, frustum.far]
        with ref culling.pass
        {
            .pipelines = me.instanceCullPipelines
            .buffer    = buffer.output
            .groups    = cast(u32, (world.slotCount() + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)
            for plane, index in planes
            {
                .constants.planes[index] = {plane.normal.x, plane.normal.y, plane.normal.z, plane.distance}
            }

            .constants.drawTable   = table.buffer.descriptor.index
            .constants.cullTable   = table.cullBuffer.descriptor.index
            .constants.boxes       = table.primitiveBoxes.descriptor.index
            .constants.meshes      = table.meshPrimitives.descriptor.index
            .constants.input       = buffer.inputDescriptor.index
            .constants.output      = buffer.outputDescriptor.index
            .constants.slotCount   = cast(u32, world.slotCount())
            .constants.bucketCount = cast(u32, buckets)
        }
    }

    // Creates the pipelines of the culling pass, once: the reset, then the culling.
    mtd prepareInstanceCullPipelines() fail
    {
        if .instanceCullPipelines[0].isValid()
        {
            return
        }

        defer #fail
        {
            for ref pipeline in .instanceCullPipelines
            {
                .device.destroyPipeline(deref pipeline)
                deref pipeline = {}
            }
        }

        let modes: [2] string = ["INSTANCE_CULL_RESET", "INSTANCE_CULL_TEST"]
        for mode, index in modes
        {
            var source = String.from("#version 450\n#define ")
            source += mode
            source += "\n"
            source += cast(string, InstanceCullSource)
            .instanceCullPipelines[index] = try .device.createComputePipeline({shaders: {glslCompute: source}, pushConstantBytes: cast(u32, #sizeof(InstanceCullConstants))})
        }
    }

    // Declares the culling pass of the frame in `graph` before the passes that draw its buckets,
    // and returns its culling buffer, which those passes read; nothing without a bucket.
    mtd declareInstanceCulling(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
    {
        let culling = ref .gpuCulling
        if culling.clusters
        {
            return .declareClusterCut(graph, recorders)
        }

        if culling.buckets.isEmpty()
        {
            return {}
        }

        let buffer = ref culling.buffers[culling.current]
        culling.pass.input  = graph.importBuffer("instance culling input", buffer.input)
        culling.pass.output = graph.importBuffer("culled instances", buffer.output)
        let pass = graph.addPass("instance culling", .Compute)
        graph.read(pass, culling.pass.input)
        graph.write(pass, culling.pass.output)
        recorders.add(ref culling.pass)
        return culling.pass.output
    }
}

// Declares that `pass` draws the buckets of the instances culled on the GPU from `culled`, the
// culling buffer [[Renderer.declareInstanceCulling]] returned, when there is one.
func readCulledDraws(graph: *RenderGraph, pass: GraphPass, culled: GraphResource)
{
    if culled.isValid()
    {
        graph.use(pass, culled, .IndirectArgument)
        graph.read(pass, culled)
    }
}

// Returns the buckets that items `items` of an opaque pass name: its items are the draws of the
// sorted keys of `draws`, then its buckets.
func culledItems(draws: *const FrameDraws, items: GraphItems)->[..] const CullBucket
{
    let keys  = draws.keys.count
    let first = Math.max(cast(u64, items.first), keys) - keys
    let end   = Math.min(Math.max(cast(u64, items.first) + items.count, keys) - keys, draws.culled.buckets.count)
    return first < end ? draws.culled.buckets[first until end] : []
}
