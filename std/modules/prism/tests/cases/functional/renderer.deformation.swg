#global private

using Core, Core.Math, Gpu.Vulkan

// Geometric growth can cross the device limit before the actual row count does.
#test
{
    var device: RecordingDevice
    device.featureSet.maxStorageBufferBytes = 10 * #sizeof(Vector4)
    let gpu: IDevice = ref device
    var buffer: ElementArray
    defer buffer.release(gpu)

    let first = [Vector4{1, 2, 3, 4}, Vector4{5, 6, 7, 8}, Vector4{9, 10, 11, 12},
                 Vector4{13, 14, 15, 16}, Vector4{17, 18, 19, 20}, Vector4{21, 22, 23, 24}]
    expect buffer.write(gpu, first)
    let expanded = [first[0], first[1], first[2], first[3], first[4], first[5],
                    Vector4{25, 26, 27, 28}, Vector4{29, 30, 31, 32}, Vector4{33, 34, 35, 36}]
    expect buffer.writeGrowing(gpu, expanded, 6)
    Swag.require(buffer.count == 10, "optional headroom should fit the single storage binding")
    let data = cast([*] const Vector4, cast(*const void, unwrap device.contents[buffer.buffer.id - 1].buffer))
    for index in 9
    {
        Swag.require(Memory.bytesEqual!{Vector4}(ref data[index], ref expanded[index]))
    }

    let retained = buffer.buffer
    let descriptor = buffer.descriptor
    var oversized: [11] Vector4
    requireError(try buffer.writeGrowing(gpu, oversized, 9), Errors.OverflowError)
    Swag.require(buffer.buffer == retained and buffer.descriptor == descriptor)
}

// A skinned model draws through pipelines whose key has the deformed bit, in every pass that
// draws it. The joint influences sit in their own vertex buffer and each draw names its range
// of the frame's joint matrix array. Uploading another scene releases the deformation data.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.solarSky.enabled = false

    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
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
    let frame = renderer.deformation.frameArray().elements
    Swag.require(device.owns(frame.buffer.id, .Buffer) and
                 frame.descriptor.kind == .Buffer and
                 frame.descriptor.index != 0)
    Swag.require(frame.count == 8 * 3)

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
            else if command.kind == .SetPushConstants and command.dataSize == #sizeof(Shading.DeformedPush)
            {
                deformUniforms += 1
                let uniforms = cast(*const Shading.DeformedPush, ref submission.uniforms[command.dataOffset])
                Swag.require(uniforms.range[1] == 8 and uniforms.range[3] == 0)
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
    Swag.require(device.owns(renderer.deformation.frameArray().elements.buffer.id, .Buffer))
}

// Each view's shadow pipeline has its own cache index. Its skinned casters
// need the deformation bindings even when the shared index describes a static draw.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    var staticScene = texturedSquare({})
    staticScene.materials[0].setTexture(.BaseColor, {})
    expect renderer.upload(ref staticScene)
    Swag.require(not renderer.pipelines.key(0).has(ShaderKey.DeformedBit))
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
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
    var shadowPipelines: HashSet!{u64}
    for ref submission in device.submissions.toSlice()[start until device.submissions.count]
    {
        let commands = submission.commands
        if commands.isEmpty() or commands[0].kind != .BeginDepthPass
        {
            continue
        }

        var pipeline = 0_u64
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

            case .SetPushConstants:
                range = range or command.dataSize == #sizeof(Shading.DeformedPush)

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

// Joint influences keep every set: the first as the vertex attribute, the others in the storage
// array of the primitive, joints then weights, set by set for each vertex.
#test
{
    var primitive: Primitive
    primitive.positions.add(Vector3{})
    primitive.positions.add(Vector3{1, 0, 0})
    var first, second: SkinInfluences
    let firstJoints:   [8] u16 = [1, 2, 3, 4, 9, 10, 11, 12]
    let secondJoints:  [8] u16 = [5, 6, 7, 8, 13, 14, 15, 16]
    first.joints.add(firstJoints)
    first.weights.add({0.3, 0.1, 0.2, 0.05})
    first.weights.add({0.5, 0, 0, 0})
    second.joints.add(secondJoints)
    second.joints.add(secondJoints)
    second.weights.add({0.25, 0.04, 0.03, 0.03})
    second.weights.add({0.5, 0, 0, 0})
    primitive.influences.add(#move first)
    primitive.influences.add(#move second)

    let vertices = buildSkinVertices(ref primitive)
    Swag.require(vertices[0].joints == Vector4{1, 2, 3, 4} and vertices[0].weights == Vector4{0.3, 0.1, 0.2, 0.05})
    Swag.require(vertices[1].joints == Vector4{9, 10, 11, 12} and vertices[1].weights == Vector4{0.5, 0, 0, 0})

    let extra = buildExtraInfluences(ref primitive)
    Swag.require(extra.count == 4)
    Swag.require(extra[0] == Vector4{5, 6, 7, 8} and extra[1] == Vector4{0.25, 0.04, 0.03, 0.03})
    Swag.require(extra[2] == Vector4{13, 14, 15, 16} and extra[3] == Vector4{0.5, 0, 0, 0})
}

// A glTF primitive with eight influences per vertex imports both sets; its upload keeps the
// second in a storage array, and its draws name that array and the number of sets past the first.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    let scene     = expect Scene.load(testFixturePath("skin-eight-influences.gltf"))
    let primitive = ref scene.meshes[0].primitives[0]
    Swag.require(primitive.influences.count == 2 and scene.skins[0].joints.count == 8)
    Swag.require(primitive.influences[1].joints[0] == 4 and primitive.influences[1].weights[0].x == 0.125)

    expect renderer.upload(ref scene)
    let gpu = ref renderer.deformation.primitives[0]
    Swag.require(gpu.extraSets == 1 and gpu.influences.count == primitive.positions.count * 2)
    let stored = cast([*] const Vector4, cast([*] const void, unwrap device.contents[gpu.influences.buffer.id - 1].buffer))
    Swag.require(stored[0] == Vector4{4, 5, 6, 7} and stored[1] == Vector4{0.125, 0.125, 0.125, 0.125})

    // Rendering can move the primitives, so keep the index rather than a view of them.
    let influencesIndex = gpu.influences.descriptor.index

    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let gpuDevice: IDevice = ref device
    let target = expect gpuDevice.createTarget({width: 16, height: 16})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    var named = 0_u32
    for submission in device.framePasses()
    {
        for command in submission.commands where command.kind == .SetPushConstants and command.dataSize == #sizeof(Shading.DeformedPush)
        {
            let uniforms = cast(*const Shading.DeformedPush, ref submission.uniforms[command.dataOffset])
            Swag.require(uniforms.skin[0] == 1 and uniforms.buffers[3] == influencesIndex)
            named += 1
        }
    }

    Swag.require(named != 0)
}

// A skinned node placed several times deforms every placement with the same pose, each in its
// own range, and an animation instance bound to the world drives every placement.
#test
{
    var scene   = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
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
    Swag.require(joints == 8 and world.jointCount(instances[1]) == joints)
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

// Refresh the pose of a node after its first placement is removed and the slot is reused.
#test
{
    var scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    const SkinnedNode = 0_u32
    let mesh  = scene.nodes[SkinnedNode].mesh
    let joint = scene.skins[scene.nodes[SkinnedNode].skin].joints[0]
    for x in [0_f32, 10, 20]
    {
        var placement = Transform3.Identity
        placement.position.x = x
        scene.nodes[SkinnedNode].instances.add(placement)
    }

    var world: RenderWorld
    world.extract(ref scene)
    let removed = world.instanceOf(SkinnedNode)
    let before  = world.localBoxes[world.instancesOf(SkinnedNode)[1].slot]
    world.remove(removed)
    let reused = world.add(mesh, Matrix4x4.createIdentity())
    Swag.require(reused.slot == removed.slot and not world.contains(removed))

    scene.nodes[joint].translation.y += 20
    world.refresh(ref scene, [joint])
    var rebuilt: RenderWorld
    rebuilt.extract(ref scene)
    let controls  = rebuilt.instancesOf(SkinnedNode)
    let instances = world.instancesOf(SkinnedNode)
    Swag.require(instances.count == 3 and controls.count == 3)
    let jointCount = world.jointCount(instances[1])
    Swag.require(jointCount != 0 and world.jointCount(reused) == 0)
    for index in 1 until instances.count
    {
        let surviving = instances[index].slot
        let control   = controls[index].slot
        let current   = world.deformationOf(surviving)
        let expected  = rebuilt.deformationOf(control)
        for column in jointCount * 3
        {
            Swag.require(world.deformation[current.joints + column] == rebuilt.deformation[expected.joints + column])
        }

        let box = world.localBoxes[surviving]
        Swag.require(box.extent.y > before.extent.y)
        Swag.require(box.center == rebuilt.localBoxes[control].center and box.extent == rebuilt.localBoxes[control].extent)
    }
}

// Refresh replaces raw poses with final matrices for every placement. The frame upload
// must use those matrices directly even when the inverse bind moves a vertex.
#test
{
    var scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    const NodeIndex = 0_u32
    let skinIndex = scene.nodes[NodeIndex].skin
    let joint     = scene.skins[skinIndex].joints[0]
    scene.skins[skinIndex].inverseBindMatrices[0] = Matrix4x4.createTranslation({3, 0, 0})
    scene.nodes[NodeIndex].instances.add([Transform3.Identity, Transform3.Identity])

    var device: RecordingDevice
    device.featureSet.compute = false
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    let instances: [2] InstanceHandle = [world.instancesOf(NodeIndex)[0], world.instancesOf(NodeIndex)[1]]
    var poses:     [8] Matrix4x4
    for ref pose in poses
    {
        deref pose = Matrix4x4.createIdentity()
    }

    for instance in instances
    {
        world.setJointPoses(instance, skinIndex, poses)
        Swag.require(world.jointSkin(instance) == skinIndex)
    }

    scene.nodes[joint].translation = {0, 5, 0}
    world.refresh(ref scene, [joint])
    expect renderer.deformation.uploadFrame(ref device, ref world)
    let buffer = renderer.deformation.frameArray().elements.buffer
    let frame  = cast([*] const Vector4, cast([*] const void, unwrap device.contents[buffer.id - 1].buffer))
    for instance in instances
    {
        let first = world.deformationOf(instance.slot).joints
        Swag.require(frame[first] == Vector4{1, 0, 0, 3} and frame[first + 1] == Vector4{0, 1, 0, 5})
        Swag.require(world.jointSkin(instance) == NoSkin)
    }

    Swag.require(renderer.deformation.palettes.isEmpty())
}

// Animated instances give the render world joint poses; the frame upload lists them, one record
// per instance naming its range and its skin's inverse bind matrices, and the palette pass
// completes them in a compute dispatch recorded before any draw.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    expect renderer.upload(ref scene)
    Swag.require(renderer.deformation.palettePipeline.isValid())
    Swag.require(renderer.deformation.skinFirst.count == 2 and renderer.deformation.bindColumns.count == 8 * 3)

    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var instances: [2] AnimationInstance
    for ref instance in instances
    {
        deref instance = AnimationInstance.create(ref rig)
        instance.players.add(AnimationPlayer{clip: 0, time: 0.5})
        instance.attach(ref world)
    }

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let gpu: IDevice = ref device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    let start        = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    // One record per animated instance; the scene instance at rest holds joint matrices and needs none.
    let resources = ref renderer.deformation
    Swag.require(resources.frameArray().pending == 2 and resources.palettes.count == 2)
    for record in resources.palettes
    {
        Swag.require(record.count == 8 and record.inverseBind == 0)
    }

    Swag.require(resources.palettes[0].joints != resources.palettes[1].joints)
    let table = cast([*] const Shading.JointPalette, cast([*] const void, unwrap device.contents[resources.frameArray().palettes.buffer.id - 1].buffer))
    Swag.require(table[1].joints == resources.palettes[1].joints)

    // The dispatch, one workgroup per record, precedes every deformed draw of the frame.
    var dispatched, deformed, drawn: bool
    var pipeline = 0_u64
    for submission in device.submissions.toSlice()[start until device.submissions.count]
    {
        for command in submission.commands
        {
            switch command.kind
            {
            case .SetPipeline:
                pipeline = command.pipeline.id

            case .Dispatch:
                if pipeline == resources.palettePipeline.id
                {
                    Swag.require(not drawn, "a deformed draw precedes the palette pass")
                    Swag.require(command.groups[0] == 2 and command.groups[1] == 1)
                    dispatched = true
                }

            case .SetPushConstants:
                deformed = deformed or command.dataSize == #sizeof(Shading.DeformedPush)

            case .DrawIndexed:
                drawn = drawn or deformed

            default:
                break
            }
        }
    }

    Swag.require(dispatched and drawn)
}

// Without compute, the frame upload completes the joint poses on the CPU: the array the passes
// read holds the joint matrices, the inverse bind matrix of each joint before its pose.
#test
{
    var device: RecordingDevice
    device.featureSet.compute = false
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    expect renderer.upload(ref scene)
    Swag.require(not renderer.deformation.palettePipeline.isValid())

    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.root = Matrix4x4.createTranslation({40, 0, 0})
    instance.players.add(AnimationPlayer{clip: 0, time: 0.4})
    instance.attach(ref world)

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let gpu: IDevice = ref device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.deformation.frameArray().pending == 0 and renderer.deformation.palettes.count == 1)

    var meshNode = Swag.U32.Max
    for node, index in scene.nodes where node.mesh != NoMesh
    {
        meshNode = cast(u32, index)
    }

    let frame   = cast([*] const Vector4, cast([*] const void, unwrap device.contents[renderer.deformation.frameArray().elements.buffer.id - 1].buffer))
    let first   = renderer.deformation.palettes[0].joints
    let skin    = ref scene.skins[0]
    let inverse = instance.nodeWorld(meshNode).inverted()
    for joint, position in skin.joints
    {
        let matrix   = skin.inverseBindMatrices[position].multiplied(instance.nodeWorld(joint).multiplied(inverse))
        let expected = jointColumns(matrix)
        for column in 3_u32
        {
            let value = frame[first + position * 3 + column]
            let error = (value - expected[column]).absolute()
            let scale = 1 + expected[column].absolute().length()
            Swag.require(Math.max(Math.max(error.x, error.y), Math.max(error.z, error.w)) <= 0.0001 * scale)
        }
    }
}

// Mixed palettes share a storage buffer without overlapping, and a reused slot keeps its range
// only while the new palette fits.
#test
{
    let scene = texturedSquare({})
    var world: RenderWorld
    world.extract(ref scene)
    let transform   = Matrix4x4.createIdentity()
    let first       = world.addDeformed(0, transform, jointCount: 1, weightCount: 5)
    let second      = world.addDeformed(0, transform, jointCount: 2, weightCount: 1)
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
    let smaller      = world.addDeformed(0, transform, jointCount: 1, weightCount: 1)
    let smallerRange = world.deformationOf(smaller.slot)
    Swag.require(smaller.slot == first.slot and smallerRange.joints == firstRange.joints)
    Swag.require(world.deformationData().count == 12)
    Swag.require(world.deformationData()[smallerRange.weights].x == 0)

    world.remove(smaller)
    let larger      = world.addDeformed(0, transform, jointCount: 3, weightCount: 1)
    let largerRange = world.deformationOf(larger.slot)
    Swag.require(larger.slot == first.slot and largerRange.joints == 12 and largerRange.weights == 21)
    Swag.require(world.deformationData().count == 22)
    Swag.require(world.deformationData()[secondRange.weights].x == 0.25)
}

// Returns the constants of every deformed draw `device` submitted since `start`.
func deformedDraws(device: *RecordingDevice, start: u64)->Array!{Shading.DeformedPush}
{
    var result: #returntype
    for ref submission in device.submissions.toSlice()[start until device.submissions.count]
    {
        for command in submission.commands where command.kind == .SetPushConstants and command.dataSize == #sizeof(Shading.DeformedPush)
        {
            result.add(deref cast(*const Shading.DeformedPush, ref submission.uniforms[command.dataOffset]))
        }
    }

    return result
}

// Every camera of a batch draws the poses of the batch and measures their motion from those of the
// batch before, and the palette pass completes the shared joints only once.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    expect renderer.upload(ref scene)
    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add(AnimationPlayer{clip: 0, time: 0.25})
    instance.attach(ref world)

    let first  = expect gpu.createTarget({width: 32, height: 24})
    let second = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(first)
    defer gpu.destroyTarget(second)
    var camera: OrbitCamera
    camera.fit(world.bounds())
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: first,  settings: renderer.settings},
        {view: renderer.createView(), camera: camera, target: second, settings: renderer.settings}]

    var previous = 0_u32
    for batch in 3
    {
        let start = device.submissions.count
        expect renderer.renderViews(ref world, views)
        let current = renderer.deformation.frameArray().elements.descriptor.index
        let draws   = deformedDraws(ref device, start)
        Swag.require(draws.count >= 2)
        for uniforms in draws
        {
            Swag.require(uniforms.buffers[0] == current, "a camera draws other poses than the batch")
            Swag.require(not batch or uniforms.buffers[2] == previous, "a camera lost the poses of the last batch")
        }

        var palettes = 0_u32
        var pipeline = 0_u64
        for ref submission in device.submissions.toSlice()[start until device.submissions.count]
        {
            for command in submission.commands
            {
                if command.kind == .SetPipeline
                {
                    pipeline = command.pipeline.id
                }
                else if command.kind == .Dispatch and pipeline == renderer.deformation.palettePipeline.id
                {
                    palettes += 1
                }
            }
        }

        Swag.require(palettes == 1, "the batch completes its shared joints more than once")
        previous = current
    }
}

// An instance added between two frames extends the pose array: the instances that were there keep
// their previous poses, and the draws know where the older array ends. The poses of another world
// are never taken for previous ones.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    let scene           = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    expect renderer.deformation.uploadFrame(gpu, ref world)
    expect renderer.deformation.uploadFrame(gpu, ref world)
    let before = renderer.deformation.captured()
    let held   = cast(u32, world.deformationData().count)
    Swag.require(held != 0 and before.previous != before.frame and before.shared == held)

    let rig      = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add(AnimationPlayer{clip: 0, time: 0.25})
    instance.attach(ref world)
    Swag.require(world.deformationData().count > held)
    expect renderer.deformation.uploadFrame(gpu, ref world)
    let grown = renderer.deformation.captured()
    Swag.require(grown.previous == before.frame, "a new instance dropped the previous poses of the others")
    Swag.require(grown.shared == held)

    var other: RenderWorld
    other.extract(ref scene)
    for _ in 2
    {
        var added = AnimationInstance.create(ref rig)
        added.players.add(AnimationPlayer{clip: 0, time: 0.5})
        added.attach(ref other)
    }

    Swag.require(other.deformationData().count > world.deformationData().count)
    expect renderer.deformation.uploadFrame(gpu, ref other)
    let replaced = renderer.deformation.captured()
    Swag.require(replaced.previous == replaced.frame, "the poses of another world became previous ones")
}
