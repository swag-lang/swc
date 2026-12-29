#global internal

using Core

// What a handle of a [[RecordingDevice]] names; `Free` once the resource is destroyed.
enum RecordedKind
{
    Free
    Buffer
    Texture
    Target
    Pipeline
    Sampler
    QueryPool
    AccelerationStructure
    Heap
}

// States of the resource named by one id: its only state, or the color image of a target, and
// the depth image of a target.
struct RecordedState
{
    main:         Prism.ResourceState
    depth:        Prism.ResourceState
    pendingMain:  u32     // One more than the queue a transfer released the main image or buffer to.
    pendingDepth: u32     // One more than the queue a transfer released the depth image to.
}

// One entry of a bindless table of a [[RecordingDevice]]; a zero id is a free entry.
struct RecordedEntry
{
    id:     u64
    target: bool
    depth:  bool     // Whether a texture entry names the depth image of a target.
    level:  u32      // Level of a storage texture entry, or color image of a target entry.
    offset: u64      // First byte of a buffer entry.
}

// A device that runs nothing: it hands out handles, checks every handle it is given, and keeps the
// commands of every submission, so the portable layer can be tested without a graphics driver.
//
// It also plays an explicit backend. It tracks the state of every resource in submission order:
// each barrier must start from the state the resource is in, and each command, and each table
// entry a shader reaches, must find its resource in the state it needs. It keeps the bindless tables and checks that
// every descriptor a draw or dispatch indexes through the slots of its pipeline is live, and it
// keeps one timeline per queue whose completion the tests control.
//
// Its GPU clock advances by [[RecordingDevice.CommandNanoseconds]] for each command it records, a
// run of barriers included, and a timestamp reads that clock. A query must be reset before it is
// written again, and written before it is read: a real device would wait forever for it.
struct RecordingDevice
{
    kinds:          Array!{RecordedKind}           // Kind of the resource named by each id, at index id - 1.
    commands:       Array!{Prism.Command}          // Commands of the last submission, without its barriers and queries.
    uniforms:       Array!{u8}                     // Push constant data of the last submission.
    submissions:    Array!{RecordedSubmission}     // Every submitted command list, in order.
    batches:        Array!{RecordedBatch}          // Every submission of several lists, in order.
    states:         Array!{RecordedState}          // States of each resource, at index id - 1.
    tables:         [Prism.DescriptorTableCount] Array!{RecordedEntry}     // Bindless tables, by descriptor kind; entry zero is null.
    descriptorUses: Array!{Prism.Descriptor}       // Every entry a draw or dispatch indexed, in order.
    bufferDescs:    Array!{Prism.BufferDesc}       // Description of each buffer, at index id - 1.
    flushes:        u32                            // Upload ranges flushed.
    lastFlush:      RecordedBufferWrite            // Range of the most recent upload flush.
    invalidates:    u32                            // Readback ranges invalidated.
    timestamps:     u32                            // Timestamps written.
    gpuClock:       u64                            // Time the recorded work has taken, in nanoseconds.
    queryValues:    Array!{Array!{u64}}            // Queries of each pool, at index id - 1; `QueryReset` once reset.
    queueValues:    [3] u64                        // Last value submitted on each queue.
    queueDone:      [3] u64                        // Last value complete on each queue.
    holdQueues:     bool                           // Whether submissions stay incomplete until waited for.
    afterSubmit:     maybe func||()                 // Runs after the device accepts a submission.
    submissionQuota: u64 = Swag.U64.Max            // Number of submissions to accept before reporting a device error.
    lenient:        bool                           // Whether a state violation is recorded instead of failing the test.
    violations:     Array!{string}                 // State violations seen while lenient.
    waited:         u32                            // Waits that had to block.
    memory:         Prism.DeviceMemory             // What [[Prism.IDevice.memoryStatus]] reads; one heap of 8 GiB until a test sets it.
    featureSet:     Prism.DeviceFeatures = {name: "recording", compute: true,
                                            storageBuffers: true, maxStorageBufferBytes: Swag.U32.Max,
                                            indirect: true, timestamps: true, asyncCompute: true,
                                            transferQueue: true, maxPushConstantBytes: 128, maxBindlessTextures: 1024,
                                            maxBindlessSamplers: 64, maxBindlessBuffers: 1024,
                                            storageTextures: true, rayQuery: true, volumeTextures: true, arrayTextures: true,
                                            sampledDepth: true, maxColorImages: 4, maxBindlessStorageTextures: 1024,
                                            maxBindlessAccelerationStructures: 16, bcTextures: true,
                                            astcTextures: true, etc2Textures: true}
    cullModes:          Array!{Prism.CullMode}          // Cull mode of each created pipeline, in creation order.
    pipelines:          Array!{RecordedPipeline}        // Every created pipeline, in creation order.
    refusedCompute:     string = ""                     // A named compute pipeline whose creation fails.
    textures:           Array!{RecordedTexture}         // Every created texture, in creation order.
    contents:           Array!{Array!{u8}}              // Bytes of each buffer, at index id - 1.
    targetDescs:        Array!{Prism.TargetDesc}        // Description of each target, at index id - 1.
    samplers:           Array!{Prism.SamplerDesc}       // Every created sampler, in creation order.
    samplerIds:         Array!{u64}                     // Id of each created sampler, indexed like `samplers`.
    writes:             Array!{Prism.TextureView}       // Every texture view written, in order.
    bufferWrites:       Array!{RecordedBufferWrite}     // Every range of device memory written, in order.
    sampledDepthSampleLimit: u32                    // Maximum samples of a sampled depth target, when set.
    targetsCreated:     u32                             // Number of targets created.
    bufferQuota:        u32 = Swag.U32.Max              // Buffers created before creation starts to fail.
    refusedBufferSize:  u64                             // A buffer size whose allocation fails.
    refusedWriteSize:   u64                             // A staged write size that exceeds the budget.
    textureDenials:     u32                             // Creations of textures to refuse for want of GPU memory.
    textureQuota:       u64 = Swag.U64.Max              // Texture allocations remaining before a budget refusal.
    bufferBudgetDenial: bool                            // Exhausting the buffer quota reports a GPU memory budget error.
    bufferVulkanDenialHeaps: u32                        // A refused buffer reports native Vulkan exhaustion on these heaps.
    structures:         Array!{RecordedStructure}       // Every created acceleration structure, in creation order.
    builds:             u32                             // Acceleration structure builds and updates recorded.
    heaps:              Array!{RecordedHeap}            // Every created heap, in creation order.
    placements:         Array!{RecordedPlacement}       // Every placed resource, in placement order.
    aliasClock:         u64                             // Advances at each barrier of a placed resource.
    aliasedBarriers:    u32                             // Barriers that waited for the earlier users of their memory.
    targetCopies:       Array!{RecordedTargetCopy}      // Every copy of a target into a buffer, in order.
}

// One heap of a [[RecordingDevice]].
struct RecordedHeap
{
    id:   u64     // Id of its handle.
    kind: Prism.HeapKind
    size: u64
}

// The range of a heap that a placed resource of a [[RecordingDevice]] covers. It outlives the
// resource, whose last accesses still order the next resource placed over it.
struct RecordedPlacement
{
    id:     u64     // Id of the resource.
    heap:   u64     // Id of the heap.
    offset: u64
    size:   u64
    stamp:  u64     // Value of the aliasing clock at the last barrier of the resource.
}

// One range of a buffer written by `writeBuffer` on a [[RecordingDevice]].
struct RecordedBufferWrite
{
    buffer: u64     // Id of the buffer.
    offset: u64     // First byte written.
    size:   u64     // Bytes written.
}

// One copy of a target into a readback buffer, recorded by a [[RecordingDevice]].
struct RecordedTargetCopy
{
    target:      u64     // Id of the target.
    buffer:      u64     // Id of the buffer.
    offset:      u64     // First byte written.
    ticket:      Prism.SubmitTicket
    submissions: u32     // Command lists submitted before the copy.
}

// One acceleration structure created by a [[RecordingDevice]].
struct RecordedStructure
{
    id:           u64     // Id of its handle.
    level:        Prism.AccelerationLevel
    geometries:   Array!{Prism.AccelerationGeometry}     // Copy of the geometries of a bottom level.
    instances:    Prism.BufferHandle     // Instance buffer of a top level.
    maxInstances: u32
    allowUpdate:  bool
    built:        bool     // Whether a build ran, which an update needs.
}

// One command list submitted to a [[RecordingDevice]].
struct RecordedSubmission
{
    commands:  Array!{Prism.Command}       // Recorded commands, without the barriers and queries.
    uniforms:  Array!{u8}                  // Push constant data the commands point into.
    barriers:  Array!{RecordedBarrier}     // Recorded barriers, in order.
    queries:   Array!{RecordedQuery}       // Recorded query commands, in order.
    resumed:   bool                        // Whether its first pass continues a pass of the list before.
    suspended: bool                        // Whether the list after continues its last pass.
    queue:     Prism.QueueKind             // Queue the list ran on.
}

// One barrier of a [[RecordedSubmission]].
struct RecordedBarrier
{
    barrier: Prism.Barrier
    before:  u32     // Index in `commands` of the command the barrier precedes.
}

// One query command of a [[RecordedSubmission]].
struct RecordedQuery
{
    command:  Prism.Command     // The reset or the timestamp.
    before:   u32     // Index in `commands` of the command it precedes.
    barriers: u32     // Barriers recorded before it.
    time:     u64     // Value of a timestamp.
}

// One call of the submission of several lists.
struct RecordedBatch
{
    queue:  Prism.QueueKind
    first:  u32     // First list in `submissions`.
    count:  u32     // Lists submitted.
    waits:  Array!{Prism.SubmitTicket}
    ticket: Prism.SubmitTicket     // Ticket returned.
}

// One pipeline created by a [[RecordingDevice]].
struct RecordedPipeline
{
    id:              u64                 // Id of its handle.
    cullMode:        Prism.CullMode      // Faces it discards.
    frontFace:       Prism.FrontFace     // Winding of its front faces.
    depthTest:       bool                // Whether it tests depth.
    depthWrite:      bool                // Whether it writes depth.
    blend:           Prism.BlendMode     // How it combines colors with the target.
    depthCompare:    Prism.CompareOp     // Depth test it applies.
    depthBias:       f32
    slopeBias:       f32
    dynamicDepthBias: bool
    dynamicFrontFace: bool
    colorWrite:      bool                       // Whether it writes color.
    alphaToCoverage: bool                       // Whether alpha selects the covered samples.
    fragment:        String                     // Source of its fragment stage.
    attachments:     Prism.AttachmentLayout     // Formats of the images it draws into.
    compute:         bool                       // Whether it is a compute pipeline.
    mesh:            bool                       // Whether it draws from a mesh stage.
    slots:           Array!{RecordedSlot}       // Where it reads descriptor indices.
}

// Where a pipeline of a [[RecordingDevice]] reads one descriptor index from its push constants.
//
// A shader names its indices in its own push constant block, so the device cannot know them; a
// test declares them with [[RecordingDevice.declareSlots]].
struct RecordedSlot
{
    kind:          Prism.DescriptorKind
    offset:        u32
    samplerOffset: u32
}

// One texture created by a [[RecordingDevice]].
struct RecordedTexture
{
    id:   u64     // Id of its handle.
    desc: Prism.TextureDesc     // Description it was created with.
}

impl RecordingDevice
{
    // Time each recorded command takes on the simulated GPU.
    const CommandNanoseconds = 1000_u64

    // Value of a query reset and not written since.
    const QueryReset = Swag.U64.Max

    // Returns the id of a new resource of `kind`, in its resting state.
    mtd add(kind: RecordedKind)->u64
    {
        .kinds.add(kind)
        switch kind
        {
        case .Texture: .states.add(RecordedState{main: .ShaderRead})
        case .Target:  .states.add(RecordedState{main: .ColorTarget, depth: .DepthWrite})
        case .Buffer:  .states.add(RecordedState{main: .AnyRead})
        case .AccelerationStructure: .states.add(RecordedState{main: .AccelerationRead})
        default:       .states.add(RecordedState{})
        }

        return .kinds.count
    }

    // Returns the state of the image `aspect` of the resource `id`.
    mtd const stateOf(id: u64, aspect: Prism.TargetAspect = .Color)->Prism.ResourceState
    {
        return aspect == .Depth ? .states[id - 1].depth : .states[id - 1].main
    }

    // Returns the bindless table of `kind`, with its null entry.
    mtd table(kind: Prism.DescriptorKind)->*Array!{RecordedEntry}
    {
        let table = ref .tables[cast(u32, kind)]
        if table.isEmpty()
        {
            table.add(RecordedEntry{})
        }

        return table
    }

    // Returns the live entries of the table of `kind`.
    mtd const liveEntries(kind: Prism.DescriptorKind)->u32
    {
        var result = 0_u32
        for entry in .tables[cast(u32, kind)] where entry.id
        {
            result += 1
        }

        return result
    }

    // Returns the barriers of every submission, in order.
    mtd const allBarriers()->Array!{Prism.Barrier}
    {
        var result: #returntype
        for submission in .submissions
        {
            for recorded in submission.barriers
            {
                result.add(recorded.barrier)
            }
        }

        return result
    }

    // Writes an entry into the table of `kind` and returns its descriptor.
    mtd addEntry(kind: Prism.DescriptorKind, entry: RecordedEntry)->Prism.Descriptor
    {
        let table = .table(kind)
        for index in 1 until table.count where not table[index].id
        {
            table[index] = entry
            return {kind, cast(u32, index)}
        }

        table.add(entry)
        return {kind, cast(u32, table.count - 1)}
    }

    // Fails the test when `condition` is false, or records the violation when lenient.
    mtd check(condition: bool, message: string)
    {
        if condition
        {
            return
        }

        Swag.require(.lenient, message)
        .violations.add(message)
    }

    // Returns the placement of the resource `id`, none when it owns its memory.
    mtd placementOf(id: u64)->maybe *RecordedPlacement
    {
        for ref placement in .placements where placement.id == id
        {
            return placement
        }

        return null
    }

    // Reports whether another resource took memory of the placed `placement` after its last barrier.
    mtd const isTaken(placement: *const RecordedPlacement)->bool
    {
        for other in .placements where other.heap == placement.heap and other.id != placement.id
        {
            if other.offset < placement.offset + placement.size and
               placement.offset < other.offset + other.size and
               other.stamp > placement.stamp
            {
                return true
            }
        }

        return false
    }

    // Requires the memory of the resource `id`, when placed, to hold it: no resource over the
    // same range had a barrier since its own.
    mtd checkResident(id: u64)
    {
        if let placement = .placementOf(id)
        {
            .check(not .isTaken(placement), "a command uses a placed resource whose memory another resource took")
        }
    }

    // Records a resource of `kind` placed in `heap` at `offset`, with `requirements`, in the
    // undefined state.
    mtd place(id: u64, heap: Prism.HeapHandle, kind: Prism.HeapKind, offset: u64, requirements: Prism.MemoryRequirements)
    {
        var found = false
        for recorded in .heaps where recorded.id == heap.id
        {
            Swag.require(recorded.kind == kind, "a resource is placed in a heap of another kind")
            Swag.require(offset + requirements.size <= recorded.size, "a placed resource does not fit its heap")
            found = true
        }

        Swag.require(found and .owns(heap.id, .Heap), "a resource is placed in an unknown heap")
        Swag.require(requirements.placeable and offset % requirements.alignment == 0, "a placed resource is misaligned or not placeable")
        .placements.add(RecordedPlacement{id, heap.id, offset, requirements.size, 0})
        .states[id - 1] = RecordedState{main: .Undefined, depth: .Undefined}
    }

    // Requires the resource `id` to meet `state` for a command: the list must have moved it there.
    mtd use(id: u64, aspect: Prism.TargetAspect, state: Prism.ResourceState, message: string)
    {
        .checkResident(id)
        let held  = ref .states[id - 1]
        let place = aspect == .Depth ? ref held.depth : ref held.main

        // Every read of a buffer is allowed in its resting state, as it is in Direct3D 12.
        let current = deref place
        let anyRead = current == .AnyRead and not state.isWrite()
        .check(current == state or anyRead, message)
    }

    // Checks a barrier against the state of its resource, then applies it.
    mtd applyBarrier(barrier: Prism.Barrier, queue: Prism.QueueKind)
    {
        var kind: RecordedKind
        switch barrier.resource
        {
        case .Buffer:  kind = .Buffer
        case .Texture: kind = .Texture
        case .Target:  kind = .Target
        case .AccelerationStructure: kind = .AccelerationStructure
        }

        let id = barrier.resourceId()
        Swag.require(.owns(id, kind), "a barrier names a resource the device does not own")
        Swag.require(barrier.after != .Undefined, "a barrier moves a resource to the undefined state")
        let held    = ref .states[id - 1]
        let depth   = barrier.aspect == .Depth and kind == .Target
        let place   = depth ? ref held.depth : ref held.main
        let pending = depth ? ref held.pendingDepth : ref held.pendingMain
        if barrier.isQueueTransfer() and queue == barrier.toQueue
        {
            // The acquiring half of a transfer, after the releasing half moved the state.
            .check(deref pending == cast(u32, barrier.toQueue) + 1, "a queue acquires a resource no queue released to it")
            .check(deref place == barrier.after, "the halves of a queue transfer disagree")
            deref pending = 0
            return
        }

        .check(barrier.before == .Undefined or barrier.before == deref place, "a barrier does not start from the state of its resource")

        // A placed resource whose memory another one used since its last barrier waits for that
        // use and drops what the memory holds.
        if let placement = .placementOf(id)
        {
            if .isTaken(placement)
            {
                .check(barrier.aliased, "a placed resource takes memory another resource used, without an aliasing barrier")
                .check(barrier.discardContent or kind == .Buffer, "a placed image takes memory another resource used, without discarding its content")
            }

            .aliasClock     += 1
            placement.stamp = .aliasClock
        }

        if barrier.aliased
        {
            .aliasedBarriers += 1
        }

        deref place = barrier.after
        if barrier.isQueueTransfer()
        {
            .check(queue == barrier.fromQueue, "a queue releases a resource it does not own")
            deref pending = cast(u32, barrier.toQueue) + 1
        }
    }

    // Declares where `pipeline` reads descriptor indices from its push constants.
    mtd declareSlots(pipeline: Prism.PipelineHandle, slots: [..] const RecordedSlot)
    {
        for ref recorded in .pipelines where recorded.id == pipeline.id
        {
            recorded.slots.add(slots)
        }
    }

    // Requires every descriptor the slots of `pipeline` index to be live, in the state it is read
    // in, and records it.
    mtd useSlots(pipeline: Prism.PipelineHandle, uniforms: [..] const u8, push, pushSize: u64)
    {
        for recorded in .pipelines where recorded.id == pipeline.id
        {
            for slot in recorded.slots
            {
                Swag.require(slot.offset + 4 <= pushSize, "a draw has push constants too short for the slots of its pipeline")
                var index: u32
                Memory.copy(ref index, uniforms.buffer + push + slot.offset, 4)
                .descriptorUses.add(Prism.Descriptor{slot.kind, index})
                if not index
                {
                    continue
                }

                let table = .table(slot.kind)
                Swag.require(index < table.count and table[index].id, "a draw indexes a free descriptor")
                let entry = table[index]
                .checkResident(entry.id)
                let state = .states[entry.id - 1].main
                switch slot.kind
                {
                case .Buffer:
                    .check(state == .ShaderRead or state == .ShaderWrite or state == .AnyRead, "a storage buffer is read in another state")

                case .StorageTexture:
                    .check(state == .ShaderRead or state == .ShaderWrite, "a storage texture is used in another state")

                case .AccelerationStructure:
                    .use(entry.id, .Color, .AccelerationRead, "an acceleration structure is traced in another state")

                default:
                    if entry.depth
                    {
                        .use(entry.id, .Depth, .DepthRead, "a depth image is sampled in another state")
                    }
                    else
                    {
                        .use(entry.id, .Color, .ShaderRead, "a texture is sampled in another state")
                    }
                }
            }
        }
    }

    // Records one list run on `queue`, checking every handle and state.
    mtd record(list: *const Prism.CommandList, queue: Prism.QueueKind)
    {
        .commands.clear()
        .uniforms.clear()
        .uniforms.add(list.pushConstantData())
        var barriers:       Array!{RecordedBarrier}
        var recorded:       Array!{RecordedQuery}
        var pass:           Prism.TargetHandle
        var pipeline:       Prism.PipelineHandle
        var push, pushSize: u64
        for command in list.commands
        {
            .gpuClock += CommandNanoseconds
            switch command.kind
            {
            case .Barrier:
                Swag.require(not pass.isValid(), "a barrier is recorded inside a pass")
                for barrier in list.barriersOf(command)
                {
                    .applyBarrier(barrier, queue)
                    barriers.add(RecordedBarrier{barrier, cast(u32, .commands.count)})
                }

                continue

            case .BeginPass:
                Swag.require(.owns(command.target.id, .Target), "a pass names an unknown target")
                pass = command.target
                .use(pass.id, .Color, .ColorTarget, "a pass draws into a color image in another state")
                .use(pass.id, .Depth, .DepthWrite, "a pass draws into a depth image in another state")

            case .EndPass:
                pass = {}

            case .SetPipeline:
                Swag.require(.owns(command.pipeline.id, .Pipeline), "an unknown pipeline is bound")
                pipeline = command.pipeline

            case .SetVertexBuffer, .SetIndexBuffer:
                Swag.require(.owns(command.buffer.id, .Buffer), "an unknown buffer is bound")
                .use(command.buffer.id, .Color, .VertexInput, "a vertex buffer is read in another state")

            case .BeginTexturePass:
                let (width, height) = .viewSize({command.texture, command.level, command.face, command.layer})
                Swag.require(.texture(command.texture.id).renderable, "a pass draws into a texture that is not renderable")
                .use(command.texture.id, .Color, .ColorTarget, "a pass draws into a texture in another state")
                if command.count
                {
                    Swag.require(command.count <= .featureSet.maxColorImages, "a texture pass draws into more color images than the device has")
                    for view in list.viewsOf(command)
                    {
                        let (viewWidth, viewHeight) = .viewSize(view)
                        Swag.require(viewWidth == width and viewHeight == height, "the color images of a texture pass differ in size")
                        Swag.require(.texture(view.texture.id).renderable, "a pass draws into a texture that is not renderable")
                        .use(view.texture.id, .Color, .ColorTarget, "a pass draws into a texture in another state")
                    }
                }

                pass = {Swag.U32.Max}

            case .BeginDepthPass:
                let (width, height) = .viewSize({command.texture, command.level, command.face, command.layer})
                let region = command.region
                Swag.require(.texture(command.texture.id).renderable and .texture(command.texture.id).format == .Depth32Float, "a depth pass draws into a texture that is not a renderable depth texture")
                Swag.require(region.x + region.width <= width and region.y + region.height <= height, "a depth pass region passes the edge of its level")
                .use(command.texture.id, .Color, .DepthWrite, "a depth pass draws into a texture in another state")
                pass = {Swag.U32.Max}

            case .SetRegion, .SetScissor:
                Swag.require(pass.isValid(), "a region is set outside a pass")

            case .GenerateMipmaps:
                Swag.require(.owns(command.texture.id, .Texture), "the mips of an unknown texture are built")
                .use(command.texture.id, .Color, .CopyDest, "mips are built into a texture in another state")

            case .SetPushConstants:
                push     = command.dataOffset
                pushSize = command.dataSize

            case .Draw, .DrawIndexed, .DrawIndirect,
                 .DrawIndexedIndirect, .DrawIndexedIndirectCount:
                Swag.require(pass.isValid(), "a draw is recorded outside a pass")
                Swag.require(not .pipelineCompute(pipeline), "a draw binds a compute pipeline")
                .useSlots(pipeline, list.pushConstantData(), push, pushSize)
                if command.kind == .DrawIndexedIndirectCount
                {
                    Swag.require(.owns(command.destination.id, .Buffer), "an indirect draw reads its count from an unknown buffer")
                    .use(command.destination.id, .Color, .IndirectArgument, "an indirect draw count is read in another state")
                }

                if command.kind == .DrawIndirect or
                   command.kind == .DrawIndexedIndirect or
                   command.kind == .DrawIndexedIndirectCount
                {
                    Swag.require(.owns(command.buffer.id, .Buffer), "an indirect draw reads an unknown buffer")
                    .use(command.buffer.id, .Color, .IndirectArgument, "indirect arguments are read in another state")
                }

            case .DrawMeshTasks, .DrawMeshTasksIndirect, .DrawMeshTasksIndirectCount:
                Swag.require(.featureSet.meshShaders, "a mesh draw is recorded on a device without mesh shaders")
                Swag.require(pass.isValid(), "a mesh draw is recorded outside a pass")
                Swag.require(.pipelineMesh(pipeline), "a mesh draw binds a pipeline without a mesh stage")
                .useSlots(pipeline, list.pushConstantData(), push, pushSize)
                if command.kind != .DrawMeshTasks
                {
                    Swag.require(.owns(command.buffer.id, .Buffer), "an indirect mesh draw reads an unknown buffer")
                    .use(command.buffer.id, .Color, .IndirectArgument, "indirect arguments are read in another state")
                }

                if command.kind == .DrawMeshTasksIndirectCount
                {
                    Swag.require(.owns(command.destination.id, .Buffer), "an indirect mesh draw reads an unknown count buffer")
                    .use(command.destination.id, .Color, .IndirectArgument, "an indirect draw count is read in another state")
                }

            case .Dispatch, .DispatchIndirect:
                Swag.require(not pass.isValid(), "a dispatch is recorded inside a pass")
                Swag.require(pipeline.isValid() and .pipelineCompute(pipeline), "a dispatch has no compute pipeline")
                .useSlots(pipeline, list.pushConstantData(), push, pushSize)
                if command.kind == .DispatchIndirect
                {
                    Swag.require(.owns(command.buffer.id, .Buffer), "an indirect dispatch reads an unknown buffer")
                    .use(command.buffer.id, .Color, .IndirectArgument, "indirect arguments are read in another state")
                }

            case .CopyBuffer:
                Swag.require(.owns(command.buffer.id, .Buffer) and .owns(command.destination.id, .Buffer), "a copy names an unknown buffer")
                Swag.require(command.offset + command.size <= .bufferDescs[command.buffer.id - 1].size, "a copy reads past its source")
                Swag.require(command.dataOffset + command.size <= .bufferDescs[command.destination.id - 1].size, "a copy writes past its destination")
                .use(command.buffer.id, .Color, .CopySource, "a copy reads a buffer in another state")
                .use(command.destination.id, .Color, .CopyDest, "a copy writes a buffer in another state")

            case .CopyBufferToTexture:
                Swag.require(.owns(command.buffer.id, .Buffer), "a copy names an unknown buffer")
                let (width, height) = .viewSize({command.texture, command.level, command.face, command.layer})
                let bytes = .texture(command.texture.id).format.byteCount(width, height)
                Swag.require(command.offset + bytes <= .bufferDescs[command.buffer.id - 1].size, "a copy to a texture reads past its buffer")
                .use(command.buffer.id, .Color, .CopySource, "a copy reads a buffer in another state")
                .use(command.texture.id, .Color, .CopyDest, "a copy writes a texture in another state")

            case .BuildAccelerationStructure:
                Swag.require(not pass.isValid(), "an acceleration structure is built inside a pass")
                Swag.require(.owns(command.structure.id, .AccelerationStructure), "an unknown acceleration structure is built")
                let structure = .structure(command.structure.id)
                Swag.require(not command.keep or (structure.allowUpdate and structure.built), "an acceleration structure is updated without a build that allows it")
                Swag.require(structure.level == .Top or command.count == 0, "a bottom level is built with an instance count")
                Swag.require(command.count <= structure.maxInstances, "a top level is built with more instances than it holds")
                .use(command.structure.id, .Color, .AccelerationWrite, "an acceleration structure is built in another state")
                for geometry in structure.geometries
                {
                    .useInput(geometry.vertexBuffer)
                    .useInput(geometry.indexBuffer)
                }

                .useInput(structure.instances)
                structure.built = true
                .builds         += 1

            case .WriteTimestamp, .ResetQueries:
                Swag.require(.owns(command.pool.id, .QueryPool), "an unknown query pool is used")
                let queries = ref .queryValues[command.pool.id - 1]
                if command.kind == .WriteTimestamp
                {
                    Swag.require(command.first < queries.count, "a timestamp is written past its query pool")
                    Swag.require(queries[command.first] == QueryReset, "a timestamp is written without a reset since it was last written")
                    queries[command.first] = .gpuClock
                    .timestamps += 1
                }
                else
                {
                    Swag.require(command.first + command.count <= queries.count, "queries are reset past their pool")
                    Swag.require(not pass.isValid(), "queries are reset inside a pass")
                    for index in command.first until command.first + command.count
                    {
                        queries[index] = QueryReset
                    }
                }

                // Queries are kept apart, as barriers are, so commands keep their indices.
                recorded.add(RecordedQuery{command, cast(u32, .commands.count), cast(u32, barriers.count), .gpuClock})
                continue
            }

            .commands.add(command)
        }

        Swag.require(not pass.isValid(), "a list ends inside a pass")
        .submissions.add(RecordedSubmission{commands: .commands, uniforms: .uniforms, barriers: #move barriers, queries: #move recorded,
                                            resumed: list.isResumed(), suspended: list.isSuspended(), queue: queue})
    }

    // Makes a buffer read by an acceleration structure build meet its state; ignores no buffer.
    mtd useInput(buffer: Prism.BufferHandle)
    {
        if buffer.isValid()
        {
            Swag.require(.owns(buffer.id, .Buffer), "an acceleration structure reads an unknown buffer")
            .use(buffer.id, .Color, .AccelerationInput, "an acceleration structure build reads a buffer in another state")
        }
    }

    // Returns the acceleration structure named by `id`.
    mtd structure(id: u64)->*RecordedStructure
    {
        var index = 0_u64
        while index < .structures.count and .structures[index].id != id
        {
            index += 1
        }

        Swag.require(index < .structures.count, "no acceleration structure has this id")
        return ref .structures[index]
    }

    // Reports whether the pipeline `pipeline` is a compute pipeline.
    mtd const pipelineCompute(pipeline: Prism.PipelineHandle)->bool
    {
        for recorded in .pipelines where recorded.id == pipeline.id
        {
            return recorded.compute
        }

        return false
    }

    // Reports whether the pipeline `pipeline` draws from a mesh stage.
    mtd const pipelineMesh(pipeline: Prism.PipelineHandle)->bool
    {
        for recorded in .pipelines where recorded.id == pipeline.id
        {
            return recorded.mesh
        }

        return false
    }

    // Marks every submission of every queue complete.
    mtd completeAll()
    {
        for value, queue in .queueValues
        {
            Swag.atomicStore(ref .queueDone[queue], value)
        }
    }

    // Returns the bytes of the frame record that the first forward draw of `pass` reads.
    mtd const frameRecordOf(pass: RecordedSubmission)->Array!{u8}
    {
        var result: #returntype
        for command in pass.commands where command.kind == .SetPushConstants and command.dataSize >= #sizeof(Prism.Shading.ForwardPush)
        {
            let pushed = cast(*const Prism.Shading.ForwardPush, ref pass.uniforms[command.dataOffset])
            let entry  = .tables[cast(u32, Prism.DescriptorKind.Buffer)][pushed.frame]
            let bytes  = .contents[entry.id - 1].toSlice()
            result.add(bytes[entry.offset until entry.offset + #sizeof(Prism.Shading.FrameConstants)])
            return result
        }

        Swag.require(false, "the pass pushes no frame record")
        return result
    }

    // Returns the last submission whose pass draws into a target of `format`.
    mtd const lastPassInto(format: Prism.TextureFormat)->RecordedSubmission
    {
        for submission in .submissions.reversed()
        {
            let first = submission.commands[0]
            if first.kind == .BeginPass and .targetDescs[first.target.id - 1].format == format
            {
                return submission
            }
        }

        Swag.require(false, "no pass draws into a target of this format")
        return {}
    }

    // Returns the passes of the last frame: every submission from the last pass that clears a
    // 16-bit float target, the depth prepass of the renderer.
    mtd const framePasses()->Array!{RecordedSubmission}
    {
        var first = .submissions.count
        while first > 0
        {
            first -= 1
            let begin = .submissions[first].commands[0]
            if begin.kind == .BeginPass and
               not begin.keep and
               .targetDescs[begin.target.id - 1].format == .Rgba16Float
            {
                break
            }
        }

        var result: #returntype
        for index in first until .submissions.count
        {
            result.add(.submissions[index])
        }

        return result
    }

    // Returns the description of the sampler named by `id`.
    mtd const sampler(id: u64)->Prism.SamplerDesc
    {
        for samplerId, index in .samplerIds where samplerId == id
        {
            return .samplers[index]
        }

        Swag.require(false, "no sampler has this id")
        return {}
    }

    // Returns the pipeline named by `id`.
    mtd const pipeline(id: u64)->RecordedPipeline
    {
        for pipeline in .pipelines where pipeline.id == id
        {
            return pipeline
        }

        Swag.require(false, "no pipeline has this id")
        return {}
    }

    // Reports whether `id` names a live resource of `kind`.
    mtd const owns(id: u64, kind: RecordedKind)->bool => id != 0 and id <= .kinds.count and .kinds[id - 1] == kind

    // Forgets the live resource `id` of `kind`. As the device contract allows, the invalid id
    // zero is ignored.
    mtd remove(id: u64, kind: RecordedKind)
    {
        if id == 0
        {
            return
        }

        Swag.require(.owns(id, kind), "a resource the device does not own is destroyed")
        .kinds[id - 1] = .Free
    }

    // Returns the description of the texture named by `id`.
    mtd const texture(id: u64)->Prism.TextureDesc
    {
        for texture in .textures where texture.id == id
        {
            return texture.desc
        }

        Swag.require(false, "no texture has this id")
        return {}
    }

    // Requires `view` to name an existing level and face of a live texture, and returns its size.
    mtd const viewSize(view: Prism.TextureView)->(u32, u32)
    {
        Swag.require(.owns(view.texture.id, .Texture), "an unknown texture is viewed")
        let desc   = .texture(view.texture.id)
        let faces  = desc.dimension == .Cube ? 6_u32 : 1_u32
        let layers = desc.dimension == .Array2D ? desc.layers : (desc.dimension == .Texture3D ? Math.max(desc.depth >> view.level, 1) : 1)
        Swag.require(view.level < Math.max(desc.levels, 1) and view.face < faces and view.layer < layers, "a view names a missing level, face or layer")
        return (Math.max(desc.width >> view.level, 1), Math.max(desc.height >> view.level, 1))
    }

    // Returns the number of resources created and not destroyed.
    mtd const liveCount()->u64
    {
        var result = 0_u64
        for kind in .kinds where kind != .Free
        {
            result += 1
        }

        return result
    }
}

impl Prism.IDevice for RecordingDevice
{
    mtd impl features()->Prism.DeviceFeatures => .featureSet

    mtd impl memoryStatus()->Prism.DeviceMemory
    {
        if .memory.heapCount
        {
            return .memory
        }

        var result = Prism.DeviceMemory{heapCount: 1}
        result.heaps[0] = {size: 8 * 1024 * 1024 * 1024_u64, budget: 8 * 1024 * 1024 * 1024_u64, deviceLocal: true}
        return result
    }

    mtd impl createBuffer(desc: Prism.BufferDesc, data: [..] const u8)->Prism.BufferHandle fail
    {
        Swag.require(desc.size > 0 and data.count <= desc.size, "a buffer is smaller than its data")
        Swag.require(.featureSet.storageBuffers or not desc.usage.has(.Storage), "a storage buffer is created without storage buffers")
        if .bufferQuota == 0 or desc.size == .refusedBufferSize
        {
            if .bufferVulkanDenialHeaps
            {
                fail Gpu.Vulkan.ResultError{"the recording Vulkan heap is out of memory", result: .VK_ERROR_OUT_OF_DEVICE_MEMORY,
                                            memoryHeaps: .bufferVulkanDenialHeaps}
            }

            if .bufferBudgetDenial
            {
                fail Prism.GpuMemoryBudgetError{"the recording device is out of buffers"}
            }

            fail Swag.SystemError{"the recording device is out of buffers"}
        }

        .bufferQuota -= 1
        let id = .add(.Buffer)
        .contents.resize(id)
        .contents[id - 1].add(data)
        .contents[id - 1].resize(desc.size)
        .bufferDescs.resize(id)
        .bufferDescs[id - 1] = desc
        if desc.memory == .Readback
        {
            .states[id - 1].main = .CopyDest
        }

        return {id}
    }

    mtd impl mapBuffer(buffer: Prism.BufferHandle)->[..] u8 fail
    {
        Swag.require(.owns(buffer.id, .Buffer), "an unknown buffer is mapped")
        if .bufferDescs[buffer.id - 1].memory == .Device
        {
            fail Swag.SystemError{"a buffer of device memory cannot be mapped"}
        }

        return .contents[buffer.id - 1].toSlice()
    }

    mtd impl flushBuffer(buffer: Prism.BufferHandle, offset, size: u64) fail
    {
        Swag.require(.owns(buffer.id, .Buffer), "an unknown buffer is flushed")
        Swag.require(.bufferDescs[buffer.id - 1].memory == .Upload and offset + size <= .bufferDescs[buffer.id - 1].size, "the flushed range is not upload memory")
        .flushes += 1
        .lastFlush = {buffer.id, offset, size}
    }

    mtd impl writeBuffer(buffer: Prism.BufferHandle, offset: u64, data: [..] const u8) fail
    {
        Swag.require(.owns(buffer.id, .Buffer), "an unknown buffer is written")
        Swag.require(.bufferDescs[buffer.id - 1].memory == .Device and offset + data.count <= .bufferDescs[buffer.id - 1].size, "the written range is not device memory")
        if .refusedWriteSize and data.count == .refusedWriteSize
        {
            fail Prism.GpuMemoryBudgetError{}
        }

        let bytes = ref .contents[buffer.id - 1]
        if bytes.count < offset + data.count
        {
            bytes.resize(offset + data.count)
        }

        Memory.copy((unwrap bytes.buffer) + offset, data.buffer, data.count)
        .bufferWrites.add(RecordedBufferWrite{buffer.id, offset, data.count})
    }

    mtd impl writeBufferRanges(buffer: Prism.BufferHandle, writes: [..] const Prism.BufferWrite) fail
    {
        for write in writes
        {
            try .writeBuffer(buffer, write.offset, write.data)
        }
    }

    mtd impl invalidateBuffer(buffer: Prism.BufferHandle, offset, size: u64) fail
    {
        Swag.require(.owns(buffer.id, .Buffer), "an unknown buffer is invalidated")
        Swag.require(.bufferDescs[buffer.id - 1].memory == .Readback and offset + size <= .bufferDescs[buffer.id - 1].size, "the invalidated range is not readback memory")
        .invalidates += 1
    }

    mtd impl bufferAddress(buffer: Prism.BufferHandle)->u64
    {
        Swag.require(.owns(buffer.id, .Buffer), "the address of an unknown buffer is read")
        return .bufferDescs[buffer.id - 1].deviceAddress ? cast(u64, buffer.id) << 32 : 0
    }

    mtd impl createComputePipeline(given: Prism.ComputePipelineDesc)->Prism.PipelineHandle fail
    {
        let desc = try given.resolved()
        if .refusedCompute.count and desc.shaders.name == .refusedCompute
        {
            fail Swag.SystemError{"the recording device refused the requested compute pipeline"}
        }

        if not .featureSet.compute
        {
            fail Swag.SystemError{"the recording device has no compute"}
        }

        Swag.require(not desc.shaders.compute.isEmpty(), "a compute pipeline has no shader")
        let id       = .add(.Pipeline)
        var recorded = RecordedPipeline{id: id, compute: true}
        .pipelines.add(#move recorded)
        return {id}
    }

    mtd impl createTextureDescriptor(texture: Prism.TextureHandle)->Prism.Descriptor fail
    {
        Swag.require(.owns(texture.id, .Texture), "a descriptor names an unknown texture")
        return .addEntry(.Texture, {id: texture.id})
    }

    mtd impl createTargetDescriptor(target: Prism.TargetHandle)->Prism.Descriptor fail
    {
        Swag.require(.owns(target.id, .Target) and .targetDescs[target.id - 1].sampled, "a descriptor names a target that is not sampled")
        return .addEntry(.Texture, {id: target.id, target: true})
    }

    mtd impl createTargetColorDescriptor(target: Prism.TargetHandle, color: u32)->Prism.Descriptor fail
    {
        Swag.require(.owns(target.id, .Target) and .targetDescs[target.id - 1].sampled, "a descriptor names a target that is not sampled")
        Swag.require(color < .targetDescs[target.id - 1].colorCount, "a descriptor names a color image the target does not have")
        return .addEntry(.Texture, {id: target.id, target: true, level: color})
    }

    mtd impl createTargetDepthDescriptor(target: Prism.TargetHandle)->Prism.Descriptor fail
    {
        Swag.require(.owns(target.id, .Target) and .targetDescs[target.id - 1].sampledDepth, "a depth descriptor names a target without sampled depth")
        return .addEntry(.Texture, {id: target.id, target: true, depth: true})
    }

    mtd impl createStorageTextureDescriptor(texture: Prism.TextureHandle, level: u32)->Prism.Descriptor fail
    {
        if not .featureSet.storageTextures
        {
            fail Swag.SystemError{"the recording device has no storage textures"}
        }

        Swag.require(.owns(texture.id, .Texture), "a descriptor names an unknown texture")
        let desc = .texture(texture.id)
        Swag.require(desc.storage, "a storage descriptor names a texture created without storage")
        Swag.require(level < desc.levels, "a storage descriptor names a missing level")
        return .addEntry(.StorageTexture, {id: texture.id, level: level})
    }

    mtd impl createAccelerationStructureDescriptor(structure: Prism.AccelerationStructureHandle)->Prism.Descriptor fail
    {
        if not .featureSet.rayQuery
        {
            fail Swag.SystemError{"the recording device has no ray queries"}
        }

        Swag.require(.owns(structure.id, .AccelerationStructure), "a descriptor names an unknown acceleration structure")
        Swag.require(.structure(structure.id).level == .Top, "a descriptor names a bottom level")
        return .addEntry(.AccelerationStructure, {id: structure.id})
    }

    mtd impl createAccelerationStructure(desc: Prism.AccelerationStructureDesc)->Prism.AccelerationStructureHandle fail
    {
        if not .featureSet.rayQuery
        {
            fail Swag.SystemError{"the recording device has no ray queries"}
        }

        func requireInput(device: *RecordingDevice, buffer: Prism.BufferHandle)
        {
            Swag.require(device.owns(buffer.id, .Buffer), "an acceleration structure reads an unknown buffer")
            Swag.require(device.bufferDescs[buffer.id - 1].usage.has(.AccelerationInput), "an acceleration structure reads a buffer without the usage AccelerationInput")
        }

        var recorded = RecordedStructure{level: desc.level, instances: desc.instanceBuffer, maxInstances: desc.maxInstances, allowUpdate: desc.allowUpdate}
        if desc.level == .Bottom
        {
            Swag.require(desc.geometries.count > 0 and not desc.instanceBuffer.isValid(), "a bottom level has no geometry")
            for geometry in desc.geometries
            {
                requireInput(me, geometry.vertexBuffer)
                Swag.require(geometry.vertexCount > 0 and geometry.vertexStride >= 12, "a geometry has no vertices")
                if geometry.indexBuffer.isValid()
                {
                    requireInput(me, geometry.indexBuffer)
                    Swag.require(geometry.indexCount > 0 and geometry.indexCount % 3 == 0, "a geometry has no whole triangles")
                }

                recorded.geometries.add(geometry)
            }
        }
        else
        {
            Swag.require(desc.geometries.count == 0 and desc.maxInstances > 0, "a top level has no instances")
            requireInput(me, desc.instanceBuffer)
            Swag.require(desc.instanceOffset % 16 == 0, "the instances of a top level are not aligned on 16 bytes")
            Swag.require(desc.instanceOffset + cast(u64, desc.maxInstances) * #sizeof(Prism.AccelerationInstance) <= .bufferDescs[desc.instanceBuffer.id - 1].size, "the instances of a top level pass the end of their buffer")
        }

        recorded.id = .add(.AccelerationStructure)
        let id = recorded.id
        .structures.add(#move recorded)
        return {id}
    }

    mtd impl destroyAccelerationStructure(structure: Prism.AccelerationStructureHandle)
    {
        .remove(structure.id, .AccelerationStructure)
    }

    mtd impl accelerationStructureAddress(structure: Prism.AccelerationStructureHandle)->u64
    {
        Swag.require(.owns(structure.id, .AccelerationStructure), "the address of an unknown acceleration structure is read")
        return (cast(u64, structure.id) << 32) | 0x100
    }

    mtd impl createSamplerDescriptor(sampler: Prism.SamplerHandle)->Prism.Descriptor fail
    {
        Swag.require(.owns(sampler.id, .Sampler), "a descriptor names an unknown sampler")
        return .addEntry(.Sampler, {id: sampler.id})
    }

    mtd impl createBufferDescriptor(buffer: Prism.BufferHandle, offset, size: u64)->Prism.Descriptor fail
    {
        Swag.require(.owns(buffer.id, .Buffer), "a descriptor names an unknown buffer")
        Swag.require(offset + size <= .bufferDescs[buffer.id - 1].size, "a buffer descriptor reaches past its buffer")
        if not .featureSet.storageBuffers
        {
            fail Swag.SystemError{"the recording device has no storage buffers"}
        }

        return .addEntry(.Buffer, {id: buffer.id, offset: offset})
    }

    mtd impl destroyDescriptor(descriptor: Prism.Descriptor)
    {
        if not descriptor.isValid()
        {
            return
        }

        let table = .table(descriptor.kind)
        Swag.require(descriptor.index < table.count and table[descriptor.index].id, "a free descriptor is destroyed")
        table[descriptor.index] = {}
    }

    mtd impl createQueryPool(count: u32)->Prism.QueryPoolHandle fail
    {
        Swag.require(count > 0, "an empty query pool is created")
        let id = .add(.QueryPool)
        .queryValues.resize(id)
        let queries = ref .queryValues[id - 1]
        queries.clear()
        for _ in count
        {
            queries.add(QueryReset)
        }

        return {id}
    }

    mtd impl destroyQueryPool(pool: Prism.QueryPoolHandle)
    {
        .remove(pool.id, .QueryPool)
    }

    mtd impl readTimestamps(pool: Prism.QueryPoolHandle, first: u32, results: [..] u64) fail
    {
        Swag.require(.owns(pool.id, .QueryPool), "an unknown query pool is read")
        let queries = .queryValues[pool.id - 1]
        Swag.require(first + results.count <= queries.count, "the timestamps read leave the query pool")
        for ref result, index in results
        {
            Swag.require(queries[first + index] != QueryReset, "a timestamp is read before it is written")
            deref result = queries[first + index]
        }
    }

    mtd impl submit(desc: Prism.SubmitDesc)->Prism.SubmitTicket fail
    {
        if .batches.count >= .submissionQuota
        {
            fail Swag.SystemError{"recording device submission quota reached"}
        }

        let queue = cast(u32, desc.queue)
        var batch = RecordedBatch{queue: desc.queue, first: cast(u32, .submissions.count), count: cast(u32, desc.lists.count)}
        for wait in desc.waits
        {
            Swag.require(wait.value <= .queueValues[cast(u32, wait.queue)], "a submission waits for work never submitted")
            batch.waits.add(wait)
        }

        for list, index in desc.lists
        {
            let resumable = index + 1 < desc.lists.count and desc.lists[index + 1].isResumed()
            Swag.require(list.isSuspended() == resumable, "a suspended list is not followed by a resumed one in its submission")
            Swag.require(not list.isResumed() or index > 0, "a resumed list starts its submission")
            .record(list, desc.queue)
        }

        .queueValues[queue] += 1
        if not .holdQueues
        {
            Swag.atomicStore(ref .queueDone[queue], .queueValues[queue])
        }

        batch.ticket = {desc.queue, .queueValues[queue]}
        .batches.add(#move batch)
        if let afterSubmit = .afterSubmit
        {
            afterSubmit()
        }

        return {desc.queue, .queueValues[queue]}
    }

    mtd impl isComplete(ticket: Prism.SubmitTicket)->bool => ticket.value <= Swag.atomicLoad(ref .queueDone[cast(u32, ticket.queue)])

    mtd impl wait(ticket: Prism.SubmitTicket) fail
    {
        let queue = cast(u32, ticket.queue)
        Swag.require(ticket.value <= .queueValues[queue], "a wait names work never submitted")
        if not .isComplete(ticket)
        {
            .waited += 1
            Swag.atomicStore(ref .queueDone[queue], ticket.value)
        }
    }

    mtd impl destroyBuffer(buffer: Prism.BufferHandle)
    {
        .remove(buffer.id, .Buffer)
    }

    mtd impl createTexture(desc: Prism.TextureDesc, pixels: [..] const u8)->Prism.TextureHandle fail
    {
        if (desc.dimension == .Texture3D and not .featureSet.volumeTextures) or
           (desc.dimension == .Array2D and not .featureSet.arrayTextures) or
           (desc.storage and not .featureSet.storageTextures) or
           not .featureSet.samplesFormat(desc.format)
        {
            fail Swag.SystemError{"the recording device lacks a feature of the texture"}
        }

        if .textureDenials
        {
            .textureDenials -= 1
            fail Prism.GpuMemoryBudgetError{"the recording device is out of texture memory"}
        }

        if .textureQuota == 0
        {
            fail Prism.GpuMemoryBudgetError{"the recording device is out of texture memory"}
        }

        .textureQuota -= 1
        let images = cast(u64, desc.imageCount()) * (desc.dimension == .Texture3D ? desc.depth : 1)
        Swag.require(desc.depth > 0 and desc.layers > 0, "a texture has no slice or no layer")
        Swag.require(desc.dimension == .Texture3D or desc.depth == 1, "a texture that is not 3D has slices")
        Swag.require(desc.dimension == .Array2D or desc.layers == 1, "a texture that is not an array has layers")
        Swag.require(not desc.storage or desc.format.supportsStorage(), "a storage texture has a format shaders cannot store")
        Swag.require(desc.dimension != .Cube or desc.width == desc.height, "a cube has faces that are not square")
        Swag.require(not desc.format.isCompressed() or (not desc.renderable and desc.dimension != .Texture3D), "a block-compressed texture is renderable or 3D")

        // Levels are recorded resolved, as the device allocates them.
        var full = 1_u32
        while (Math.max(Math.max(desc.width, desc.height), desc.dimension == .Texture3D ? desc.depth : 1) >> full) != 0
        {
            full += 1
        }

        var resolved = desc
        resolved.levels = desc.levels ? Math.min(desc.levels, full) : (desc.mipmaps ? full : 1)

        // Texel formats give the first level of each image, block formats every level.
        var expected = desc.format.byteCount(desc.width, desc.height) * images
        if desc.format.isCompressed()
        {
            expected = 0
            for level in resolved.levels
            {
                expected += desc.format.byteCount(Math.max(desc.width >> level, 1), Math.max(desc.height >> level, 1)) * images
            }
        }

        Swag.require(pixels.count == 0 or pixels.count == expected, "texture pixels do not match the size")
        let id = .add(.Texture)
        .textures.add(RecordedTexture{id, resolved})
        return {id}
    }

    mtd impl writeTexture(view: Prism.TextureView, pixels: [..] const u8) fail
    {
        let (width, height) = .viewSize(view)
        Swag.require(pixels.count == .texture(view.texture.id).format.byteCount(width, height), "written pixels do not match the level")
        .writes.add(view)
    }

    mtd impl copyTextureLevels(source: Prism.TextureHandle, sourceLevel: u32, target: Prism.TextureHandle, targetLevel: u32, count: u32) fail
    {
        let from = .texture(source.id)
        let dest = .texture(target.id)
        Swag.require(from.format == dest.format and from.dimension == dest.dimension, "copied levels belong to textures of one format")
        for level in count
        {
            let (fromWidth, fromHeight) = .viewSize({source, sourceLevel + level, 0, 0})
            let (toWidth, toHeight)     = .viewSize({target, targetLevel + level, 0, 0})
            Swag.require(fromWidth == toWidth and fromHeight == toHeight, "a copied level has the same size in both textures")
        }
    }

    mtd impl readTextureTexels(view: Prism.TextureView)->Prism.TexelReadback fail
    {
        let format = .texture(view.texture.id).format
        if format.isCompressed()
        {
            fail Errors.BadParameterError{"a block-compressed texture cannot be read back"}
        }

        let (width, height)     = .viewSize(view)
        var result: #returntype = {width: width, height: height, format: format}
        result.bytes.resize(cast(u64, width) * height * format.bytesPerTexel())
        return result
    }

    mtd impl readTextureBytes(view: Prism.TextureView, bytes: *Array!{u8}) fail
    {
        let format = .texture(view.texture.id).format
        if format.isCompressed()
        {
            fail Errors.BadParameterError{"a block-compressed texture cannot be read back"}
        }

        let (width, height) = .viewSize(view)
        bytes.resize(bytes.count + cast(u64, width) * height * format.bytesPerTexel())
    }

    mtd impl createSampler(desc: Prism.SamplerDesc)->Prism.SamplerHandle fail
    {
        Swag.require(desc.maxAnisotropy >= 1, "a sampler has an anisotropy below one")
        .samplers.add(desc)
        let id = .add(.Sampler)
        .samplerIds.add(id)
        return {id}
    }

    mtd impl destroySampler(sampler: Prism.SamplerHandle)
    {
        .remove(sampler.id, .Sampler)
    }

    mtd impl destroyTexture(texture: Prism.TextureHandle)
    {
        .remove(texture.id, .Texture)
    }

    mtd impl createTarget(given: Prism.TargetDesc)->Prism.TargetHandle fail
    {
        let selection: Gpu.ITargetSelection = me
        let desc = try selection.selectTarget(given)
        Swag.require(desc.width > 0 and desc.height > 0, "an empty target is created")
        Swag.require(desc.colorCount > 0 and desc.colorCount <= Prism.MaxColorImages, "a target has no color image, or too many")
        if desc.colorCount > .featureSet.maxColorImages or (desc.sampledDepth and not .featureSet.sampledDepth)
        {
            fail Swag.SystemError{"the recording device lacks a feature of the target"}
        }

        Swag.require(not desc.sampledDepth or
                     desc.samples <= 1 or
                     (.featureSet.sampledDepthSamples & desc.samples) != 0,
                     "a target has a sampled depth image of a sample count the device does not read")
        Swag.require(not desc.resolve.isValid() or (.owns(desc.resolve.id, .Pipeline) and not .pipelineCompute(desc.resolve)),
                     "a target resolves its samples with no graphics pipeline")
        let id = .add(.Target)
        .targetDescs.resize(id)
        .targetDescs[id - 1] = desc
        .targetsCreated      += 1
        return {id}
    }

    mtd impl bufferMemory(desc: Prism.BufferDesc)->Prism.MemoryRequirements fail
    {
        Swag.require(desc.size > 0, "an empty buffer is measured")
        return {(desc.size + 255) & ~255_u64, 256, desc.memory == .Device}
    }

    mtd impl textureMemory(desc: Prism.TextureDesc)->Prism.MemoryRequirements fail
    {
        var full = 1_u32
        while (Math.max(Math.max(desc.width, desc.height), desc.dimension == .Texture3D ? desc.depth : 1) >> full) != 0
        {
            full += 1
        }

        let levels = desc.levels ? Math.min(desc.levels, full) : (desc.mipmaps ? full : 1)
        var bytes  = 0_u64
        for level in levels
        {
            let slices = desc.dimension == .Texture3D ? Math.max(desc.depth >> level, 1) : 1
            bytes += desc.format.byteCount(Math.max(desc.width >> level, 1), Math.max(desc.height >> level, 1)) * desc.imageCount() * slices
        }

        return {(bytes + 255) & ~255_u64, 256, true}
    }

    mtd impl targetMemory(desc: Prism.TargetDesc)->Prism.MemoryRequirements fail
    {
        let samples = cast(u64, Math.max(desc.samples, 1))
        var bytes   = cast(u64, desc.width) * desc.height * 4 * samples
        for color in desc.colorCount
        {
            let resolved = desc.colorFormat(color).byteCount(desc.width, desc.height)
            bytes += samples > 1 ? resolved * (samples + 1) : resolved
        }

        return {(bytes + 255) & ~255_u64, 256, true}
    }

    mtd impl createHeap(kind: Prism.HeapKind, size: u64)->Prism.HeapHandle fail
    {
        Swag.require(size > 0, "an empty heap is created")
        let id = .add(.Heap)
        .heaps.add(RecordedHeap{id, kind, size})
        return {id}
    }

    mtd impl destroyHeap(heap: Prism.HeapHandle)
    {
        .remove(heap.id, .Heap)
    }

    mtd impl placeBuffer(desc: Prism.BufferDesc, heap: Prism.HeapHandle, offset: u64)->Prism.BufferHandle fail
    {
        let requirements = try .bufferMemory(desc)
        let handle       = try .createBuffer(desc, [])
        .place(handle.id, heap, .Buffers, offset, requirements)
        return handle
    }

    mtd impl placeTexture(desc: Prism.TextureDesc, heap: Prism.HeapHandle, offset: u64)->Prism.TextureHandle fail
    {
        let requirements = try .textureMemory(desc)
        let handle       = try .createTexture(desc, [])
        .place(handle.id, heap, .Images, offset, requirements)
        return handle
    }

    mtd impl placeTarget(desc: Prism.TargetDesc, heap: Prism.HeapHandle, offset: u64)->Prism.TargetHandle fail
    {
        let requirements = try .targetMemory(desc)
        let handle       = try .createTarget(desc)
        .place(handle.id, heap, .Images, offset, requirements)
        return handle
    }

    mtd impl targetDesc(target: Prism.TargetHandle)->Prism.TargetDesc fail
    {
        if not .owns(target.id, .Target)
        {
            fail Swag.SystemError{"the recording device does not own this target"}
        }

        return .targetDescs[target.id - 1]
    }

    mtd impl destroyTarget(target: Prism.TargetHandle)
    {
        .remove(target.id, .Target)
    }

    mtd impl createPipeline(given: Prism.PipelineDesc)->Prism.PipelineHandle fail
    {
        let desc   = try given.resolved()
        let meshed = not desc.shaders.mesh.isEmpty()
        Swag.require((not desc.shaders.vertex.isEmpty() or meshed) and not desc.shaders.fragment.isEmpty(), "a pipeline has no shader")
        Swag.require(not meshed or (.featureSet.meshShaders and desc.shaders.vertex.isEmpty() and not desc.attributes.count), "a mesh pipeline is created without mesh shaders, or with a vertex stage")
        Swag.require(desc.attachments.noColor or (desc.attachments.colorCount > 0 and desc.attachments.colorCount <= .featureSet.maxColorImages),
                     "a pipeline draws into more color images than the device has")
        Swag.require(desc.pushConstantBytes <= .featureSet.maxPushConstantBytes, "a pipeline has too many push constants")
        .cullModes.add(desc.cullMode)
        let id       = .add(.Pipeline)
        var recorded = RecordedPipeline{id: id, cullMode: desc.cullMode, frontFace: desc.frontFace, depthTest: desc.depthTest,
                                        depthWrite: desc.depthWrite, blend: desc.blend, depthCompare: desc.depthCompare,
                                        depthBias: desc.depthBias, slopeBias: desc.slopeBias,
                                        dynamicDepthBias: desc.dynamicDepthBias, dynamicFrontFace: desc.dynamicFrontFace,
                                        colorWrite: desc.colorWrite, alphaToCoverage: desc.alphaToCoverage,
                                        fragment: String.from(desc.shaders.fragment.text), attachments: desc.attachments, mesh: meshed}
        .pipelines.add(#move recorded)
        return {id}
    }

    mtd impl destroyPipeline(pipeline: Prism.PipelineHandle)
    {
        .remove(pipeline.id, .Pipeline)
    }

    mtd impl readTargetTexels(target: Prism.TargetHandle)->Prism.TexelReadback fail
    {
        Swag.require(.owns(target.id, .Target), "an unknown target is read")
        let desc = .targetDescs[target.id - 1]
        var result: #returntype = {width: desc.width, height: desc.height, format: desc.format}
        result.bytes.resize(cast(u64, desc.width) * desc.height * desc.format.bytesPerTexel())
        return result
    }

    // Records the copy as a submission of the graphics queue, and fills the copied range with the
    // low byte of its ticket's value, so that a reader can tell which copy it reads.
    mtd impl copyTargetToBuffer(target: Prism.TargetHandle, buffer: Prism.BufferHandle, offset: u64)->Prism.SubmitTicket fail
    {
        Swag.require(.owns(target.id, .Target), "an unknown target is copied")
        Swag.require(.owns(buffer.id, .Buffer), "a target is copied into an unknown buffer")
        let desc  = .targetDescs[target.id - 1]
        let bytes = cast(u64, desc.width) * desc.height * desc.format.bytesPerTexel()
        if .bufferDescs[buffer.id - 1].memory != .Readback or offset + bytes > .bufferDescs[buffer.id - 1].size
        {
            fail Swag.SystemError{"the target does not fit in the readback memory of the buffer"}
        }

        let queue = cast(u32, Prism.QueueKind.Graphics)
        .queueValues[queue] += 1
        if not .holdQueues
        {
            Swag.atomicStore(ref .queueDone[queue], .queueValues[queue])
        }

        let ticket = Prism.SubmitTicket{.Graphics, .queueValues[queue]}
        Memory.set(.contents[buffer.id - 1].storage() + offset, cast(u8, ticket.value), bytes)
        .targetCopies.add(RecordedTargetCopy{target: target.id, buffer: buffer.id, offset: offset, ticket: ticket, submissions: cast(u32, .submissions.count)})
        return ticket
    }
}

impl Gpu.ITargetSelection for RecordingDevice
{
    mtd impl selectTarget(desc: Prism.TargetDesc)->Prism.TargetDesc fail
    {
        var result = desc
        if result.sampledDepth and .sampledDepthSampleLimit
        {
            result.samples = Math.min(result.samples, .sampledDepthSampleLimit)
            if result.samples == 1
            {
                result.resolve = {}
            }
        }

        return result
    }
}

impl Gpu.ISubmissionTicketValidation for RecordingDevice
{
    mtd impl ownsSubmissionTicket(ticket: SubmitTicket)->bool
    {
        let queue = cast(u32, ticket.queue)
        return queue < .queueValues.count and ticket.value <= .queueValues[queue]
    }
}
