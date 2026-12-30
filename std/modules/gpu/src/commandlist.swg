#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Kind of one recorded command.
#[Swag.NoDoc]
enum CommandKind
{
    BeginPass
    EndPass
    SetPipeline
    SetVertexBuffer
    SetIndexBuffer
    Draw
    DrawIndexed
    BeginTexturePass
    GenerateMipmaps
    Barrier
    SetPushConstants
    Dispatch
    DispatchIndirect
    DrawIndirect
    DrawIndexedIndirect
    DrawIndexedIndirectCount
    CopyBuffer
    CopyBufferToTexture
    WriteTimestamp
    ResetQueries
    BeginDepthPass
    BuildAccelerationStructure
    DrawMeshTasks
    DrawMeshTasksIndirect
    DrawMeshTasksIndirectCount
    SetRegion
    SetScissor
}

// One recorded command; only the fields of its kind are meaningful.
#[Swag.NoDoc]
struct Command
{
    public readonly
    {
        kind:           CommandKind
        target:         TargetHandle
        pipeline:       PipelineHandle
        buffer:         BufferHandle
        texture:        TextureHandle
        indexFormat:    IndexFormat
        slot:           u32
        stride:         u32
        count:          u32
        first:          u32
        baseVertex:     s32
        offset:         u64
        dataOffset:     u64
        dataSize:       u64
        clearColor:     Vector4
        clearDepth:     f32
        level:          u32
        face:           u32
        keep:           bool             // Whether a pass keeps the content of its target instead of clearing it, or a build updates its structure.
        clearKeptDepth: bool             // Whether a pass keeps color and clears depth.
        destination:    BufferHandle     // Destination of a copy, or count buffer of an indirect draw with a count.
        size:           u64
        groups:         [3] u32
        pool:           QueryPoolHandle
        region:         PassRegion
        layer:          u32
        structure:      AccelerationStructureHandle
        instances:      u32     // Instances of an indexed draw; zero draws one.
        countOffset:    u64     // Byte of `destination` holding the draw count of an indirect draw with a count.
    }
}

// Records GPU work for [[Gpu.IDevice.submit]], independently of any backend.
//
// A list is plain data that names resources by handle and never calls the device, so any thread
// records one: a frame records its passes into separate lists from parallel jobs, and the device
// thread submits them in order. A backend translates a list when it is submitted: Vulkan and
// Direct3D 12 encode it into one native command buffer, and can encode several lists of one
// submission in parallel.
//
// Draws happen between [[Gpu.CommandList.beginPass]], or [[Gpu.CommandList.beginTexturePass]],
// and [[Gpu.CommandList.endPass]]; dispatches, copies and acceleration structure builds happen
// outside passes. Push constants are copied when recorded, so the source may change afterwards.
// A list can be submitted several times and recorded again after [[Gpu.CommandList.clear]].
//
// A list moves the resources it uses between states with [[Gpu.CommandList.barrier]], both those
// its commands name and those its shaders reach through the tables, and the device inserts no
// barrier for them; see [[Gpu.ResourceState]].
//
// One pass can span several consecutive lists of one submission, so that parallel jobs
// record and translate the parts of a pass of many draws. The list holding a part that another
// list continues declares [[Gpu.CommandList.declareSuspended]], the list continuing it
// [[Gpu.CommandList.declareResumed]]; a middle part declares both. Each part begins with the
// same begin command and ends with [[Gpu.CommandList.endPass]], and the device runs the parts as
// one pass: the begin clears once, a multisampled target resolves once at the end, and the draws
// keep their order. Nothing but state changes comes between the parts: a suspended list records no
// barrier, dispatch, copy, timestamp or other pass after the part it suspends, and a resumed list
// none before the part it resumes.
struct CommandList
{
    public passName: string = ""     // Graph pass recorded in this list, for GPU debug labels.
    public readonly commands: Array!{Command}
    data:            Array!{u8}              // Push constants of the `SetPushConstants` commands, which give their range.
    barrierData:     Array!{Barrier}         // Barriers of the `Barrier` commands, which give their range.
    viewData:        Array!{TextureView}     // Color images of the texture passes that draw into several, which give their range.
    resumed:         bool                    // Whether the first pass of the list continues the last pass of the previous list.
    suspended:       bool                    // Whether the next list continues the last pass of the list.
    builds:          u32                     // Acceleration structure builds and updates, which a backend checks in list order with the barriers.
    dispatchGroups:  [3] u32                 // Per-axis maxima across direct dispatches for submission validation.

    statisticsPool:  QueryPoolHandle
    statisticsIndex: u32
}

impl CommandList
{
    // Byte alignment of the push constants in `data`: that of a `vec4`, so readers copy them whole.
    internal const PushAlignment = 16_u64

    // Reports whether this list contains no recorded commands.
    mtd const isEmpty()->bool => .commands.isEmpty()

    // Commands and bytes a cleared list keeps room for whatever it last held.
    private const KeptCommands = 256_u64
    private const KeptBytes    = 16 * 1024_u64

    // Forgets every recorded command.
    //
    // A list recorded again and again keeps the memory it needs. It gives back what a much longer
    // recording left, four times what the last one used.
    mtd clear()
        where ends .commands
        where ends .data
        where ends .barrierData
        where ends .viewData
    {
        if .commands.capacity > Math.max(KeptCommands, .commands.count * 4)
        {
            .commands.free()
        }

        if .data.capacity > Math.max(KeptBytes, .data.count * 4)
        {
            .data.free()
        }

        .passName = ""
        .commands.clear()
        .data.clear()
        .barrierData.clear()
        .viewData.clear()
        .resumed        = false
        .suspended      = false
        .builds         = 0
        .dispatchGroups = [0, 0, 0]

        .statisticsPool  = {}
        .statisticsIndex = 0
    }

    // Declares that the first pass of the list continues the last pass of the previous list of the
    // submission, which declared [[Gpu.CommandList.declareSuspended]]. Its first pass begins with
    // the same command as the pass it continues.
    mtd declareResumed()
    {
        .resumed = true
    }

    // Declares that the next list of the submission, which declared
    // [[Gpu.CommandList.declareResumed]], continues the last pass of the list.
    mtd declareSuspended()
    {
        .suspended = true
    }

    // Reports whether the first pass of the list continues a pass of the previous list.
    mtd const isResumed()->bool => .resumed

    // Reports whether the next list continues the last pass of the list.
    mtd const isSuspended()->bool => .suspended

    // Records pipeline statistics for the list into a previously reset query.
    //
    // For a split list, counts work inside the resumed render pass section when present or the
    // suspended section otherwise. The custom resolve of a target ([[Gpu.TargetDesc]]) is not
    // counted when it follows the last pass of the list.
    // Create the pool for the list's queue with [[Gpu.IPipelineStatistics.createPipelineStatisticsPool]].
    mtd setPipelineStatisticsQuery(pool: QueryPoolHandle, index: u32)
    {
        .statisticsPool  = pool
        .statisticsIndex = index
    }

    // Returns the query this list writes. The zero pool means it records no pipeline statistics.
    mtd const pipelineStatisticsQuery()->struct {pool: QueryPoolHandle, index: u32}
    {
        return {.statisticsPool, .statisticsIndex}
    }

    // Returns the bytes addressed by the ranges of the list's push constant commands.
    mtd const pushConstantData()->[..] const u8 => .data.toSlice()

    // Returns the barriers of a `Barrier` command.
    #[Swag.NoDoc]
    mtd const barriersOf(command: Command)->[..] const Barrier => .barrierData.toSlice()[command.first until command.first + command.count]

    // Returns the color images of a `BeginTexturePass` command: several, or the one it names.
    #[Swag.NoDoc]
    mtd const viewsOf(command: Command)->[..] const TextureView
    {
        if command.count
        {
            return .viewData.toSlice()[command.first until command.first + command.count]
        }

        return .viewData.toSlice()[0 until 0]
    }

    // Starts drawing into `target` after clearing its color and depth.
    mtd beginPass(target: TargetHandle, clearColor: Vector4, clearDepth: f32 = 1)
        where ends .commands
    {
        .commands.add(Command{kind: .BeginPass, target: target, clearColor: clearColor, clearDepth: clearDepth})
    }

    // Starts drawing into `region` of a single-sample `target`, after clearing the color and depth
    // of that region; the rest of the target keeps what earlier passes left in it.
    //
    // The viewport covers the region, and draws are clipped to it, so that several views draw
    // into the tiles of one target.
    mtd beginRegionPass(target: TargetHandle, region: PassRegion, clearColor: Vector4, clearDepth: f32 = 1)
        where ends .commands
    {
        Swag.assert(region.width != 0 and region.height != 0, "a region pass draws into a region of at least one texel")
        .commands.add(Command{kind: .BeginPass, target: target, clearColor: clearColor, clearDepth: clearDepth, region: region})
    }

    // Starts drawing into `target`, keeping the color and depth earlier passes left in it.
    mtd resumePass(target: TargetHandle)
        where ends .commands
    {
        .commands.add(Command{kind: .BeginPass, target: target, keep: true})
    }

    // Starts drawing into `target`, keeping its color and clearing its depth to `clearDepth`.
    mtd resumePass(target: TargetHandle, clearDepth: f32)
        where ends .commands
    {
        .commands.add(Command{kind: .BeginPass, target: target, keep: true, clearKeptDepth: true, clearDepth: clearDepth})
    }

    // Finishes the pass started by the last [[Gpu.CommandList.beginPass]],
    // [[Gpu.CommandList.resumePass]] or [[Gpu.CommandList.beginTexturePass]].
    mtd endPass()
        where ends .commands
    {
        .commands.add(Command{kind: .EndPass})
    }

    // Selects the graphics pipeline of following draws, or the compute pipeline of following
    // dispatches.
    mtd setPipeline(pipeline: PipelineHandle)
        where ends .commands
    {
        .commands.add(Command{kind: .SetPipeline, pipeline: pipeline})
    }

    public mtd setMaterialPipeline(pipeline: PipelineHandle, mirrored: bool)
        where ends .commands
    {
        .commands.add(Command{kind: .SetPipeline, pipeline: pipeline, slot: cast(u32, mirrored)})
    }

    // Binds `buffer` to vertex buffer `slot`, with `stride` bytes between vertices.
    mtd setVertexBuffer(slot: u32, buffer: BufferHandle, stride: u32, offset: u64 = 0)
        where ends .commands
    {
        .commands.add(Command{kind: .SetVertexBuffer, slot: slot, buffer: buffer, stride: stride, offset: offset})
    }

    // Binds the index buffer of following indexed draws.
    mtd setIndexBuffer(buffer: BufferHandle, format: IndexFormat, offset: u64 = 0)
        where ends .commands
    {
        .commands.add(Command{kind: .SetIndexBuffer, buffer: buffer, indexFormat: format, offset: offset})
    }

    // Copies `value` into the push constants of following draws and dispatches.
    //
    // `T` is at most the `pushConstantBytes` of the pipeline, and follows the std430 layout of the
    // shader's push constant block. Descriptor indices among them are `u32` values.
    mtd setPushConstants!{T}(value: T)
        where ends .commands
        where ends .data
    {
        let dataOffset = .copyData(value)
        .commands.add(Command{kind: .SetPushConstants, dataOffset: dataOffset, dataSize: #sizeof(T)})
    }

    // Draws `vertexCount` vertices as triangles, starting at vertex `first`.
    //
    // A pipeline without vertex attributes draws from no buffer: its vertex shader builds each
    // vertex from its index, as a full-screen pass does.
    mtd draw(vertexCount: u32, first: u32 = 0)
        where ends .commands
    {
        .commands.add(Command{kind: .Draw, count: vertexCount, first: first})
    }

    // Draws `indexCount` indices as triangles, starting at index `first`, `instances` times.
    //
    // The vertex stage tells the instances apart by `gl_InstanceIndex`, from zero.
    mtd drawIndexed(indexCount: u32, first: u32 = 0, baseVertex: s32 = 0, instances: u32 = 1)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawIndexed, count: indexCount, first: first, baseVertex: baseVertex, instances: instances})
    }
}

impl CommandList
{
    // Starts drawing into one level of one face of a renderable texture, after clearing it.
    //
    // The pass has no depth image, and the viewport covers the whole level. Draws of the pass
    // must not sample the texture they draw into.
    mtd beginTexturePass(view: TextureView, clearColor: Vector4)
        where ends .commands
    {
        .commands.add(Command{kind: .BeginTexturePass, texture: view.texture, level: view.level, face: view.face, layer: view.layer, clearColor: clearColor})
    }

    // Starts a depth-free pass that keeps the color previously stored in `view`.
    //
    // The view must be in `.ColorTarget` state. The viewport covers the whole level.
    // The pass is independent of any previous pass. Its draws must not sample this texture.
    mtd resumeTexturePass(view: TextureView)
        where ends .commands
    {
        .commands.add(Command{kind: .BeginTexturePass, texture: view.texture, level: view.level, face: view.face, layer: view.layer, keep: true})
    }

    // Starts drawing into several color images at once, after clearing each to `clearColor`.
    //
    // Fragment output `i` goes to `views[i]`; the views name renderable textures of one size, at
    // most [[Gpu.DeviceFeatures.maxColorImages]] of them, and the pipelines of the pass state
    // their formats in [[Gpu.AttachmentLayout]]. If `depthTarget` is valid, its single-sample
    // depth image of the same size is loaded for read-only depth tests. Otherwise the pass has
    // no depth image.
    mtd beginTexturePass(views: [..] const TextureView, clearColor: Vector4, depthTarget: TargetHandle = {})
        where ends .commands
        where ends .viewData
    {
        Swag.assert(views.count > 0 and views.count <= MaxColorImages, "a texture pass draws into one to four color images")
        let view = views[0]
        .commands.add(Command{kind: .BeginTexturePass, target: depthTarget, texture: view.texture, level: view.level, face: view.face, layer: view.layer,
                              clearColor: clearColor, first: cast(u32, .viewData.count), count: cast(u32, views.count)})
        .viewData.add(views)
    }

    // Starts drawing depth only into `region` of one level of a renderable `Depth32Float`
    // texture, after clearing that region to `clearDepth`, or keeping its depths with `keep`.
    //
    // The pass has no color image. Draws are clipped to the region, which a shadow atlas uses to
    // draw several views into one texture; their pipelines state an attachment layout without
    // color.
    mtd beginDepthPass(view: TextureView, region: PassRegion = {}, clearDepth: f32 = 1, keep = false)
        where ends .commands
    {
        .commands.add(Command{kind: .BeginDepthPass, texture: view.texture, level: view.level, face: view.face, layer: view.layer, region: region, clearDepth: clearDepth, keep: keep})
    }

    public mtd beginShadowDepthPass(view: TextureView, region: PassRegion, bias: Vector2, keep = false)
        where ends .commands
        where ends .data
    {
        .beginDepthPass(view, region, keep: keep)
        let command = .commands.backPtr()
        command.dataOffset = .copyData(bias)
        command.dataSize   = #sizeof(Vector2)
    }

    // Bounds the draws that follow, inside a pass, to `region` of its target: the viewport and
    // the scissor, as the region of a depth pass sets them. The depths outside it are untouched,
    // so one pass can draw several tiles of its target in turn.
    mtd setRegion(region: PassRegion)
        where ends .commands
    {
        .commands.add(Command{kind: .SetRegion, region: region})
    }

    // Clips following draws to `region` in target pixels without changing the viewport.
    //
    // Only valid within a pass. The rectangle is intersected with the pass's render area.
    // An empty rectangle suppresses all color and depth writes. The next pass restores its own scissor.
    mtd setScissor(region: PassRegion)
        where ends .commands
    {
        .commands.add(Command{kind: .SetScissor, region: region})
    }

    // Rebuilds every mip level of `texture` below the first by downsampling the first.
    //
    // Recorded outside a pass, after the passes that draw the first level.
    mtd generateMipmaps(texture: TextureHandle)
        where ends .commands
    {
        .commands.add(Command{kind: .GenerateMipmaps, texture: texture})
    }
}

impl CommandList
{
    // Moves a resource between states, as [[Gpu.Barrier]] describes.
    //
    // Recorded outside a pass. Consecutive barriers are kept together, so that a backend issues
    // them as one batch.
    mtd barrier(barrier: Barrier)
        where ends .barrierData
        where ends .commands
    {
        .extendBarrierBatch(1)
        .barrierData.add(barrier)
    }

    // Records every barrier of `barriers` in one batch. Set `separate` when this batch
    // must follow the preceding barriers, such as a state change after an ownership acquire.
    mtd barriers(barriers: [..] const Barrier, separate = false)
        where ends .barrierData
        where ends .commands
    {
        if not barriers.count
        {
            return
        }

        .extendBarrierBatch(cast(u32, barriers.count), separate)
        .barrierData.add(barriers)
    }

    // Starts a new batch for a transition that depends on one in the preceding batch.
    internal mtd separateBarrier(barrier: Barrier)
        where ends .barrierData
        where ends .commands
    {
        .extendBarrierBatch(1, true)
        .barrierData.add(barrier)
    }

    private mtd extendBarrierBatch(count: u32, separate = false)
    {
        if not separate and .commands.count and .commands.backPtr().kind == .Barrier
        {
            .commands.backPtr().count += count
        }
        else
        {
            .commands.add(Command{kind: .Barrier, first: cast(u32, .barrierData.count), count: count})
        }
    }

    // Runs the compute pipeline bound by [[Gpu.CommandList.setPipeline]] on a grid of
    // `groupsX` by `groupsY` by `groupsZ` work groups.
    //
    // Recorded outside a pass. Submission fails when a count exceeds [[Gpu.DeviceFeatures.maxDispatchGroups]].
    mtd dispatch(groupsX: u32, groupsY: u32 = 1, groupsZ: u32 = 1)
        where ends .commands
    {
        let groups: [3] u32 = [groupsX, groupsY, groupsZ]
        for group, axis in groups
        {
            .dispatchGroups[axis] = Math.max(.dispatchGroups[axis], group)
        }

        .commands.add(Command{kind: .Dispatch, groups: groups})
    }

    // Runs the bound compute pipeline, made from `shader`, on enough work groups to cover `width` by
    // `height` by `depth` invocations, such as one per pixel of an image.
    //
    // `shader` is what `Swag.shaderOf` returns, and gives the size of a work group. The last groups pass
    // the edges when that size does not divide the others, so the shader skips the invocations outside.
    // Recorded outside a pass.
    mtd dispatchInvocations(shader: *const Swag.ShaderCode, width: u32, height: u32 = 1, depth: u32 = 1)
        where ends .commands
    {
        let size = shader.workgroup
        Swag.require(shader.stage == .Compute and size[0] and size[1] and size[2], "a dispatch needs a compute shader with nonzero workgroup sizes")
        let groups = computeGroups([width, height, depth], size)
        .dispatch(groups[0], groups[1], groups[2])
    }

    // Runs the bound compute pipeline on the grid whose three `u32` sizes are at byte `offset` of
    // `buffer`, in the `IndirectArgument` state. The producer must keep those counts within
    // [[Gpu.DeviceFeatures.maxDispatchGroups]].
    mtd dispatchIndirect(buffer: BufferHandle, offset: u64 = 0)
        where ends .commands
    {
        .commands.add(Command{kind: .DispatchIndirect, buffer: buffer, offset: offset})
    }

    // Draws `drawCount` times from the arguments at byte `offset` of `buffer`, `stride` bytes apart.
    //
    // Each argument record holds four `u32`: vertex count, instance count, first vertex and first
    // instance, the layout of Vulkan and Direct3D 12. The buffer is in the
    // `IndirectArgument` state.
    mtd drawIndirect(buffer: BufferHandle, offset: u64, drawCount: u32, stride: u32 = 16)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawIndirect, buffer: buffer, offset: offset, count: drawCount, stride: stride})
    }

    // Draws indexed triangles `drawCount` times from the arguments at byte `offset` of `buffer`.
    //
    // Each argument record holds five 32-bit values: index count, instance count, first index,
    // vertex offset as `s32`, and first instance.
    mtd drawIndexedIndirect(buffer: BufferHandle, offset: u64, drawCount: u32, stride: u32 = 20)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawIndexedIndirect, buffer: buffer, offset: offset, count: drawCount, stride: stride})
    }

    // Runs the task stage of the bound mesh pipeline, or its mesh stage when it has none, on a
    // grid of `groupsX` by `groupsY` by `groupsZ` work groups.
    //
    // Recorded inside a pass, on a device with [[Gpu.DeviceFeatures.meshShaders]]; each size is
    // at most [[Gpu.DeviceFeatures.maxMeshTaskGroups]] along X.
    mtd drawMeshTasks(groupsX: u32, groupsY: u32 = 1, groupsZ: u32 = 1)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawMeshTasks, groups: [groupsX, groupsY, groupsZ]})
    }

    // Runs the bound mesh pipeline `drawCount` times, on the grids whose three `u32` sizes are at
    // byte `offset` of `buffer`, `stride` bytes apart.
    //
    // The buffer is in the `IndirectArgument` state.
    mtd drawMeshTasksIndirect(buffer: BufferHandle, offset: u64, drawCount: u32, stride: u32 = 12)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawMeshTasksIndirect, buffer: buffer, offset: offset, count: drawCount, stride: stride})
    }

    // Runs the bound mesh pipeline as [[Gpu.CommandList.drawMeshTasksIndirect]] does, as many
    // times as the `u32` at byte `countOffset` of `countBuffer` says, at most `maxDrawCount`.
    //
    // Both buffers are in the `IndirectArgument` state.
    mtd drawMeshTasksIndirectCount(buffer: BufferHandle, offset: u64, countBuffer: BufferHandle, countOffset: u64, maxDrawCount: u32, stride: u32 = 12)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawMeshTasksIndirectCount, buffer: buffer, offset: offset, destination: countBuffer, countOffset: countOffset, count: maxDrawCount, stride: stride})
    }

    // Draws indexed triangles from the arguments at byte `offset` of `buffer`, as many times as the
    // `u32` at byte `countOffset` of `countBuffer` says, at most `maxDrawCount`.
    //
    // The argument records are those of [[Gpu.CommandList.drawIndexedIndirect]]. Both buffers
    // are in the `IndirectArgument` state. Needs [[Gpu.DeviceFeatures.indirectCount]].
    mtd drawIndexedIndirectCount(buffer: BufferHandle, offset: u64, countBuffer: BufferHandle, countOffset: u64, maxDrawCount: u32, stride: u32 = 20)
        where ends .commands
    {
        .commands.add(Command{kind: .DrawIndexedIndirectCount, buffer: buffer, offset: offset, destination: countBuffer, countOffset: countOffset, count: maxDrawCount, stride: stride})
    }

    // Copies `size` bytes from byte `sourceOffset` of `source` to byte `destinationOffset` of
    // `destination`.
    //
    // Recorded outside a pass. The ranges must not overlap when both buffers are the same.
    mtd copyBuffer(source: BufferHandle, sourceOffset: u64, destination: BufferHandle, destinationOffset, size: u64)
        where ends .commands
    {
        .commands.add(Command{kind: .CopyBuffer, buffer: source, offset: sourceOffset, destination: destination, dataOffset: destinationOffset, size: size})
    }

    // Copies tightly packed rows from byte `sourceOffset` of `source` into one level of one face of
    // a texture, first row at the top.
    //
    // Recorded outside a pass. The bytes follow the texel layout of the texture's format, as
    // [[Gpu.IDevice.writeTexture]] takes them, and `sourceOffset` is a multiple of 16.
    mtd copyBufferToTexture(source: BufferHandle, sourceOffset: u64, view: TextureView)
        where ends .commands
    {
        .commands.add(Command{kind: .CopyBufferToTexture, buffer: source, offset: sourceOffset, texture: view.texture, level: view.level, face: view.face, layer: view.layer})
    }

    // Copies tightly packed texel rows into a rectangle of an uncompressed color texture view.
    //
    // The rectangle is positive and fits the view. Record outside a pass, with `source` in
    // `.CopySource` and the view in `.CopyDest`. The source offset is a multiple of 16.
    mtd copyBufferToTextureRegion(source: BufferHandle, sourceOffset: u64, view: TextureView, region: PassRegion)
        where ends .commands
    {
        Swag.assert(region.width > 0 and region.height > 0, "a texture copy needs a positive region")
        .commands.add(Command{
            kind: .CopyBufferToTexture, buffer: source, offset: sourceOffset, texture: view.texture,
            level: view.level, face: view.face, layer: view.layer, region: region})
    }

    // Writes the GPU time into query `index` of `pool` once every earlier command has run.
    //
    // Read it with [[Gpu.IDevice.readTimestamps]] after the submission is complete.
    mtd writeTimestamp(pool: QueryPoolHandle, index: u32)
        where ends .commands
    {
        .commands.add(Command{kind: .WriteTimestamp, pool: pool, first: index})
    }

    // Builds `structure` from the geometries or the instances its description names.
    //
    // Recorded outside a pass. The structure is in the `AccelerationWrite` state, and the buffers
    // it reads in `AccelerationInput`; a top level reads its bottom levels in `AccelerationRead`.
    // A top level builds from its first `instanceCount` instances, zero for its `maxInstances`.
    mtd buildAccelerationStructure(structure: AccelerationStructureHandle, instanceCount: u32 = 0)
        where ends .commands
    {
        .commands.add(Command{kind: .BuildAccelerationStructure, structure: structure, count: instanceCount})
        .builds += 1
    }

    // Refits `structure`, created with `allowUpdate` and built once, to the new content of the
    // buffers it reads, keeping its triangles or its instance count.
    //
    // Recorded outside a pass, in the states of [[Gpu.CommandList.buildAccelerationStructure]].
    mtd updateAccelerationStructure(structure: AccelerationStructureHandle, instanceCount: u32 = 0)
        where ends .commands
    {
        .commands.add(Command{kind: .BuildAccelerationStructure, structure: structure, count: instanceCount, keep: true})
        .builds += 1
    }

    // Clears `count` queries of `pool` from `first` before they are written again.
    //
    // Vulkan needs a query reset before each reuse; other devices do nothing.
    mtd resetQueries(pool: QueryPoolHandle, first, count: u32)
        where ends .commands
    {
        .commands.add(Command{kind: .ResetQueries, pool: pool, first: first, count: count})
    }
}

private impl CommandList
{
    // Copies `value` into `data` at the next push constant alignment, and returns its offset.
    mtd copyData!{T}(value: T)->u64
        where ends .data
    {
        let dataOffset = (.data.count + PushAlignment - 1) & ~(PushAlignment - 1)
        .data.resize(dataOffset + #sizeof(T))
        #[Swag.Trusted("The resize above leaves room for the bytes of the value, which are only copied")]
        {
            Memory.copy(.data.storage() + dataOffset, cast(*const u8, ref value), #sizeof(T))
        }

        return dataOffset
    }
}

internal func textureCopyArea(format: TextureFormat, width, height: u32, region: PassRegion, offset, capacity: u64)->struct {area: PassRegion, bytes: u64} fail
{
    var area = region
    if not area.width and not area.height
    {
        area = {0, 0, width, height}
    }
    else if not area.width or
            not area.height or
            format.isCompressed() or
            format == .Depth32Float or
            cast(u64, area.x) + area.width > width or
            cast(u64, area.y) + area.height > height or
            offset % 16
    {
        fail Errors.BadParameterError{"a texture copy region or source alignment is invalid"}
    }

    let bytes = format.byteCount(area.width, area.height)
    if offset > capacity or bytes > capacity - offset
    {
        fail Errors.BadParameterError{"a copy to a texture reads past its buffer"}
    }

    return {area, bytes}
}
