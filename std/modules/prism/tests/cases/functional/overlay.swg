#global private

using Core, Core.Math

// An overlay that declares one draw pass and remembers what the renderer told it.
struct ProbeOverlay
{
    declared: u32
    released: u32
    slot:     u32     // Frame slot given to the last `declare`.
    context:  OverlayContext
}

impl IRenderOverlay for ProbeOverlay
{
    mtd impl declare(_: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail
    {
        .declared += 1
        .slot     = context.frameSlot
        .context  = deref context
        discard graph.addDraw("probe", me)
    }

    mtd impl release(_: IDevice)
    {
        .released += 1
    }
}

impl IOverlayRecorder for ProbeOverlay
{
    mtd impl record(commands: *CommandList)
    {
        commands.draw(6)
    }
}

// Overlays draw in the passes they declare between the forward pass and the output, into the scene
// color they keep.
#test
{
    var scene:     Scene
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = studioRenderer(gpu)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 16, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    var probe:    ProbeOverlay
    let overlays: [1] IRenderOverlay = [ref probe]
    renderer.settings.exposure = {0.5}
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(probe.declared == 1 and probe.released == 0)

    // The overlay pass resumes the scene color the forward pass drew into.
    var forwardAt, drawnAt = Swag.U64.Max
    var forward, drawn: Command
    for i in first until device.submissions.count
    {
        let submission = device.submissions[i]
        let commands   = submission.commands
        let begin      = commands[0]
        if begin.kind != .BeginPass
        {
            continue
        }

        for command in commands
        {
            if command.kind == .Draw and command.count == 6
            {
                drawn   = begin
                drawnAt = i
            }
        }
    }

    if drawnAt != Swag.U64.Max
    {
        for i in first until drawnAt
        {
            let submission = device.submissions[i]
            let commands   = submission.commands
            let begin      = commands[0]
            if begin.kind == .BeginPass and not begin.keep and begin.target.id == drawn.target.id
            {
                for command in commands where command.kind == .DrawIndexed
                {
                    forward   = begin
                    forwardAt = i
                }
            }
        }
    }

    Swag.require(forwardAt < drawnAt and drawnAt < device.submissions.count)
    let drawnCommands = device.submissions[drawnAt].commands
    Swag.require(drawn.keep and drawn.target.id == forward.target.id)
    Swag.require(drawnCommands[1].kind == .Draw and
                 drawnCommands[1].count == 6 and
                 drawnCommands[2].kind == .EndPass)

    let range = camera.depthRange()
    Swag.require(probe.context.width == 16 and probe.context.height == 8 and probe.context.exposure == 0.5)
    Swag.require(probe.context.nearPlane == range.nearPlane and probe.context.farPlane == range.farPlane)
    requireVector(probe.context.eye, camera.position())
    let identity = probe.context.viewProjection.multiplied(probe.context.inverseViewProjection)
    requireMatrix(identity, Matrix4x4.createIdentity(), 0.001)

    // The second frame of the renderer takes the second of its two slots, the same in both calls.
    Swag.require(probe.context.framesInFlight == 2 and probe.context.frameIndex == 1)
    Swag.require(probe.context.frameSlot == 1 and probe.slot == 1)
}

enum OverlayDeclarationFault
{
    None
    LateAccess
    StalePass
    MissingBuffer
    MissingTexture
}

struct OverlayDeclarationOrder
{
    buffer:     BufferHandle
    fault:      OverlayDeclarationFault
    recordings: u32
    previous:   OverlayPass
}

impl IRenderOverlay for OverlayDeclarationOrder
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        if .fault == .MissingTexture
        {
            let pass = graph.addOutputDraw("sample overlay input", me)
            graph.sample(pass, {})
            return
        }

        let input = graph.importBuffer("overlay input", .buffer)
        let pass  = graph.addScreenDraw("read overlay input", me)
        if .fault == .LateAccess
        {
            discard graph.addOutputDraw("later declaration", me)
        }

        graph.use(.fault == .StalePass ? .previous : pass,
                  .fault == .MissingBuffer ? OverlayBuffer{} : input, .StorageRead)
        if .fault == .None
        {
            .previous = pass
        }
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for OverlayDeclarationOrder
{
    mtd impl record(_: *CommandList) { .recordings += 1 }
}

// Declaring another stage closes the previous pass. Reject an invalid declaration before the
// view submits commands, and allow the same view to render once the declaration is corrected.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene           = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)

    var overlay = OverlayDeclarationOrder{buffer}
    let overlays: [1] IRenderOverlay = [ref overlay]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)

    overlay.fault = .LateAccess
    let before = device.batches.count
    let recorded = overlay.recordings
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays),
                 Errors.BadParameterError,
                 message: "render overlay pass 'read overlay input' must declare accesses immediately after adding the pass")
    Swag.require(device.batches.count == before and overlay.recordings == recorded)

    // A prior frame used the same screen pass slot.
    overlay.fault = .StalePass
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays),
                 Errors.BadParameterError,
                 message: "render overlay access uses a pass from another declaration")
    Swag.require(device.batches.count == before and overlay.recordings == recorded)

    overlay.fault = .MissingBuffer
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays),
                 Errors.BadParameterError,
                 message: "render overlay pass 'read overlay input' uses an undeclared buffer")
    Swag.require(device.batches.count == before and overlay.recordings == recorded)

    overlay.fault = .MissingTexture
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays),
                 Errors.BadParameterError,
                 message: "render overlay pass 'sample overlay input' uses an undeclared texture")
    Swag.require(device.batches.count == before and overlay.recordings == recorded)

    overlay.fault = .None
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(device.batches.count > before and overlay.recordings == recorded + 1)
}

struct ShaderAccessOverlay
{
    buffer:      BufferHandle
    descriptor:  Descriptor
    usage:       OverlayBufferUsage
    checkAccess: bool
    metadata:    bool = true
    recordings:  u32
}

impl IRenderOverlay for ShaderAccessOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let buffer = graph.importBuffer("game storage", .buffer)
        let compute = graph.addCompute("game compute", me)
        graph.use(compute, buffer, .usage)
        if .checkAccess
        {
            var code   = deref Swag.Shader.of(fillScaled!{3})
            let push   = PlacesPush{target: .descriptor.index, width: 1, height: 1}
            let binding = OverlayShaderBinding.forBuffer(buffer, .descriptor)
            code.hasResourceInfo      = code.hasResourceInfo and .metadata
            code.hasResourceTableInfo = code.hasResourceTableInfo and .metadata
            try graph.validateShaderAccess(compute, ref code, ref push, [binding])
        }

        // Reading the compute result keeps the compute pass live when it declares its write.
        let draw = graph.addScreenDraw("read game storage", me)
        graph.use(draw, buffer, .StorageRead)
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for ShaderAccessOverlay
{
    mtd impl record(_: *CommandList) { .recordings += 1 }
}

// A specialized game shader's store must have a graph write before any view commands record.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    let descriptor = expect gpu.createBufferDescriptor(buffer, 0, 16)
    defer gpu.destroyDescriptor(descriptor)

    var overlay = ShaderAccessOverlay{buffer, descriptor, .StorageRead}
    let overlays: [1] IRenderOverlay = [ref overlay]
    // Manual declarations alone can silently prune this otherwise necessary compute pass.
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(overlay.recordings == 1)

    overlay.checkAccess = true
    let batches = device.batches.count
    let code = Swag.Shader.of(fillScaled!{3})
    Swag.require(code.hasResourceInfo and code.resources.count == 1 and (code.resources[0].access & Swag.Shader.Access.Write) != 0)
    let error = Format.toString("render overlay pass 'game compute' shader '%' write of descriptor % in binding 2 at push offset 0 has no matching graph access",
                                code.name, descriptor.index)
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays), Errors.BadParameterError, message: error)
    Swag.require(device.batches.count == batches and overlay.recordings == 1)

    overlay.usage = .StorageWrite
    overlay.metadata = false
    let missing = Format.toString("render overlay pass 'game compute' requires complete resource metadata and enough push bytes for shader '%'", code.name)
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays), Errors.BadParameterError, message: missing)
    Swag.require(device.batches.count == batches and overlay.recordings == 1)

    overlay.metadata = true
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(device.batches.count > batches and overlay.recordings == 3)
}

struct IndirectOverlayPush
{
    selector: u32
}

#[Swag.Shader.Compute]
func storeOverlaySelection(push: IndirectOverlayPush)
{
    let selected = Swag.Shader.readBuffer!{u32}(0, 2, push.selector)[0]
    Swag.Shader.buffer!{u32}(0, 2, selected)[0] = 7
}

// A storage scope needs to cover every possible write, even to a candidate this frame will skip.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var handles: [3] BufferHandle
    var descriptors: [3] Descriptor
    for i in handles.count
    {
        handles[i]     = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
        descriptors[i] = expect gpu.createBufferDescriptor(handles[i], 0, 16)
    }

    defer for i in handles.count
    {
        gpu.destroyDescriptor(descriptors[i])
        gpu.destroyBuffer(handles[i])
    }

    var graph: RenderGraph
    defer graph.release(gpu)
    var recorders: Array!{OverlayRecorder}
    var recorder: ShaderAccessOverlay
    let code = Swag.Shader.of(storeOverlaySelection)
    let push = IndirectOverlayPush{descriptors[0].index}
    Swag.require(not code.hasResourceInfo and code.hasResourceTableInfo and code.resources.count == 2)

    for writesSecond in [false, true]
    {
        graph.begin()
        recorders.clear()
        var output, screen: OverlayLatePasses
        var overlay = OverlayGraph{graph: ref graph, recorders: ref recorders, output: ref output, screen: ref screen}
        let selector = overlay.importBuffer("selector", handles[0])
        let first    = overlay.importBuffer("first target", handles[1])
        let second   = overlay.importBuffer("second target", handles[2])
        let pass     = overlay.addCompute("select a target", ref recorder)
        overlay.use(pass, selector, .StorageRead)
        overlay.use(pass, first, .StorageWrite)
        let usage = writesSecond ? OverlayBufferUsage.StorageWrite : OverlayBufferUsage.StorageRead
        overlay.use(pass, second, usage)

        let direct     = OverlayShaderBinding.forBuffer(selector, descriptors[0])
        let candidates = [OverlayShaderBinding.forBuffer(first, descriptors[1]), OverlayShaderBinding.forBuffer(second, descriptors[2])]
        if not writesSecond
        {
            let absent = Format.toString("render overlay pass 'select a target' shader '%' needs an indirect scope for binding 2", code.name)
            requireError(try overlay.validateShaderAccess(pass, code, ref push, [direct]), Errors.BadParameterError, message: absent)
            let access = Format.toString("render overlay pass 'select a target' shader '%' indirect write of descriptor % in binding 2 has no matching graph access",
                                         code.name, descriptors[2].index)
            requireError(try overlay.validateShaderAccess(pass, code, ref push, [direct], candidates), Errors.BadParameterError, message: access)
        }
        else
        {
            let access = Format.toString("render overlay pass 'select a target' shader '%' read of descriptor % in binding 2 at push offset 0 has no matching graph access",
                                         code.name, descriptors[0].index)
            requireError(try overlay.validateShaderAccess(pass, code, ref push, [], candidates), Errors.BadParameterError, message: access)
            expect overlay.validateShaderAccess(pass, code, ref push, [direct], candidates)
        }
    }
}

struct OverlayBatchInputs
{
    buffers:      [2] BufferHandle
    textures:     [2] TextureHandle
    savedBuffer:  OverlayBuffer
    savedTexture: OverlayTexture
    staleTexture: bool
    declarations, recordings: u32
}

impl IRenderOverlay for OverlayBatchInputs
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let index   = .declarations == 0 ? 0 : 1
        let stale   = .declarations == 1
        let buffer  = graph.importBuffer("view buffer", .buffers[index])
        let texture = graph.importTextureAfter("view texture", .textures[index], {})
        if .declarations == 0
        {
            .savedBuffer  = buffer
            .savedTexture = texture
        }
        else if stale
        {
            Swag.require(buffer.id.id == .savedBuffer.id.id and texture.id.id == .savedTexture.id.id)
        }

        let pass = graph.addScreenDraw("read view inputs", me)
        graph.use(pass, stale and not .staleTexture ? .savedBuffer : buffer, .StorageRead)
        graph.sample(pass, stale and .staleTexture ? .savedTexture : texture)
        .declarations += 1
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for OverlayBatchInputs
{
    mtd impl record(_: *CommandList) { .recordings += 1 }
}

// Reused graph indices must not turn one view's declarations into another view's inputs.
#test
{
    for staleTexture in [false, true]
    {
        var device: RecordingDevice
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        var overlay = OverlayBatchInputs{staleTexture: staleTexture}
        let overlays: [1] IRenderOverlay = [ref overlay]
        var views: [2] RenderView
        defer for view, index in views
        {
            renderer.destroyView(view.view)
            gpu.destroyTarget(view.target)
            gpu.destroyTexture(overlay.textures[index])
            gpu.destroyBuffer(overlay.buffers[index])
        }

        for ref view, index in views
        {
            overlay.buffers[index]  = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
            overlay.textures[index] = expect gpu.createTexture({width: 1, height: 1, mipmaps: false}, [])
            deref view = {view: renderer.createView(), target: expect gpu.createTarget({width: 16, height: 16}),
                          settings: {neutralLighting: true, samples: 1}, overlays: overlays}
        }

        var world: RenderWorld
        var reports: [2] ViewSubmission
        let message = staleTexture ? "render overlay pass 'read view inputs' uses a texture from another declaration" :
                                     "render overlay pass 'read view inputs' uses a buffer from another declaration"
        requireError(try renderer.renderViews(ref world, views, reports), Errors.BadParameterError, message: message)
        Swag.require(reports[0].status == .Submitted and reports[0].serial == 1)
        Swag.require(reports[1].status == .Failed and reports[1].serial == 2 and overlay.recordings == 1)
        for ticket in reports[1].tickets
        {
            Swag.require(not ticket.isValid())
        }

        let first = reports[0]
        expect renderer.renderViews(ref world, views[1 until], reports[1 until])
        Swag.require(reports[1].status == .Submitted and reports[1].serial == 3 and overlay.recordings == 2)
        Swag.require(reports[0].status == first.status and reports[0].serial == first.serial and reports[0].tickets == first.tickets)
    }
}
