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

    let corners: [8] f32  = [-1, -1, -0.5, -1, -0.5, -0.5, -1, -0.5]
    let indices: [6] u32  = [0, 1, 2, 0, 2, 3]
    let white: [4] u8     = [255, 255, 255, 255]
    let vertices = expect gpu.createBuffer(.Vertex, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    let index    = expect gpu.createBuffer(.Index, Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
    let texture  = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)
    let target   = expect gpu.createTarget({width: 32, height: 32})

    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let blocks:     [2] string          = ["Shift", "Paint"]
    let samplers:   [1] string          = ["image"]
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
    expect gpu.submit(ref commands)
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

// Builds a grid of `count` unit cubes sharing one mesh and one material.
func cubeGrid(count: u32)->Prism.Scene
{
    var result:    #returntype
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
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    let side = cast(u32, Math.sqrt(cast(f32, count)))
    for index in count
    {
        result.nodes.add(Prism.Node{translation: {cast(f32, index % side) * 2, cast(f32, index / side) * 2, 0}, mesh: 0})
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

// A frame of four times as many draws of one material and one mesh adds draws and their push
// constants, and nothing else: no descriptor set written or bound, no pipeline or buffer bind.
// A forward draw reaches its transforms and its material through the bindless tables.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    const Few = 16_u32
    let small = steadyFrame(device, cubeGrid(Few))
    let large = steadyFrame(device, cubeGrid(Few * 4))
    Swag.require(small.draws >= Few * 2)
    Swag.require(large.draws - small.draws == (small.draws / Few) * Few * 3)
    Swag.require(large.setWrites == small.setWrites)
    Swag.require(large.pipelineBinds == small.pipelineBinds)
    Swag.require(large.vertexBufferBinds == small.vertexBufferBinds)
    Swag.require(large.indexBufferBinds == small.indexBufferBinds)
    Swag.require(large.setBinds == small.setBinds)
    Swag.require(large.pushConstantWrites - small.pushConstantWrites == large.draws - small.draws)

    Swag.require(small.stateMismatches == 0 and large.stateMismatches == 0)
}

// The render graph states its barriers, so the lists of a frame translate in parallel once they
// hold enough commands, and the frame is the frame of a translation in order.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)

    let scene  = cubeGrid(16)
    let serial = steadyFrame(device, scene)
    Swag.require(serial.parallelLists == 0)
    device.parallelCommands = 0
    let jobs     = steadyFrame(device, scene)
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
    let white: [4] u8    = [255, 255, 255, 255]
    let vertices = expect gpu.createBuffer(.Vertex, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    let index    = expect gpu.createBuffer(.Index, Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices)))
    let texture  = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)

    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let blocks:     [2] string          = ["Shift", "Paint"]
    let samplers:   [1] string          = ["image"]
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
