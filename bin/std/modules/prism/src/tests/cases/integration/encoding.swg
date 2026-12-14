#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Moves a quad of the lower left cell of a four by four grid to its cell.
const CellVertex = """
    #version 450
    layout(location = 0) in vec2 position;
    layout(std140) uniform Shift { vec4 offset; };
    void main() { gl_Position = vec4(position + offset.xy, 0.0, 1.0); }
    """

// Paints a constant color, modulated by a white texture.
const CellFragment = """
    #version 450
    layout(std140) uniform Paint { vec4 color; };
    uniform sampler2D image;
    out vec4 fragment;
    void main() { fragment = color * textureLod(image, vec2(0.5), 0.0); }
    """

// Draws that share a pipeline, buffers, a texture and a constant block, and differ only by a
// per-draw uniform block, record one bind of each and one descriptor set: each draw only rebinds
// the set with its offset, even when the list repeats the shared state before every draw.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let corners: [8] f32 = [-1, -1, -0.5, -1, -0.5, -0.5, -1, -0.5]
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    let white:   [4] u8  = [255, 255, 255, 255]
    let vertices         = expect gpu.createBuffer(BufferDesc{size: #sizeof(corners), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    let index            = expect gpu.createBuffer(BufferDesc{size: #sizeof(indices), usage: .Index}, Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
    let texture          = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)
    let target           = expect gpu.createTarget({width: 32, height: 32})

    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let blocks:     [2] string = ["Shift", "Paint"]
    let samplers:   [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {CellVertex, CellFragment},
                                              attributes: attributes,
                                              uniformBlocks: blocks,
                                              samplers: samplers,
                                              cullMode: .None})

    const Cells = 16_u32
    var commands: CommandList
    commands.beginPass(target, {0, 0, 0, 1})
    commands.setUniforms(1, Vector4{0, 1, 0, 1})
    for cell in Cells
    {
        commands.setPipeline(pipeline)
        commands.setVertexBuffer(0, vertices, 8)
        commands.setIndexBuffer(index, .U32)
        commands.setTexture(0, texture)
        commands.setUniforms(0, Vector4{cast(f32, cell % 4) * 0.5, cast(f32, cell / 4) * 0.5, 0, 0})
        commands.drawIndexed(6)
    }

    commands.endPass()

    let before = device.stats()
    discard expect submitList(gpu, ref commands)
    let after = device.stats()
    Swag.require(after.draws - before.draws == Cells)
    Swag.require(after.pipelineBinds - before.pipelineBinds == 1)
    Swag.require(after.vertexBufferBinds - before.vertexBufferBinds == 1)
    Swag.require(after.indexBufferBinds - before.indexBufferBinds == 1)
    Swag.require(after.setWrites - before.setWrites == 1)
    Swag.require(after.setBinds - before.setBinds == Cells)

    // Every cell is drawn, at the offset of its own draw.
    let image = expect gpu.readTarget(target)
    for cell in Cells
    {
        let x = cast(s32, (cell % 4) * 8 + 4)
        let y = cast(s32, (cell / 4) * 8 + 4)
        Swag.require(image.pixelColor(x, y).argb == Pixel.Argb.Lime)
    }

    gpu.destroyPipeline(pipeline)
    gpu.destroyTarget(target)
    gpu.destroyTexture(texture)
    gpu.destroyBuffer(index)
    gpu.destroyBuffer(vertices)
}

// Builds a grid of `count` unit cubes sharing one material, placing `meshes` copies of one cube
// mesh in turn, so that one mesh draws as one instanced call and distinct meshes draw apart.
func cubeGrid(count: u32, meshes: u32 = 1)->Prism.Scene
{
    var result: #returntype
    for meshes
    {
        var primitive: Prism.Primitive
        for corner in 8
        {
            primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
        }

        let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                               2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
        primitive.indices.add(faces)
        primitive.material = 0

        var mesh: Prism.Mesh
        mesh.primitives.add(#move primitive)
        result.meshes.add(#move mesh)
    }

    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    let side = cast(u32, Math.sqrt(cast(f32, count)))
    for index in count
    {
        result.nodes.add(Prism.Node{translation: {cast(f32, index % side) * 2, cast(f32, index / side) * 2, 0}, mesh: index % meshes})
        result.roots.add(index)
    }

    return result
}

// Returns the device counters of one steady frame of `scene`, after a first frame.
func steadyFrame(device: *Prism.VulkanDevice, scene: *const Prism.Scene)->Prism.VulkanDeviceStats
{
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.balanceLists        = false
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    let before = device.stats()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = device.stats()
    var result: #returntype
    result.draws              = after.draws - before.draws
    result.pipelineBinds      = after.pipelineBinds - before.pipelineBinds
    result.vertexBufferBinds  = after.vertexBufferBinds - before.vertexBufferBinds
    result.indexBufferBinds   = after.indexBufferBinds - before.indexBufferBinds
    result.setBinds           = after.setBinds - before.setBinds
    result.setWrites          = after.setWrites - before.setWrites
    result.pushConstantWrites = after.pushConstantWrites - before.pushConstantWrites
    result.parallelLists      = after.parallelLists - before.parallelLists
    result.stateMismatches    = after.stateMismatches - before.stateMismatches
    return result
}

// A frame of four times as many instances of one material and one mesh records the same
// commands: each pass draws the instances of the mesh in one instanced call, which reads their
// transforms through the frame's draw slots and the bindless tables. No descriptor set is
// written or bound, and no pipeline or buffer is bound again.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    const Few = 16_u32
    let small = steadyFrame(device, cubeGrid(Few))
    let large = steadyFrame(device, cubeGrid(Few * 4))
    Swag.require(small.draws >= 2 and small.draws < Few)
    Swag.require(large.draws == small.draws)
    Swag.require(large.setWrites == small.setWrites)
    Swag.require(large.pipelineBinds == small.pipelineBinds)
    Swag.require(large.vertexBufferBinds == small.vertexBufferBinds)
    Swag.require(large.indexBufferBinds == small.indexBufferBinds)
    Swag.require(large.setBinds == small.setBinds)
    Swag.require(large.pushConstantWrites == small.pushConstantWrites)

    Swag.require(small.stateMismatches == 0 and large.stateMismatches == 0)
}

// The render graph states its barriers, so the lists of a frame translate in parallel once they
// hold enough commands, and the frame is the frame of a translation in order.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    let scene  = cubeGrid(16, 16)
    let serial = steadyFrame(device, scene)
    Swag.require(serial.parallelLists == 0)
    device.parallelCommands = 0
    let jobs = steadyFrame(device, scene)
    Swag.require(jobs.parallelLists > 1 and jobs.stateMismatches == 0)
    Swag.require(jobs.draws == serial.draws and jobs.setWrites == serial.setWrites)
    Swag.require(jobs.pushConstantWrites == serial.pushConstantWrites)
}

// Explicit lists of one submission translate as parallel jobs, while the record of states
// follows their barriers in list order: each list samples the target the list before it drew,
// through barriers whose `before` states only that order makes right.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    device.parallelCommands = 0

    let corners: [8] f32 = [-1, -1, 1, -1, 1, 1, -1, 1]
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    let white:   [4] u8  = [255, 255, 255, 255]
    let vertices         = expect gpu.createBuffer(BufferDesc{size: #sizeof(corners), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    let index            = expect gpu.createBuffer(BufferDesc{size: #sizeof(indices), usage: .Index}, Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
    let texture          = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)

    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let blocks:     [2] string = ["Shift", "Paint"]
    let samplers:   [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {CellVertex, CellFragment},
                                              attributes: attributes,
                                              uniformBlocks: blocks,
                                              samplers: samplers,
                                              cullMode: .None})

    // List zero paints its target lime; each later list copies the target before it.
    const Lists = 4
    var targets: [Lists] TargetHandle
    var lists:   [Lists] CommandList
    var slice:   Array!{*const CommandList}
    for list in Lists
    {
        targets[list] = expect gpu.createTarget({width: 8, height: 8, sampled: true})
    }

    for list in Lists
    {
        let commands = ref lists[list]
        commands.declareExplicit()
        if list
        {
            commands.barrier(Barrier.ofTarget(targets[list - 1], .Color, .ColorTarget, .ShaderRead))
        }

        commands.beginPass(targets[list], {0, 0, 0, 1})
        commands.setPipeline(pipeline)
        commands.setVertexBuffer(0, vertices, 8)
        commands.setIndexBuffer(index, .U32)
        if list
        {
            commands.setTexture(0, targets[list - 1])
        }
        else
        {
            commands.setTexture(0, texture)
        }

        commands.setUniforms(0, Vector4{0, 0, 0, 0})
        commands.setUniforms(1, list ? Vector4{1, 1, 1, 1} : Vector4{0, 1, 0, 1})
        commands.drawIndexed(6)
        commands.endPass()
        if list
        {
            commands.barrier(Barrier.ofTarget(targets[list - 1], .Color, .ShaderRead, .ColorTarget))
        }

        slice.add(commands)
    }

    let before = device.stats()
    discard expect gpu.submit(SubmitDesc{lists: slice.toSlice()})
    let after = device.stats()
    Swag.require(after.parallelLists - before.parallelLists == Lists)
    Swag.require(after.stateMismatches == before.stateMismatches)
    Swag.require(after.draws - before.draws == Lists)
    Swag.require(after.validationMessages == before.validationMessages)
    for list in Lists
    {
        Swag.require((expect gpu.readTarget(targets[list])).pixelColor(4, 4).argb == Pixel.Argb.Lime)
        gpu.destroyTarget(targets[list])
    }

    gpu.destroyPipeline(pipeline)
    gpu.destroyTexture(texture)
    gpu.destroyBuffer(index)
    gpu.destroyBuffer(vertices)
}

// Records `draws` overlapping draws of one pass over `target`, from draw `first`: draw `d` covers
// cell `d % 16` of the four by four grid in a color of its own, so a later draw of a cell hides
// an earlier one, and only the order of the draws decides the image.
func recordCells(commands: *CommandList, target: TargetHandle, pipeline: PipelineHandle, vertices, index: BufferHandle, texture: TextureHandle, first, count: u32)
{
    commands.beginPass(target, {0, 0, 0.5, 1})
    commands.setPipeline(pipeline)
    commands.setVertexBuffer(0, vertices, 8)
    commands.setIndexBuffer(index, .U32)
    commands.setTexture(0, texture)
    for draw in first until first + count
    {
        let cell = draw % 16
        commands.setUniforms(0, Vector4{cast(f32, cell % 4) * 0.5, cast(f32, cell / 4) * 0.5, 0, 0})
        commands.setUniforms(1, Vector4{cast(f32, draw % 3) * 0.5, cast(f32, draw % 5) * 0.25, cast(f32, draw % 7) / 6, 1})
        commands.drawIndexed(6)
    }

    commands.endPass()
}

// Reports whether two images hold the same bytes.
func sameImage(a, b: Pixel.Image)->bool
{
    return a.width == b.width and
           a.height == b.height and
           a.pixels.count == b.pixels.count and
           Memory.compare(a.pixels.storage(), b.pixels.storage(), a.pixels.count) == 0
}

// A pass split over several lists of one submission runs as one pass: the clear happens once,
// the multisampled target resolves once, and the draws keep their order, in order and as
// parallel jobs, with nothing for the validation layer to report.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let corners: [8] f32 = [-1, -1, -0.5, -1, -0.5, -0.5, -1, -0.5]
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    let white:   [4] u8  = [255, 255, 255, 255]
    let vertices         = expect gpu.createBuffer(BufferDesc{size: #sizeof(corners), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    let index            = expect gpu.createBuffer(BufferDesc{size: #sizeof(indices), usage: .Index}, Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
    let texture          = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)
    let target           = expect gpu.createTarget({width: 32, height: 32, samples: 4})

    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let blocks:     [2] string = ["Shift", "Paint"]
    let samplers:   [1] string = ["image"]
    let pipeline = expect gpu.createPipeline({shaders: {CellVertex, CellFragment},
                                              attributes: attributes,
                                              uniformBlocks: blocks,
                                              samplers: samplers,
                                              cullMode: .None,
                                              depthWrite: false})

    // The whole pass in one list.
    const Draws = 60_u32
    var whole: CommandList
    whole.declareExplicit()
    recordCells(ref whole, target, pipeline, vertices, index, texture, 0, Draws)
    discard expect submitList(gpu, ref whole)
    let expected = expect gpu.readTarget(target)

    // The same pass in four parts, translated in order, then in parallel.
    const Parts = 4_u32
    var parts:    [Parts] CommandList
    var pointers: Array!{*const CommandList}
    for part in Parts
    {
        let commands = ref parts[part]
        commands.declareExplicit()
        if part
        {
            commands.declareResumed()
        }

        if part + 1 < Parts
        {
            commands.declareSuspended()
        }

        recordCells(commands, target, pipeline, vertices, index, texture, part * (Draws / Parts), Draws / Parts)
        pointers.add(commands)
    }

    for inJobs in 2
    {
        device.parallelCommands = inJobs ? 0 : Swag.U64.Max
        let before = device.stats()
        discard expect gpu.submit(SubmitDesc{lists: pointers.toSlice()})
        let after = device.stats()
        Swag.require(after.parallelLists - before.parallelLists == (inJobs ? Parts : 0))
        Swag.require(after.draws - before.draws == Draws)
        Swag.require(after.validationMessages == before.validationMessages)
        Swag.require(sameImage(expect gpu.readTarget(target), expected))
    }

    gpu.destroyPipeline(pipeline)
    gpu.destroyTarget(target)
    gpu.destroyTexture(texture)
    gpu.destroyBuffer(index)
    gpu.destroyBuffer(vertices)
}

// The device refuses a split pass whose parts do not meet: a suspended list with no resumed list
// after it, a resumed list that starts its submission, a tracked part, and a command that would
// run between two parts.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    func message(gpu: IDevice, lists: [..] *const CommandList)->String
    {
        var error: Swag.Error
        discard catch gpu.submit(SubmitDesc{lists: lists}) into error
        return Errors.message(error.value())
    }

    var suspended, resumed, tracked: CommandList
    suspended.declareExplicit()
    suspended.declareSuspended()
    suspended.beginPass(target, {0, 0, 0, 1})
    suspended.endPass()
    resumed.declareExplicit()
    resumed.declareResumed()
    resumed.beginPass(target, {0, 0, 0, 1})
    resumed.endPass()
    tracked.declareSuspended()
    tracked.beginPass(target, {0, 0, 0, 1})
    tracked.endPass()

    let alone: [1] *const CommandList = [ref suspended]
    Swag.require(message(gpu, alone) == "a suspended command list is not followed by a resumed one in its submission")
    let first: [1] *const CommandList = [ref resumed]
    Swag.require(message(gpu, first) == "a resumed command list starts its submission")
    let untracked: [2] *const CommandList = [ref tracked, ref resumed]
    Swag.require(message(gpu, untracked) == "a command list that suspends or resumes a pass is not explicit")

    suspended.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .ColorTarget))
    let between: [2] *const CommandList = [ref suspended, ref resumed]
    Swag.require(message(gpu, between) == "a command runs between the parts of a split pass")
}

// Adds a sun to `scene` and a blended cube above each of its first `count` cubes, so that its
// frames draw shadows, opaque, and transparent surfaces.
func litAndBlended(scene: *Prism.Scene, count: u32)
{
    scene.materials.add(Prism.Material{alphaMode: .Blend, baseColor: {0.1, 0.3, 0.9, 0.5}})
    var mesh: Prism.Mesh
    var primitive = scene.meshes[0].primitives[0]
    primitive.material = 1
    mesh.primitives.add(#move primitive)
    let blended = cast(u32, scene.meshes.count)
    scene.meshes.add(#move mesh)
    for index in count
    {
        let below = scene.nodes[index].translation
        scene.nodes.add(Prism.Node{translation: {below.x, below.y, 1.5}, mesh: blended})
        scene.roots.add(cast(u32, scene.nodes.count - 1))
    }

    scene.lights.add(Prism.Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Prism.Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 4)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns the device counters and the image of one steady frame of `scene`, recording passes of
// many draws in parts of `drawsPerList` draws, translated as parallel jobs.
func splitFrame(device: *Prism.VulkanDevice, scene: *const Prism.Scene, drawsPerList: u32)->{stats: Prism.VulkanDeviceStats, image: Pixel.Image, forward: Prism.PipelineStatistics}
{
    let gpu: Prism.IDevice = device
    device.parallelCommands = 0
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.profiler().setPipelineStatistics(true)
    renderer.settings.background   = .Environment
    renderer.settings.drawsPerList = drawsPerList
    renderer.settings.balanceLists = false
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    let before = device.stats()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = device.stats()
    var result: #returntype
    result.stats.draws              = after.draws - before.draws
    result.stats.drawnInstances     = after.drawnInstances - before.drawnInstances
    result.stats.parallelLists      = after.parallelLists - before.parallelLists
    result.stats.stateMismatches    = after.stateMismatches - before.stateMismatches
    result.stats.validationMessages = after.validationMessages - before.validationMessages
    result.image                    = expect gpu.readTarget(target)
    renderer.profiler().collect(gpu)
    for pass in renderer.frameStats().passes where pass.name == "forward"
    {
        result.forward = pass.pipeline
    }

    return result
}

// A frame whose shadow, depth, forward and transparent passes are split into parts of a few
// draws gives the image of the frame that records each pass whole, bit for bit, with the same
// instances drawn (a part boundary may cut an instanced run in two), many more lists translated
// in parallel, no barrier whose state before differs from the device's record, and nothing for
// the validation layer to report.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    // Distinct meshes keep every opaque draw single, so the parts cut the same draws.
    var scene = cubeGrid(64, 64)
    litAndBlended(ref scene, 16)
    let whole = splitFrame(device, ref scene, 0)
    let split = splitFrame(device, ref scene, 7)
    Swag.require(whole.stats.drawnInstances > 64 * 3 and split.stats.drawnInstances == whole.stats.drawnInstances)
    Swag.require(split.stats.draws >= whole.stats.draws)
    Swag.require(split.stats.parallelLists >= whole.stats.parallelLists + 3 * (64 / 7 - 1))
    Swag.require(whole.stats.stateMismatches == 0 and split.stats.stateMismatches == 0)
    Swag.require(whole.stats.validationMessages == 0 and split.stats.validationMessages == 0)
    Swag.require(sameImage(split.image, whole.image))
    let gpu: Prism.IDevice = device
    if gpu.features().pipelineStatistics
    {
        Swag.require(whole.forward.measured and split.forward.measured and whole.forward.inputPrimitives > 0)
        Swag.require(split.forward.inputPrimitives == whole.forward.inputPrimitives)
        Swag.require(split.forward.vertexInvocations > 0 and split.forward.fragmentInvocations > 0)
    }
}

// Returns the transient memory, the device counters, the pooled resources and the image of one
// steady frame of `scene`, with the transient resources of a frame aliased by lifetime or not.
func transientFrame(device: *Prism.VulkanDevice, scene: *const Prism.Scene, aliasing: bool, screenSpace: bool = true)->{memory: Prism.TransientMemoryStats, stats: Prism.VulkanDeviceStats, allocations: u64, poolCreations: u64, image: Pixel.Image}
{
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.background          = .Environment
    renderer.settings.aliasTransients     = aliasing
    renderer.settings.screenSpace.enabled = screenSpace
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64, samples: 4})
    defer gpu.destroyTarget(target)
    let beforeWarmup = device.stats()
    for 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    Swag.require(device.stats().validationMessages == beforeWarmup.validationMessages)

    // Older resources can expire during the measured frame, so check creations directly.
    let before        = device.stats()
    let allocations   = device.memory.allocations
    let poolCreations = renderer.graph.poolCreations
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = device.stats()
    var result: #returntype
    result.memory                   = renderer.transientMemoryStats()
    result.stats.stateMismatches    = after.stateMismatches - before.stateMismatches
    result.stats.validationMessages = after.validationMessages - before.validationMessages
    result.allocations              = device.memory.allocations - allocations
    result.poolCreations            = renderer.graph.poolCreations - poolCreations
    result.image                    = expect gpu.readTarget(target)
    return result
}

// Without a screen-space consumer, the multisampled scene color can live in the graphics
// heap. Both the multisample color and its resolve must be ready for the first pass.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    var scene = cubeGrid(4)
    litAndBlended(ref scene, 1)
    let separate = transientFrame(device, ref scene, aliasing: false, screenSpace: false)
    let aliased  = transientFrame(device, ref scene, aliasing: true, screenSpace: false)
    Swag.require(aliased.memory.placed > 0)
    Swag.require(aliased.stats.stateMismatches == 0 and aliased.stats.validationMessages == 0)
    Swag.require(sameImage(aliased.image, separate.image))
}

// Transient resources whose lifetimes within a frame do not overlap share the memory of a heap:
// a lit frame with blended surfaces, multisampling and the screen-space passes takes less
// transient memory than with a resource of its own memory for each description, at least the
// memory alive during its busiest pass, and gives the same image. Placed resources start each
// frame with barriers that leave the device's record of states exact and the validation layer
// silent, and a steady frame creates no resource and allocates no memory.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    var scene = cubeGrid(16)
    litAndBlended(ref scene, 4)
    let separate = transientFrame(device, ref scene, false)
    let aliased  = transientFrame(device, ref scene, true)
    Console.printf("transient memory: % resources, % placed, % bytes alone, % bytes at the busiest pass, % bytes unaliased, % bytes aliased, % bytes of heaps\n",
                   aliased.memory.resources,
                   aliased.memory.placed,
                   aliased.memory.resourceBytes,
                   aliased.memory.peakBytes,
                   separate.memory.transientBytes,
                   aliased.memory.transientBytes,
                   aliased.memory.heapBytes)

    Swag.require(separate.memory.placed == 0 and aliased.memory.placed > 1)
    Swag.require(aliased.memory.resources == separate.memory.resources and aliased.memory.resourceBytes == separate.memory.resourceBytes)
    Swag.require(aliased.memory.transientBytes < separate.memory.transientBytes)
    Swag.require(aliased.memory.transientBytes >= aliased.memory.peakBytes and aliased.memory.heapBytes >= aliased.memory.transientBytes)
    Swag.require(separate.stats.stateMismatches == 0 and separate.stats.validationMessages == 0)
    Swag.require(aliased.stats.stateMismatches == 0 and aliased.stats.validationMessages == 0)
    Swag.require(separate.allocations == 0 and separate.poolCreations == 0)
    Swag.require(aliased.allocations == 0 and aliased.poolCreations == 0)

    Swag.require(sameImage(aliased.image, separate.image))
}
