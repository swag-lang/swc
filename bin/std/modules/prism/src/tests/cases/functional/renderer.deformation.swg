#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A skinned model draws through pipelines whose key has the deformed bit, in every pass that
// draws it: its joint influences sit in their own vertex buffer, the frame's joint matrices in one array of whole rows, and each draw
// names its range of that array. Uploading another scene releases the deformation data.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)

    let scene = expect Scene.load(testFixturePath("khronos/rigged-figure.glb"))
    expect renderer.upload(ref scene)
    Swag.require(renderer.deformation.deforms(0))
    Swag.require(renderer.deformation.primitives[0].skin.isValid())

    var world: RenderWorld
    world.extract(ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 16, height: 16})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    // The frame array holds whole rows of joint matrices.
    let frame = device.texture(renderer.deformation.frame.texture.id)
    Swag.require(frame.format == .Rgba32Float and frame.width == RenderWorld.DeformationRow and not frame.mipmaps)

    // The depth prepass and the shading pass both draw it through deformed pipelines.
    let passes = device.framePasses()
    Swag.require(passes.count == 3)
    for pass in 2
    {
        let submission = passes[pass]
        var skinBuffers, deformUniforms, draws: u32
        for command in submission.commands
        {
            if command.kind == .SetVertexBuffer and command.slot == DeformationResources.SkinSlot
            {
                skinBuffers += 1
                Swag.require(command.buffer.id == renderer.deformation.primitives[0].skin.id)
            }
            else if command.kind == .SetUniforms and command.slot == renderer.deformation.binding
            {
                deformUniforms += 1
                let uniforms = cast(*const DeformUniforms, ref submission.uniforms[command.dataOffset])
                Swag.require(uniforms.range[1] == 19 and uniforms.range[3] == 0)
            }
            else if command.kind == .DrawIndexed
            {
                draws += 1
            }
        }

        Swag.require(draws == 1 and skinBuffers == 1 and deformUniforms == 1)
    }

    Swag.require(renderer.pipelines.count() == 2)
    for index in 2
    {
        Swag.require(renderer.pipelines.key(cast(u32, index)).has(ShaderKey.DeformedBit))
    }

    // A plain scene releases the skin buffer; the frame array stays for the next frames.
    let skin = renderer.deformation.primitives[0].skin.id
    var plain: Scene
    expect renderer.upload(ref plain)
    Swag.require(renderer.deformation.primitives.isEmpty())
    Swag.require(not device.owns(skin, .Buffer))
    Swag.require(device.owns(renderer.deformation.frame.texture.id, .Texture))
}

// Morph offsets are laid out target by target, vertex by vertex, position then normal then
// tangent, in whole rows.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    let scene    = expect Scene.load(testFixturePath("khronos/animated-morph-cube.glb"))
    expect renderer.upload(ref scene)
    let gpu = ref renderer.deformation.primitives[0]
    Swag.require(not gpu.skin.isValid() and gpu.targetCount == 2)
    Swag.require(gpu.layout[0] == 24 and gpu.layout[1] == 3 and gpu.layout[2] == 1 and gpu.layout[3] == 2)
    let desc = device.texture(gpu.offsets.texture.id)
    Swag.require(desc.format == .Rgba32Float and desc.width == RenderWorld.DeformationRow and desc.height == 1)
}

// Joint influences keep the four heaviest joints of a vertex, renormalized only when some were
// dropped.
#test
{
    var primitive: Primitive
    primitive.positions.add(Vector3{})
    var first, second: SkinInfluences
    let firstJoints: [4] u16  = [1, 2, 3, 4]
    let secondJoints: [4] u16 = [5, 6, 7, 8]
    first.joints.add(firstJoints)
    first.weights.add({0.3, 0.1, 0.2, 0.05})
    second.joints.add(secondJoints)
    second.weights.add({0.25, 0.04, 0.03, 0.03})
    primitive.influences.add(#move first)
    primitive.influences.add(#move second)

    let vertices = buildSkinVertices(ref primitive)
    let vertex   = vertices[0]
    let joints: [4] f32  = [vertex.joints.x, vertex.joints.y, vertex.joints.z, vertex.joints.w]
    let weights: [4] f32 = [vertex.weights.x, vertex.weights.y, vertex.weights.z, vertex.weights.w]
    var total: f32
    for index in 4
    {
        Swag.require(joints[index] == 1 or joints[index] == 2 or joints[index] == 3 or joints[index] == 5)
        total += weights[index]
    }

    Swag.require(Math.isEqualEpsilon(total, 1, 0.0001))
}
