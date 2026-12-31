#global public

using Core, Core.Math

private var g_OverlayDeclaration: Swag.AtomicValue!{u64}

// What an overlay knows of the frame it draws into.
struct OverlayContext
{
    public
    {
        viewProjection:        Matrix4x4            // World to clip space, for row vectors, jittered as the scene draws.
        inverseViewProjection: Matrix4x4            // Clip to world space, for row vectors.
        outputViewProjection:  Matrix4x4            // World to clip space without jitter, for output and screen draws.
        eye:                   Vector3              // Camera position in world space.
        nearPlane:             f32                  // Distance of the near clip plane from the camera.
        farPlane:              f32                  // Far clip distance, or the effects distance of an infinite projection.
        exposure:              f32                  // Exposure scale the scene color is stored with.
        width:                 u32                  // Width of the scene color, at the render size, in pixels.
        height:                u32                  // Height of the scene color, at the render size, in pixels.
        sceneAttachments:      AttachmentLayout     // Format and samples of the scene color and depth that draw passes keep.
        outputWidth:           u32                  // Width of the output color and of the display, in pixels.
        outputHeight:          u32                  // Height of the output color and of the display, in pixels.
        frameSlot:             u32                  // Slot of the frame among those in flight, below `framesInFlight`.
        framesInFlight:        u32                  // Frames the GPU may still be running; at least one.
        frameIndex:            u64                  // Frames rendered before this one.
    }
}

impl OverlayContext
{
    // Reports whether the view keeps sizes at every depth.
    mtd const isOrthographic()->bool => .viewProjection.m[0, 3] == 0 and .viewProjection.m[1, 3] == 0 and .viewProjection.m[2, 3] == 0

    // Reports whether the projection has no far clipping plane.
    mtd const hasInfiniteFarPlane()->bool
    {
        let m = .viewProjection.m
        return m[0, 3] == m[0, 2] and m[1, 3] == m[1, 2] and m[2, 3] == m[2, 2] and m[3, 3] > m[3, 2]
    }
}

// Adds draws to the scene or draws directly into the final display.
//
// Overlays are what a caller adds to a frame without the renderer knowing what they are: editor
// grids, gizmos, debug geometry. Each overlay declares its own passes in the frame's render graph
// through an [[Prism.OverlayGraph]], with the textures they sample and the buffers they read or
// write. The graph orders them, places their barriers and records them in parallel with the other passes. A
// [[Prism.Renderer]] declares them after the forward pass, overlay after overlay in the order
// given.
//
// A frame has three stages, at two sizes ([[Prism.ResolutionSettings]]), and an overlay draws in
// the one its content belongs to:
//
// - Draw passes declared with [[Prism.OverlayGraph.addDraw]] keep the multisampled scene color
//   and depth at the render size, with the jittered projection of the scene: what they draw is
//   upscaled, anti-aliased and lit like the scene. Their colors go through the frame's exposure
//   and tone mapping. Multiply linear radiance by [[Prism.OverlayContext.exposure]] and write it
//   premultiplied by alpha, which the output pass reads as coverage.
// - Passes declared with [[Prism.OverlayGraph.addOutputDraw]] draw after the upscale, into the
//   single-sampled `Rgba16Float` output color of the output size, before post-processing and tone
//   mapping, with depth cleared to 1 before the first of them: linear light that must stay sharp
//   at the output size, such as world-space markers or lens elements, drawn with
//   [[Prism.OverlayContext.outputViewProjection]].
// - Passes declared with [[Prism.OverlayGraph.addScreenDraw]] draw after the frame's output and
//   debug views, into the final display color of the output size: the HUD.
//
// A frame without overlays declares no overlay pass.
//
// `declare` and `release` run on the thread that owns the device. Per-frame data an overlay writes
// for the GPU, such as a region of an upload buffer, is indexed by
// [[Prism.OverlayContext.frameSlot]]: when `declare` is called, the GPU has finished the last frame
// that used the same slot, so that data can be written again without waiting.
interface IRenderOverlay
{
    // Creates or updates what the overlay draws with, then declares its passes in `graph`.
    //
    // Fails, failing the frame, when the device cannot create a resource.
    mtd declare(device: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail

    // Releases what the overlay created on `device`.
    mtd release(device: IDevice)
}

// Records the GPU work of one pass an overlay declared in an [[Prism.OverlayGraph]].
//
// Passes are recorded by parallel jobs: `record` may run on a worker thread at the same time as
// the other passes of the frame, so it reads what `declare` prepared and writes only `commands`.
// The graph has already recorded the barriers for the resources the pass declared.
interface IOverlayRecorder
{
    // Records the pass into `commands`. A draw pass records with its target already open.
    mtd record(commands: *CommandList)
        where ends commands.commands
}

// Names a pass for the duration of the overlay's call to [[Prism.IRenderOverlay.declare]].
struct OverlayPass
{
    id:          GraphPass
    output:      u32     // One more than the index of an output draw, zero for another pass.
    screen:      u32     // One more than the index of a screen draw, zero for another pass.
    declaration: u64
}

// Names a buffer imported for one call to [[Prism.IRenderOverlay.declare]].
struct OverlayBuffer
{
    id: GraphResource

    internal declaration: u64
}

// Names a sampled texture imported for one call to [[Prism.IRenderOverlay.declare]].
struct OverlayTexture
{
    id: GraphResource

    internal declaration: u64
}

// Associates a shader's bindless descriptor with a resource declared by the overlay.
struct OverlayShaderBinding
{
    internal resource:    GraphResource
    internal declaration: u64
    internal descriptor:  Descriptor
}

impl OverlayShaderBinding
{
    // Associates a storage-buffer descriptor with the buffer it views.
    func forBuffer(buffer: OverlayBuffer, descriptor: Descriptor)->OverlayShaderBinding
        => {buffer.id, buffer.declaration, descriptor}

    // Associates a sampled descriptor with the texture it views.
    func forTexture(texture: OverlayTexture, descriptor: Descriptor)->OverlayShaderBinding
        => {texture.id, texture.declaration, descriptor}
}

// How a pass of an overlay uses a buffer it declared.
enum OverlayBufferUsage
{
    StorageRead          // Read as storage, such as records that vertices pull.
    StorageWrite         // Read and written as storage, such as what a compute pass culls.
    IndirectArgument     // Read as the arguments of indirect draws or dispatches.
    VertexInput          // Read as vertex attributes or indices.
    UniformRead          // Read as constants.
}

private enum OverlayAccessFault
{
    None
    PassOrder
    UndeclaredBuffer
    UndeclaredTexture
    ForeignBuffer
    ForeignTexture
    ForeignPass
}

// The part of a frame's render graph where overlays declare their passes.
//
// The graph lives for one call to [[Prism.IRenderOverlay.declare]] of each overlay. Accesses of a
// pass are declared right after the pass, before the next pass of any stage. Accesses must
// name a pass from the current call and a buffer or texture declared in this graph. An invalid
// access fails the frame before it records the overlay's commands.
#[Swag.NoCopy]
struct OverlayGraph
{
    graph:            *RenderGraph
    color:            GraphResource     // The scene color and depth draw passes keep.
    recorders:        *Array!{OverlayRecorder}
    output:           *OverlayLatePasses     // Draws into the output color, after the upscale.
    screen:           *OverlayLatePasses     // Draws into the display, after the output pass.
    clearScene:       bool
    lastPass:         OverlayPass
    invalidAccess:    OverlayPass
    accessFault:      OverlayAccessFault
    declaration:      u64
}

impl OverlayGraph
{
    // Declares the caller's `buffer`, which enters and leaves the frame readable by every stage.
    //
    // Repeated declarations of the same handle refer to one shared resource in the graph.
    mtd importBuffer(name: string, buffer: BufferHandle)->OverlayBuffer
        where ends any RenderGraph.resources
        where ends any RenderGraph.imports
    {
        return {id: .graph.importBuffer(name, buffer), declaration: .declarationId()}
    }

    // Declares a caller's buffer after the submission named by `ready`. The buffer enters and
    // leaves the frame in `state`. Repeated declarations share the same state and ticket.
    //
    // A producer on another queue must release the whole buffer to graphics with `state` on
    // both sides of the release barrier. The graph waits on `ready` and acquires the buffer
    // in `state` before the first live use.
    // A zero ticket adds no dependency. To accept a pending ticket, the device must offer
    // [[Gpu.ISubmissionTicketValidation]] or [[Gpu.ISubmissionTicketPolling]]. A device that
    // only reports completion accepts tickets it already reports complete.
    // Keep the buffer alive until the frame's last use on graphics.
    //
    // With `returnToProducer`, give a nonzero producer ticket and a defined state. After
    // all live uses, graphics releases the whole buffer to `ready.queue` in `state`.
    // This also completes the round trip when the graph needs no contents from the buffer.
    // In a successful [[Prism.ViewSubmission]], the graphics ticket covers the release.
    // On another producer queue, submit the matching acquire from graphics, with `state`
    // on both sides, and wait on that ticket in the submission. Repeated imports must agree
    // on the return.
    mtd importBufferAfter(name: string, buffer: BufferHandle, ready: SubmitTicket, state: ResourceState = .AnyRead, returnToProducer = false)->OverlayBuffer
        where ends any RenderGraph.resources
        where ends any RenderGraph.imports
        where ends any RenderGraph.hostReturns
    {
        return {id: .graph.importBuffer(name, buffer, state, ready, returnToProducer), declaration: .declarationId()}
    }

    // Declares the caller's sampled color `texture`. Every mip and layer enters and leaves
    // the frame in `state`. Repeated declarations share the same state and ticket.
    //
    // A producer on another queue must release the whole texture to graphics, with `state`
    // on both sides of the release barrier. The first live graphics use waits on `ready`
    // and acquires the texture before sampling. A zero ticket describes a texture already
    // available on the first consuming queue. The device verifies pending tickets as described
    // by [[Prism.OverlayGraph.importBufferAfter]].
    //
    // With `returnToProducer`, graphics releases every mip and layer to `ready.queue`
    // in `state`. Use the graphics ticket and the matching whole-texture acquire as
    // [[Prism.OverlayGraph.importBufferAfter]] describes for buffers.
    //
    // Keep the texture and its sampled descriptors alive until the frame's last use.
    // Declare each pass's access with [[Prism.OverlayGraph.sample]].
    mtd importTextureAfter(name: string, texture: TextureHandle, ready: SubmitTicket, state: ResourceState = .ShaderRead, returnToProducer = false)->OverlayTexture
        where ends any RenderGraph.resources
        where ends any RenderGraph.imports
        where ends any RenderGraph.hostReturns
    {
        return {id: .graph.importTexture(name, texture, state, ready, returnToProducer), declaration: .declarationId()}
    }

    // Declares a pass that draws into the scene color, tested against its depth, with `recorder`.
    mtd addDraw(name: string, recorder: IOverlayRecorder)->OverlayPass
    {
        let pass = .graph.addPass(name)
        if not .clearScene
        {
            .graph.read(pass, .color)
        }

        .graph.write(pass, .color)
        .recorders.add(OverlayRecorder{recorder: recorder, color: .color, clearScene: .clearScene})
        .clearScene = false
        return .rememberPass({pass})
    }

    // Declares a pass that draws into the output color, after the upscale and before
    // post-processing and tone mapping, with `recorder`.
    //
    // Output draws keep the upscaled scene color, a single-sampled `Rgba16Float` target of
    // [[Prism.OverlayContext.outputWidth]] by [[Prism.OverlayContext.outputHeight]] pixels, and use
    // depth cleared to 1 before the first output draw. They run in declaration order. Write linear
    // radiance multiplied by [[Prism.OverlayContext.exposure]], premultiplied by alpha.
    mtd addOutputDraw(name: string, recorder: IOverlayRecorder)->OverlayPass
        where ends any OverlayLatePasses.draws
    {
        .output.draws.add({name: name, draw: {recorder: recorder}, firstUse: .output.uses.count})
        return .rememberPass({output: cast(u32, .output.draws.count)})
    }

    // Declares a pass that draws directly into the final display, with `recorder`.
    //
    // Screen draws keep the output color, including debug views, and use depth cleared to 1
    // before the first screen draw. They run in declaration order, at the output size whatever the
    // render size. Write premultiplied display colors to blend with the output.
    mtd addScreenDraw(name: string, recorder: IOverlayRecorder)->OverlayPass
        where ends any OverlayLatePasses.draws
    {
        .screen.draws.add({name: name, draw: {recorder: recorder}, firstUse: .screen.uses.count})
        return .rememberPass({screen: cast(u32, .screen.draws.count)})
    }

    // Declares a compute pass recorded by `recorder`, such as one that culls what a draw pass
    // after it reads.
    //
    // The pass runs only when a later pass reads what it writes.
    mtd addCompute(name: string, recorder: IOverlayRecorder)->OverlayPass
        where ends any RenderGraph.passes
    {
        let pass = .graph.addPass(name, .Compute)
        .recorders.add(OverlayRecorder{recorder: recorder})
        return .rememberPass({pass})
    }

    // Declares that `pass`, the last pass declared, uses `buffer` as `usage`.
    mtd use(pass: OverlayPass, buffer: OverlayBuffer, usage: OverlayBufferUsage)
    {
        var graphUsage: GraphUsage
        switch usage
        {
        case .StorageRead:      graphUsage = .StorageRead
        case .StorageWrite:     graphUsage = .StorageWrite
        case .IndirectArgument: graphUsage = .IndirectArgument
        case .VertexInput:      graphUsage = .VertexInput
        case .UniformRead:      graphUsage = .UniformRead
        }

        .useResource(pass, buffer.id, buffer.declaration, graphUsage)
    }

    // Declares that `pass`, the last pass declared, samples `texture`.
    //
    // Bind the caller's sampled descriptor when recording the pass.
    mtd sample(pass: OverlayPass, texture: OverlayTexture)
    {
        .useResource(pass, texture.id, texture.declaration, .Sampled)
    }

    // Checks a specialized shader against the last pass's accesses after declaring them.
    //
    // Pass the same shader and push bytes that the recorder uses. Each binding must pair a live
    // descriptor with the imported resource it views. Keep both alive through the submission as
    // for other overlay resources. Call for each stage and argument set the pass will record.
    // The push block can also hold bytes read only by other stages of the pipeline.
    // For an indirect index, provide every live descriptor it can select in `indirectBindings`.
    // The caller constrains the shader to those descriptors. The graph checks that each one
    // has a declared access covering all indirect operations on its table.
    //
    // A storage read accepts StorageRead or StorageWrite. A storage write or atomic update needs
    // StorageWrite. A sampled image needs a call to [[Prism.OverlayGraph.sample]]. Samplers have
    // no graph dependency. Fails when the metadata omits a table or the pass cannot access it.
    mtd const validateShaderAccess!{P}(pass: OverlayPass, shader: *const Swag.ShaderCode, push: *const P,
                                      bindings: [..] const OverlayShaderBinding,
                                      indirectBindings: [..] const OverlayShaderBinding = []) fail
    {
        try .validate()
        if .passAccessFault(pass) != .None
        {
            fail Errors.BadParameterError{"validate shader accesses immediately after declaring the overlay pass and its accesses"}
        }

        let name = .passName(pass)
        let compute = not pass.output and not pass.screen and .graph.passes[pass.id.id - 1].kind == .Compute
        if (shader.stage == .Compute) != compute
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' cannot use shader '%' of this stage", name, shader.name))}
        }
        if (not shader.hasResourceInfo and not shader.hasResourceTableInfo) or shader.constantSize > #sizeof(P)
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' requires complete resource metadata and enough push bytes for shader '%'", name, shader.name))}
        }

        let bytes = Swag.makeSlice(cast([*] const u8, push), shader.constantSize)
        for resource in shader.resources
        {
            var kind: DescriptorKind
            switch resource.kind
            {
            case .Buffer, .ReadBuffer, .CoherentBuffer: kind = .Buffer
            case .Texture:                            kind = .Texture
            case .Sampler:                            kind = .Sampler
            case .Image:                              kind = .StorageTexture
            }

            let offset   = cast(u64, resource.descriptorOffset)
            let indirect = shader.hasResourceTableInfo and resource.descriptorOffset == Swag.U32.Max
            if resource.set != 0 or resource.binding != cast(u32, kind) or kind == .StorageTexture or
               (not indirect and offset + #sizeof(u32) > bytes.count)
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' shader '%' uses an unsupported descriptor at set %, binding %, push offset %",
                                                                              name, shader.name, resource.set, resource.binding, offset))}
            }

            if kind == .Sampler
            {
                continue
            }

            let writes = (resource.access & (Swag.Shader.Access.Write | .Atomic)) != 0
            if indirect
            {
                try .validateIndirectShaderAccess(pass, shader.name, kind, writes, indirectBindings)
                continue
            }

            let index = Slice.loadAt!{u32}(bytes, offset)
            if not index and not writes
            {
                continue
            }

            var matched, declared = false
            for binding in bindings where binding.descriptor.kind == kind and binding.descriptor.index == index
            {
                if matched or not .validShaderBinding(binding)
                {
                    fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' shader '%' has an invalid or duplicate binding for descriptor %", name, shader.name, index))}
                }

                matched  = true
                declared = .hasShaderBindingAccess(pass, binding.resource, kind, writes)
            }

            if not declared
            {
                let access = writes ? "write" : "read"
                fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' shader '%' % of descriptor % in binding % at push offset % has no matching graph access",
                                                                              name, shader.name, access, index, resource.binding, offset))}
            }
        }
    }

    private mtd const validateIndirectShaderAccess(pass: OverlayPass, shader: string, kind: DescriptorKind, writes: bool,
                                                   bindings: [..] const OverlayShaderBinding) fail
    {
        let name = .passName(pass)
        var found = false
        for binding in bindings where binding.descriptor.kind == kind
        {
            found = true
            let index = binding.descriptor.index
            if not .validShaderBinding(binding)
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' shader '%' indirect scope uses descriptor % in binding % without a live binding in this declaration",
                                                                              name, shader, index, cast(u32, kind)))}
            }

            if not .hasShaderBindingAccess(pass, binding.resource, kind, writes)
            {
                let access = writes ? "write" : "read"
                fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' shader '%' indirect % of descriptor % in binding % has no matching graph access",
                                                                              name, shader, access, index, cast(u32, kind)))}
            }
        }

        if not found
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("render overlay pass '%' shader '%' needs an indirect scope for binding %",
                                                                          name, shader, cast(u32, kind)))}
        }
    }

    private mtd const validShaderBinding(binding: OverlayShaderBinding)->bool
    {
        return binding.descriptor.isValid() and binding.declaration == .declaration and
               binding.resource.isValid() and binding.resource.id <= .graph.resources.count
    }

    private mtd const hasShaderBindingAccess(pass: OverlayPass, resource: GraphResource, kind: DescriptorKind, writes: bool)->bool
    {
        let entry = ref .graph.resources[resource.id - 1]
        if kind == .Texture
        {
            return entry.kind == .Texture and .hasShaderAccess(pass, resource, .Sampled)
        }

        return entry.kind == .Buffer and (.hasShaderAccess(pass, resource, .StorageWrite) or
                                         (not writes and .hasShaderAccess(pass, resource, .StorageRead)))
    }

    private mtd const hasShaderAccess(pass: OverlayPass, resource: GraphResource, usage: GraphUsage)->bool
    {
        if pass.output or pass.screen
        {
            let draws = pass.screen ? .screen : .output
            let index = pass.screen ? pass.screen : pass.output
            let draw  = ref draws.draws[index - 1]
            for access in draws.uses.toSlice()[draw.firstUse until draw.firstUse + draw.useCount]
            {
                if access.resource.id == resource.id and access.usage == usage
                {
                    return true
                }
            }
        }
        else
        {
            let entry = ref .graph.passes[pass.id.id - 1]
            for access in .graph.accesses.toSlice()[entry.firstAccess until entry.firstAccess + entry.accessCount]
            {
                if access.resource + 1 == resource.id and access.usage == usage
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd declarationId()->u64
    {
        if not .declaration
        {
            .declaration = g_OverlayDeclaration.add(1) + 1
        }

        return .declaration
    }

    private mtd rememberPass(pass: OverlayPass)->OverlayPass
    {
        var declared = pass
        declared.declaration = .declarationId()
        .lastPass = declared
        return declared
    }

    private mtd const passAccessFault(pass: OverlayPass)->OverlayAccessFault
    {
        if pass.declaration and pass.declaration != .lastPass.declaration
        {
            return .ForeignPass
        }

        if not (pass.id.id or pass.output or pass.screen) or
           pass.id.id != .lastPass.id.id or
           pass.output != .lastPass.output or
           pass.screen != .lastPass.screen
        {
            return .PassOrder
        }

        return .None
    }

    private mtd useResource(pass: OverlayPass, resource: GraphResource, declaration: u64, usage: GraphUsage)
    {
        let fault = .passAccessFault(pass)
        if fault != .None
        {
            .rejectAccess(pass, fault)
            return
        }

        let kind = usage == .Sampled ? GraphResourceKind.Texture : GraphResourceKind.Buffer
        if declaration and declaration != .declaration
        {
            .rejectAccess(pass, kind == .Texture ? OverlayAccessFault.ForeignTexture : OverlayAccessFault.ForeignBuffer)
            return
        }

        if not declaration or not resource.isValid() or resource.id > .graph.resources.count or
           .graph.resources[resource.id - 1].kind != kind
        {
            .rejectAccess(pass, kind == .Texture ? OverlayAccessFault.UndeclaredTexture : .UndeclaredBuffer)
            return
        }

        if pass.screen
        {
            .screen.uses.add({resource, usage})
            .screen.draws.backPtr().useCount += 1
        }
        else if pass.output
        {
            .output.uses.add({resource, usage})
            .output.draws.backPtr().useCount += 1
        }
        else
        {
            .graph.use(pass.id, resource, usage)
        }
    }

    private mtd rejectAccess(pass: OverlayPass, fault: OverlayAccessFault)
    {
        if .accessFault == .None
        {
            .invalidAccess = pass
            .accessFault   = fault
        }
    }

    private mtd const passName(pass: OverlayPass)->string
    {
        if pass.screen and pass.screen <= .screen.draws.count
        {
            return .screen.draws[pass.screen - 1].name
        }
        if pass.output and pass.output <= .output.draws.count
        {
            return .output.draws[pass.output - 1].name
        }
        if pass.id.id and pass.id.id <= .graph.passes.count
        {
            return .graph.passes[pass.id.id - 1].name
        }

        return "<undeclared>"
    }

    internal mtd const validate() fail
    {
        if .accessFault != .None
        {
            if .accessFault == .ForeignPass
            {
                fail Errors.BadParameterError{"render overlay access uses a pass from another declaration"}
            }

            const Messages = ["", "must declare accesses immediately after adding the pass",
                              "uses an undeclared buffer", "uses an undeclared texture",
                              "uses a buffer from another declaration", "uses a texture from another declaration"]
            let message = Format.toString("render overlay pass '%' %", .passName(.invalidAccess), Messages[cast(u32, .accessFault)])
            fail Errors.BadParameterError{Errors.mkString(message)}
        }
    }
}

// Draw passes of the overlays that the renderer declares later in the frame than the overlays,
// into a target that exists only then: the output color after the upscale, or the display after
// the output pass.
internal struct OverlayLatePasses
{
    draws: Array!{OverlayLateDraw}
    uses:  Array!{OverlayLateUse}
}

internal impl OverlayLatePasses
{
    mtd clear()
    {
        .draws.clear()
        .uses.clear()
    }

    // Declares the draws into `target`, in order, the first one clearing its depth.
    mtd declare(graph: *RenderGraph, target: GraphResource, recorders: *Array!{IRenderPass})
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let uses = .uses.toSlice()
        for ref entry, index in .draws
        {
            let pass = graph.addPass(entry.name)
            graph.read(pass, target)
            graph.write(pass, target)
            for access in uses[entry.firstUse until entry.firstUse + entry.useCount]
            {
                graph.use(pass, access.resource, access.usage)
            }

            entry.draw.color      = target
            entry.draw.clearDepth = index == 0
            recorders.add(ref entry.draw)
        }
    }
}

internal struct OverlayLateDraw
{
    name:     string
    draw:     OverlayRecorder
    firstUse: u64
    useCount: u64
}

internal struct OverlayLateUse
{
    resource: GraphResource
    usage:    GraphUsage
}

// Records one pass of an overlay, opening its target around its draws.
internal struct OverlayRecorder
{
    recorder:   IOverlayRecorder
    color:      GraphResource     // The target of a draw pass. Invalid for a compute pass.
    clearDepth: bool
    clearScene: bool
}

internal impl IRenderPass for OverlayRecorder
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if not .color.isValid()
        {
            .recorder.record(commands)
            return
        }

        let target = graph.target(.color)
        if .clearScene
        {
            commands.beginPass(target, {})
        }
        else if .clearDepth
        {
            commands.resumePass(target, 1)
        }
        else
        {
            commands.resumePass(target)
        }

        .recorder.record(commands)
        commands.endPass()
    }
}
