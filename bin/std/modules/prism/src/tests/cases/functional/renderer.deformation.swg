#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A skinned model draws through pipelines whose key has the deformed bit, in every pass that
// draws it. The joint influences sit in their own vertex buffer and each draw names its range
// of the frame's joint matrix array. Uploading another scene releases the deformation data.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.solarSky.enabled = false

    let scene = expect Scene.load(testFixturePath("khronos/rigged-figure.glb"))
    expect renderer.upload(ref scene)
    Swag.require(renderer.deformation.deforms(0))
    Swag.require(renderer.deformation.primitives[0].skin.isValid())

    var world: RenderWorld
    world.extract(ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let gpu: IDevice = ref device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    // The frame array is a storage buffer holding three columns per joint in the buffer table.
    let frame = renderer.deformation.frame
    Swag.require(device.owns(frame.buffer.id, .Buffer) and
                 frame.descriptor.kind == .Buffer and
                 frame.descriptor.index != 0)
    Swag.require(frame.count == 19 * 3)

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
                Swag.require(uniforms.buffers[0] == frame.descriptor.index and uniforms.buffers[1] == 0)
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
    Swag.require(device.owns(renderer.deformation.frame.buffer.id, .Buffer))
}

// Each view's shadow pipeline has its own cache index. Its skinned casters
// need the deformation bindings even when the shared index describes a static draw.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.solarSky.enabled = false
    var staticScene = texturedSquare({})
    staticScene.materials[0].setTexture(.BaseColor, {})
    expect renderer.upload(ref staticScene)
    Swag.require(not renderer.pipelines.key(0).has(ShaderKey.DeformedBit))
    let scene = expect Scene.load(testFixturePath("khronos/rigged-figure.glb"))
    expect renderer.upload(ref scene)

    let first  = expect gpu.createTarget({width: 32, height: 24})
    let second = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(first)
    defer gpu.destroyTarget(second)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight(Light{kind: .Directional, intensity: 3}, Matrix4x4.createIdentity())
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: first,  settings: renderer.settings},
        {view: renderer.createView(), camera: camera, target: second, settings: renderer.settings}]
    views[1].settings.shadows.depthBias += 1
    views[1].camera.orbit(Angle.fromDegrees(4), Angle.fromDegrees(0))

    let start = device.submissions.count
    expect renderer.renderViews(ref world, views)
    var shadowPipelines: HashSet!{u32}
    for ref submission in device.submissions.toSlice()[start until device.submissions.count]
    {
        let commands = submission.commands
        if commands.isEmpty() or commands[0].kind != .BeginDepthPass
        {
            continue
        }

        var pipeline = 0_u32
        var skin, range: bool
        for command in commands
        {
            switch command.kind
            {
            case .SetPipeline:
                pipeline = command.pipeline.id
            case .SetVertexBuffer:
                if command.slot == DeformationResources.SkinSlot
                {
                    skin = command.buffer == renderer.deformation.primitives[0].skin
                }
            case .SetUniforms:
                range = range or command.slot == renderer.deformation.binding
            case .DrawIndexed:
                Swag.require(skin and range, "the shadow draw did not bind the skinned caster")
                discard shadowPipelines.add(pipeline)
                skin  = false
                range = false
            default:
                break
            }
        }
    }

    Swag.require(shadowPipelines.count == 2)
}

// Morph offsets are laid out target by target, vertex by vertex, position then normal then
// tangent, in whole rows.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    renderer.settings.screenSpace.enabled = false
    let scene = expect Scene.load(testFixturePath("khronos/animated-morph-cube.glb"))
    expect renderer.upload(ref scene)
    let gpu = ref renderer.deformation.primitives[0]
    Swag.require(not gpu.skin.isValid() and gpu.targetCount == 2)
    Swag.require(gpu.layout[0] == 24 and gpu.layout[1] == 3 and gpu.layout[2] == 1 and gpu.layout[3] == 2)
    Swag.require(device.owns(gpu.offsets.buffer.id, .Buffer) and gpu.offsets.count == RenderWorld.DeformationRow)
}

// Joint influences keep the four heaviest joints of a vertex, renormalized only when some were
// dropped.
#test
{
    var primitive: Primitive
    primitive.positions.add(Vector3{})
    var first, second: SkinInfluences
    let firstJoints:   [4] u16 = [1, 2, 3, 4]
    let secondJoints:  [4] u16 = [5, 6, 7, 8]
    first.joints.add(firstJoints)
    first.weights.add({0.3, 0.1, 0.2, 0.05})
    second.joints.add(secondJoints)
    second.weights.add({0.25, 0.04, 0.03, 0.03})
    primitive.influences.add(#move first)
    primitive.influences.add(#move second)

    let vertices         = buildSkinVertices(ref primitive)
    let vertex           = vertices[0]
    let joints:  [4] f32 = [vertex.joints.x, vertex.joints.y, vertex.joints.z, vertex.joints.w]
    let weights: [4] f32 = [vertex.weights.x, vertex.weights.y, vertex.weights.z, vertex.weights.w]
    var total:   f32
    for index in 4
    {
        Swag.require(joints[index] == 1 or joints[index] == 2 or joints[index] == 3 or joints[index] == 5)
        total += weights[index]
    }

    Swag.require(Math.isEqualEpsilon(total, 1, 0.0001))
}

// A skinned node placed several times deforms every placement with the same pose, each in its
// own range, and an animation instance bound to the world drives every placement.
#test
{
    var scene   = expect Scene.load(testFixturePath("khronos/rigged-figure.glb"))
    var skinned = Swag.U32.Max
    for node, index in scene.nodes where node.mesh != NoMesh and node.skin != NoSkin
    {
        skinned = cast(u32, index)
    }

    Swag.require(skinned != Swag.U32.Max)
    var offset = Transform3.Identity
    offset.position = {10, 0, 0}
    scene.nodes[skinned].instances.add(Transform3.Identity)
    scene.nodes[skinned].instances.add(offset)

    var world: RenderWorld
    world.extract(ref scene)
    let instances = world.instancesOf(skinned)
    Swag.require(instances.count == 2)
    let first  = world.deformationOf(instances[0].slot)
    let second = world.deformationOf(instances[1].slot)
    let joints = world.jointCount(instances[0])
    Swag.require(joints == 19 and world.jointCount(instances[1]) == joints)
    Swag.require(second.joints == first.joints + joints * 3)
    for element in joints * 3
    {
        Swag.require(world.deformation[first.joints + element] == world.deformation[second.joints + element])
    }

    let extent0 = world.boxes[instances[0].slot].extent
    let extent1 = world.boxes[instances[1].slot].extent
    Swag.require(extent0.x > 0 and
                 Math.abs(extent0.x - extent1.x) < 0.001 and
                 Math.abs(extent0.z - extent1.z) < 0.001)

    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, time: 0.5})
    pose.evaluate(ref world)
    let moved0 = world.deformationOf(instances[0].slot)
    let moved1 = world.deformationOf(instances[1].slot)
    for element in joints * 3
    {
        Swag.require(world.deformation[moved0.joints + element] == world.deformation[moved1.joints + element])
    }

    let expected = world.transform(instances[0]).transformPoint({10, 0, 0})
    let placed   = world.transform(instances[1]).transformPoint({0, 0, 0})
    Swag.require((placed - expected).length() < 0.001)
}

// Mixed palettes share a storage buffer without overlapping, and a reused slot keeps its range
// only while the new palette fits.
#test
{
    let scene = texturedSquare({})
    var world: RenderWorld
    world.extract(ref scene)
    let transform = Matrix4x4.createIdentity()
    let first  = world.addDeformed(0, transform, jointCount: 1, weightCount: 5)
    let second = world.addDeformed(0, transform, jointCount: 2, weightCount: 1)
    let firstRange  = world.deformationOf(first.slot)
    let secondRange = world.deformationOf(second.slot)
    Swag.require(firstRange.joints == 0 and firstRange.weights == 3)
    Swag.require(secondRange.joints == 5 and secondRange.weights == 11)
    Swag.require(world.deformationData().count == 12)

    world.setMorphWeights(first, [0, 0, 0, 0, 0.75])
    world.setMorphWeights(second, [0.25])
    Swag.require(world.deformationData()[firstRange.weights + 1].x == 0.75)
    Swag.require(world.deformationData()[secondRange.weights].x == 0.25)
    Swag.require(world.deformationData()[secondRange.joints] == Vector4{1, 0, 0, 0})

    world.remove(first)
    let smaller = world.addDeformed(0, transform, jointCount: 1, weightCount: 1)
    let smallerRange = world.deformationOf(smaller.slot)
    Swag.require(smaller.slot == first.slot and smallerRange.joints == firstRange.joints)
    Swag.require(world.deformationData().count == 12)
    Swag.require(world.deformationData()[smallerRange.weights].x == 0)

    world.remove(smaller)
    let larger = world.addDeformed(0, transform, jointCount: 3, weightCount: 1)
    let largerRange = world.deformationOf(larger.slot)
    Swag.require(larger.slot == first.slot and largerRange.joints == 12 and largerRange.weights == 21)
    Swag.require(world.deformationData().count == 22)
    Swag.require(world.deformationData()[secondRange.weights].x == 0.25)
}
