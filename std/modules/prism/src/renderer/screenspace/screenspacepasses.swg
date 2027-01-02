#global internal

using Core, Core.Math

// Per-frame constants of the G-buffer pass that only it reads, which it copies into its frame record.
struct GBufferTemporal
{
    unjitteredViewProjection: Matrix4x4     // World to clip of this frame, without jitter.
    previousViewProjection:   Matrix4x4     // World to clip of the previous frame, without jitter.
}

// Writes the depth, the shading normal, the roughness and the motion of the opaque and masked
// draws into the G-buffer, for the screen-space passes (std.prism.023).
//
// The G-buffer is a target of its own, single-sampled whatever the scene color has, so that the
// screen-space passes read one sample per pixel: color image zero holds the octahedral normal in
// RG and the perceptual roughness in B (`Rgb10A2`), color image one the motion since the previous
// frame in texture units (`Rg16Float`), and its depth image is sampled. Motion comes from the
// previous transform of each instance, the previous view, and for skinned and morphed draws the
// previous frame's joints and weights, all without the jitter of the projection.
//
// When the frame culls occluded instances in two phases ([[GpuCulling]]), a `second` pass
// resumes the first after the second phase and draws the second lists of the buckets.
struct GBufferPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    Shading.FrameConstants
    temporal: GBufferTemporal
    gbuffer:  GraphResource
    second:   bool     // Whether it draws the second lists of the buckets alone.
}

impl GBufferPass
{
    // Returns the items of the pass: its draws, then the buckets of the instances culled on the
    // GPU; the buckets alone for the `second` pass.
    mtd const itemCount()->u32
    {
        let buckets = cast(u32, .renderer.gpuCulling.buckets.count)
        return .second ? buckets : cast(u32, .renderer.drawKeys.count) + buckets
    }
}

impl IRenderPass for GBufferPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        var frame = .frame
        frame.unjitteredViewProjection = columnsOf(.temporal.unjitteredViewProjection)
        frame.previousViewProjection   = columnsOf(.temporal.previousViewProjection)
        frame.previousTransforms       = [.renderer.previousTransforms.buffer.descriptor.index, 0, 0, 0]
        if .second
        {
            commands.resumePass(graph.target(.gbuffer))
            let record = graph.writeRecord(commands, frame)
            recordCulledDraws(.renderer, secondItems(ref .renderer.recordedDraws, items), .GBuffer, commands, record, second: true)
            commands.endPass()
            return
        }

        commands.beginPass(graph.target(.gbuffer), {0, 0, 0, 0})
        let record = graph.writeRecord(commands, frame)
        let draws  = ref .renderer.recordedDraws
        let keys   = cast(u32, draws.keys.count)
        let first  = Math.min(items.first, keys)
        recordDraws(.renderer, .world, draws.keys[first until Math.min(items.first + items.count, keys)], .GBuffer, commands, record, first)
        recordCulledDraws(.renderer, culledItems(draws, items), .GBuffer, commands, record)
        commands.endPass()
    }
}

// Which descriptor of a graph resource a [[ScreenDispatch]] writes into its push constants.
enum ScreenBindingKind
{
    Texture     // The sampled descriptor of a texture the graph created, or of a history image.
    Storage     // The storage descriptor of one level of a storage texture.
    Color       // The descriptor of one color image of a target declared with descriptors.
    Depth       // The descriptor of the depth image of a target declared with descriptors.
    Buffer      // The descriptor of a buffer the graph created.
}

// One descriptor that a [[ScreenDispatch]] learns during the execution of the graph.
struct ScreenBinding
{
    word:     u32     // Index of the 32-bit push constant word it fills.
    resource: GraphResource
    kind:     ScreenBindingKind
    index:    u32     // Level of a storage view, or color image of a target.
}

// Records one dispatch of a screen-space compute pass.
//
// Its push constants are prepared when the frame is declared, except the descriptors of the
// graph's resources, which exist only during the execution: each binding fills one word.
struct ScreenDispatch
{
    pipeline:     PipelineHandle
    constants:    [32] u32
    pushType:     maybe typeinfo     // Type of the push constants, to check what `bind` fills.
    bindings:     [16] ScreenBinding
    bindingCount: u32
    groupsX:      u32
    groupsY:      u32
    groupsZ:      u32 = 1     // Groups along a third axis, for a pass over a volume.
}

impl ScreenDispatch
{
    // Bytes of push constants of every screen-space compute pipeline.
    const PushConstantBytes = 128_u32

    // Returns a dispatch of `pipeline` over `width` by `height` texels, with the push constants
    // `constants`, in groups of eight by eight.
    func of!{T}(pipeline: PipelineHandle, constants: T, width, height: u32)->ScreenDispatch
    {
        Swag.assert(#sizeof(T) <= PushConstantBytes)
        var result = ScreenDispatch{pipeline: pipeline, groupsX: (width + 7) / 8, groupsY: (height + 7) / 8, pushType: #typeof(T)}
        Memory.copy(cast(*u8, ref result.constants), cast(*const u8, ref constants), #sizeof(T))
        return result
    }

    // Fills word `offset / 4` with the descriptor `kind` of `resource` when the pass records.
    //
    // A field that has the type of a resource, such as [[Shading.Sampled]], only takes a descriptor of this kind.
    mtd bind(offset: u64, resource: GraphResource, kind: ScreenBindingKind, index: u32 = 0)
    {
        Swag.require(.bindingCount < .bindings.count, "a pass has more resources than its dispatch can bind")
        Swag.assert(takesBinding(.pushType, offset, kind), "the field of the shader has the type of another resource")
        .bindings[.bindingCount] = {cast(u32, offset / 4), resource, kind, index}
        .bindingCount += 1
    }
}

// Returns whether the field at `offset` of the push constants of a shader can take a descriptor of `kind`. A number takes any.
func takesBinding(type: maybe typeinfo, offset: u64, kind: ScreenBindingKind)->bool
{
    if not type or type.kind != .Struct
    {
        return true
    }

    for ref field in (assume cast(*const Swag.TypeInfoStruct, type)).fields orelse []
    {
        let held = field.pointedType()
        if field.offset != offset or not held or held.kind != .Struct
        {
            continue
        }

        let fieldType = assume cast(*const Swag.TypeInfoStruct, held)
        if fieldType == #typeof(Shading.Sampled) or fieldType == #typeof(Shading.SampledVolume)
        {
            return kind == .Texture or kind == .Color or kind == .Depth
        }

        if isSameGeneric(fieldType, #typeof(Shading.Texels!{.Rgba16F})) or isSameGeneric(fieldType, #typeof(Shading.VolumeTexels!{.Rgba16F}))
        {
            return kind == .Storage
        }

        return kind == .Buffer and
               (isSameGeneric(fieldType, #typeof(Shading.Elements!{u32})) or
                isSameGeneric(fieldType, #typeof(Shading.ConstElements!{u32})))
    }

    return true
}

// Returns whether two structures come from the same generic one.
private func isSameGeneric(type: *const Swag.TypeInfoStruct, other: typeinfo)->bool
{
    let generic = (assume cast(*const Swag.TypeInfoStruct, other)).fromGeneric
    return type.fromGeneric and generic and type.fromGeneric.fullname == generic.fullname
}

impl IRenderPass for ScreenDispatch
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        for i in .bindingCount
        {
            let binding = .bindings[i]
            var descriptor: Descriptor
            switch binding.kind
            {
            case .Texture: descriptor = graph.textureDescriptor(binding.resource)
            case .Storage: descriptor = graph.storageDescriptor(binding.resource, binding.index)
            case .Color:   descriptor = graph.colorDescriptor(binding.resource, binding.index)
            case .Depth:   descriptor = graph.depthDescriptor(binding.resource)
            case .Buffer:  descriptor = graph.bufferDescriptor(binding.resource)
            }

            constants[binding.word] = descriptor.index
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(.groupsX, .groupsY, .groupsZ)
    }
}

// Draws one screen-space result over the display instead of the lit frame, as
// [[Prism.ScreenSpaceSettings.debugView]] asks.
struct ScreenDebugPass
{
    pipeline:  PipelineHandle
    display:   GraphResource
    source:    GraphResource
    kind:      ScreenBindingKind     // `Texture` for a history image, `Color` for a G-buffer image.
    color:     u32     // Color image of the G-buffer shown.
    background: Vector4
    constants:  Shading.DebugViewPush
}

impl IRenderPass for ScreenDebugPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.source = .kind == .Color ? graph.colorDescriptor(.source, .color).index : graph.textureDescriptor(.source).index
        commands.beginPass(graph.target(.display), .background)
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.draw(3)
        commands.endPass()
    }
}

// Writes the depth of the G-buffer into the depth image of a single-sampled scene color, in place
// of the depth prepass: the opaque and masked draws then draw their depth once, in the G-buffer,
// and the forward pass tests against the copy (std.prism.023).
struct ScreenDepthCopyPass
{
    pipeline: PipelineHandle
    gbuffer:  GraphResource
    color:    GraphResource     // Scene color whose depth it writes, which it clears.
}

impl IRenderPass for ScreenDepthCopyPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.color), {0, 0, 0, 0})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.DepthCopyPush{graph.depthDescriptor(.gbuffer).index})
        commands.draw(3)
        commands.endPass()
    }
}
