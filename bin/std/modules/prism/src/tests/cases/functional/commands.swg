#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Builds a unit cube primitive with one material and no normals.
func cubePrimitive(material: u32)->Prism.Primitive
{
    var result: #returntype
    for corner in 8
    {
        result.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    result.indices.add(faces)
    result.material = material
    return result
}

// Builds two cubes side by side, the second one double-sided, under a node without a mesh.
func twoCubes()->Prism.Scene
{
    var result: #returntype
    for material in 2
    {
        var mesh: Prism.Mesh
        mesh.primitives.add(cubePrimitive(material))
        result.meshes.add(#move mesh)
    }

    result.materials.add(Prism.Material{baseColor: {0.8, 0.1, 0.1, 1}})
    result.materials.add(Prism.Material{baseColor: {0.1, 0.1, 0.8, 1}, doubleSided: true})

    var group: Prism.Node
    group.children.add(1)
    group.children.add(2)
    result.nodes.add(#move group)
    result.nodes.add(Prism.Node{mesh: 0, translation: {-1, 0, 0}})
    result.nodes.add(Prism.Node{mesh: 1, translation: {1, 0, 0}})
    result.roots.add(0)
    return result
}

// Renders `scene` once on `device` into a new target, then releases everything it created.
func renderOnce(device: *RecordingDevice, scene: *const Prism.Scene, background: Vector4)
{
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu)
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    expect renderer.render(ref world, camera, target, background)
    Swag.require(device.commands[0].target.id == target.id)
    gpu.destroyTarget(target)
}

// A scene records a depth prepass that clears an HDR target, a forward pass that resumes it, sets
// the frame uniforms and the light data once and draws each placed primitive after binding everything it reads, then
// an output pass that clears the target to the background and maps the HDR target into it.
#test
{
    var device: RecordingDevice
    let scene = twoCubes()
    renderOnce(ref device, ref scene, {0.1, 0.2, 0.3, 1})
    let passes = device.framePasses()
    Swag.require(passes.count == 3)

    let output = passes[2].commands
    Swag.require(output[0].kind == .BeginPass and output[0].clearColor.z == 0.3)
    Swag.require(output[3].kind == .SetTargetTexture and output[3].target.id == passes[0].commands[0].target.id)
    Swag.require(output[4].kind == .Draw and output[4].count == 3)

    let prepass = passes[0].commands
    Swag.require(prepass[0].kind == .BeginPass and not prepass[0].keep and prepass[0].clearColor.w == 0)
    Swag.require(device.targetDescs[prepass[0].target.id - 1].format == .Rgba16Float)

    let commands = passes[1].commands
    Swag.require(commands.count > 2)
    Swag.require(commands[0].kind == .BeginPass and commands[0].keep and commands[0].target.id == prepass[0].target.id)
    Swag.require(commands[commands.count - 1].kind == .EndPass)

    var pipeline:      u32
    var vertices:      bool
    var indices:       bool
    var texture:       bool
    var frameUniforms: u32
    var lightData:     u32
    var drawUniforms:  bool
    var drawPipelines: Array!{u32}
    for i in 1 until commands.count - 1
    {
        let command = commands[i]
        switch command.kind
        {
        case .SetPipeline:
            pipeline = command.pipeline.id

        case .SetVertexBuffer:
            vertices = true

        case .SetIndexBuffer:
            indices = true

        case .SetTexture:
            texture = true

        case .SetUniforms:
            if command.slot == 0
            {
                frameUniforms += 1
            }
            else
            {
                drawUniforms = true
            }

        case .SetPushConstants:
            lightData += 1

        case .DrawIndexed:
            Swag.require(pipeline != 0 and vertices and indices and texture and drawUniforms)
            Swag.require(command.count == 36)
            drawPipelines.add(pipeline)
            drawUniforms = false

        default:
            Swag.require(false, "a pass records an unexpected command")
        }
    }

    Swag.require(frameUniforms == 1 and lightData == 1)
    Swag.require(drawPipelines.count == 2 and drawPipelines[0] != drawPipelines[1])
}

// Dropping the renderer destroys every resource it created, once.
#test
{
    var device: RecordingDevice
    let scene = twoCubes()
    renderOnce(ref device, ref scene, {0, 0, 0, 1})
    Swag.require(device.kinds.count > 0 and device.liveCount() == 0)
}

// An empty scene still clears the target to the background, and draws no primitive.
#test
{
    var device: RecordingDevice
    var scene:  Prism.Scene
    renderOnce(ref device, ref scene, {1, 1, 1, 1})
    let output = device.commands
    Swag.require(output[0].kind == .BeginPass and output[0].clearColor.x == 1)
    let passes = device.framePasses()
    Swag.require(passes.count == 3)
    for pass in passes[0 until 2]
    {
        for command in pass.commands
        {
            Swag.require(command.kind != .Draw and command.kind != .DrawIndexed)
        }
    }
}
