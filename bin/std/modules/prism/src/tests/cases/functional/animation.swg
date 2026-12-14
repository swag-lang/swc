#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Poses Khronos sample models and compares the result with values computed by an independent
// implementation of the glTF 2.0 animation rules (keyframe search, slerp, the cubic Hermite spline
// with tangents scaled by the keyframe interval, and skinning with inverse bind matrices), run
// on the same files outside the repository.

// Returns an instance of `rig` playing clip `clip` at `time` without looping.
func posed(rig: *const AnimationRig, clip: u32, time: f32)->AnimationInstance
{
    var result = AnimationInstance.create(rig)
    result.players.add(AnimationPlayer{clip: clip, time: time, looping: false})
    var world: RenderWorld
    result.evaluate(ref world)
    return result
}

// Returns the index of the node named `name`.
func nodeIndex(scene: Scene, name: string)->u32
{
    for node, index in scene.nodes where node.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false)
    return 0
}

// Returns the index of the clip named `name`.
func clipIndex(scene: Scene, name: string)->u32
{
    for animation, index in scene.animations where animation.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false)
    return 0
}

// Requires two rotations to be equal up to sign.
func requireRotation(actual, expected: Quaternion)
{
    Swag.require(Math.abs(Math.abs(actual.dot(expected)) - 1) < 0.0001)
}

// Step, linear and cubic spline keyframes of translation, rotation and scale, inside the clip and
// beyond both ends.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/interpolation-test.glb"))
    let rig   = AnimationRig.create(ref scene)
    Swag.require(rig.clipCount() == 9)

    func scaleAt(rig: *const AnimationRig, scene: Scene, clip, node: string, time: f32)->Vector3
    {
        let instance = posed(rig, clipIndex(scene, clip), time)
        return instance.nodePose(nodeIndex(scene, node)).scale
    }

    func rotationAt(rig: *const AnimationRig, scene: Scene, clip, node: string, time: f32)->Quaternion
    {
        let instance = posed(rig, clipIndex(scene, clip), time)
        return instance.nodePose(nodeIndex(scene, node)).rotation
    }

    func translationAt(rig: *const AnimationRig, scene: Scene, clip, node: string, time: f32)->Vector3
    {
        let instance = posed(rig, clipIndex(scene, clip), time)
        return instance.nodePose(nodeIndex(scene, node)).position
    }

    requireVector(scaleAt(ref rig, scene, "Linear Scale", "Cube.001", 0.3), {0.4, 0.4, 0.4})
    requireVector(scaleAt(ref rig, scene, "Linear Scale", "Cube.001", 1.25), {0.5, 0.5, 0.5})
    requireVector(scaleAt(ref rig, scene, "CubicSpline Scale", "Cube.002", 0.3), {0.352, 0.352, 0.352})
    requireVector(scaleAt(ref rig, scene, "CubicSpline Scale", "Cube.002", 1.6), {0.104, 0.104, 0.104})
    requireVector(scaleAt(ref rig, scene, "CubicSpline Scale", "Cube.002", -1), {1, 1, 1})
    requireVector(scaleAt(ref rig, scene, "CubicSpline Scale", "Cube.002", 3), {1, 1, 1})
    requireVector(scaleAt(ref rig, scene, "Step Scale", "Cube", 0.7), {0, 0, 0})
    requireVector(scaleAt(ref rig, scene, "Step Scale", "Cube", 1.25), {1, 1, 1})

    requireRotation(rotationAt(ref rig, scene, "Linear Rotation", "Cube.005", 0.3), {0, 0, -0.233445, 0.97237})
    requireRotation(rotationAt(ref rig, scene, "Linear Rotation", "Cube.005", 1.25), {0, 0, -0.83147, 0.55557})
    requireRotation(rotationAt(ref rig, scene, "CubicSpline Rotation", "Cube.004", 0.3), {0, 0, -0.258505, 0.96601})
    requireRotation(rotationAt(ref rig, scene, "CubicSpline Rotation", "Cube.004", 0.7), {0, 0, -0.495265, 0.868742})
    requireRotation(rotationAt(ref rig, scene, "CubicSpline Rotation", "Cube.004", 1.6), {0, 0, -0.922148, 0.386837})
    requireRotation(rotationAt(ref rig, scene, "CubicSpline Rotation", "Cube.004", 3), {0, 0, -1, 0})
    requireRotation(rotationAt(ref rig, scene, "Step Rotation", "Cube.003", 0.7), {0, 0, -0.382683, 0.92388})
    requireRotation(rotationAt(ref rig, scene, "Step Rotation", "Cube.003", 1.6), {0, 0, -0.92388, 0.382683})

    requireVector(translationAt(ref rig, scene, "Linear Translation", "Cube.009", 0.3), {-3.4, 9.2, 0})
    requireVector(translationAt(ref rig, scene, "CubicSpline Translation", "Cube.008", 0.7), {3.4, 9.392, 0})
    requireVector(translationAt(ref rig, scene, "CubicSpline Translation", "Cube.008", 1.6), {3.4, 10.384, 0})
    requireVector(translationAt(ref rig, scene, "Step Translation", "Cube.006", 1.25), {0, 6.8, 0})

    // A node no clip drives keeps its rest pose, and its world transform follows its parents.
    let instance = posed(ref rig, clipIndex(scene, "Linear Translation"), 0.3)
    requireVector(instance.nodeWorld(nodeIndex(scene, "Cube.001")).transformPoint({0, 0, 0}), {-3.4, 0, 0})
}

// Morph weights follow their animation, and the render world instance gets them with a box that
// holds the morphed cube.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/animated-morph-cube.glb"))
    let rig   = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let handle = world.instanceOf(0)
    Swag.require(world.morphWeightCount(handle) == 2 and world.jointCount(handle) == 0)

    var instance = AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add(AnimationPlayer{clip: 0, time: 1, looping: false})
    instance.evaluate(ref world)
    let weights = instance.morphWeights(0)
    Swag.require(Math.isEqualEpsilon(weights[0], 0.683594, 0.0001) and Math.isEqualEpsilon(weights[1], 0, 0.0001))

    let element = world.deformationOf(handle.slot).weights
    let data    = world.deformationData()
    Swag.require(Math.isEqualEpsilon(data[element].x, 0.683594, 0.0001))

    instance.players[0].time = 2.5
    instance.evaluate(ref world)
    Swag.require(Math.isEqualEpsilon(world.deformationData()[element].x, 0.441, 0.0001))
    Swag.require(Math.isEqualEpsilon(world.deformationData()[element].y, 0.559, 0.0001))

    // The box grows by the weighted offsets: the second target pushes faces outward.
    let local = WorldBox.from(scene.meshes[0].bounds())
    let box   = world.localBoxes[handle.slot]
    Swag.require(box.extent.x >= local.extent.x and
                 box.extent.y >= local.extent.y and
                 box.extent.z >= local.extent.z)
}

// Skinned vertices, skinned on the CPU with the joint matrices of the render world, land where the
// reference skinning puts them, at rest and in motion.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/rigged-figure.glb"))
    let rig   = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let proxy  = nodeIndex(scene, "Proxy")
    let handle = world.instanceOf(proxy)
    Swag.require(world.jointCount(handle) == 19)
    Swag.require(world.morphWeightCount(handle) == 0)

    let primitive = ref scene.meshes[scene.nodes[proxy].mesh].primitives[0]

    // Returns the world position of vertex `vertex` skinned with the joint matrices of `world`,
    // completing joint poses with the inverse bind matrices of `scene` as the renderer does.
    func skinned(scene: *const Scene, world: *RenderWorld, handle: InstanceHandle, primitive: *const Primitive, vertex: u64)->Vector3
    {
        let data            = world.deformationData()
        let first           = world.deformationOf(handle.slot).joints
        let skin            = world.jointSkin(handle)
        let position        = primitive.positions[vertex]
        let point           = Vector4{position.x, position.y, position.z, 1}
        let set             = ref primitive.influences[0]
        let weights         = set.weights[vertex]
        let weight: [4] f32 = [weights.x, weights.y, weights.z, weights.w]
        var result: Vector3
        for influence in 4
        {
            let joint   = set.joints[vertex * 4 + influence]
            let element = first + joint * 3
            var columns: [3] Vector4 = [data[element], data[element + 1], data[element + 2]]
            if skin != NoSkin
            {
                columns = jointMatrixColumns(columns, jointColumns(scene.skins[skin].inverseBindMatrices[joint]))
            }

            result += Vector3{columns[0].dot(point), columns[1].dot(point), columns[2].dot(point)} * weight[influence]
        }

        return world.transform(handle).transformPoint(result)
    }

    // Extraction alone skins the rest pose, with joint matrices.
    Swag.require(world.jointSkin(handle) == NoSkin)
    Swag.require(skinned(ref scene, ref world, handle, primitive, 0).isEqualEpsilon({-0.09163, 1.126, -0.09163}, 0.0002))
    Swag.require(skinned(ref scene, ref world, handle, primitive, 100).isEqualEpsilon({-0.04203, 1.126, 0.04203}, 0.0002))

    var instance = AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add(AnimationPlayer{clip: 0, time: 0.6, looping: false})
    instance.evaluate(ref world)
    Swag.require(skinned(ref scene, ref world, handle, primitive, 0).isEqualEpsilon({-0.09892, 1.12407, -0.09182}, 0.0002))
    Swag.require(skinned(ref scene, ref world, handle, primitive, 100).isEqualEpsilon({-0.04407, 1.1247, 0.04202}, 0.0002))
    Swag.require(skinned(ref scene, ref world, handle, primitive, 200).isEqualEpsilon({-0.11993, 0.60442, -0.09122}, 0.0002))

    // The culling box holds every skinned vertex.
    let box = world.bounds()
    for vertex in primitive.positions.count
    {
        let point = skinned(ref scene, ref world, handle, primitive, vertex)
        Swag.require(point.x >= box.min.x - 0.0001 and
                     point.y >= box.min.y - 0.0001 and
                     point.z >= box.min.z - 0.0001)
        Swag.require(point.x <= box.max.x + 0.0001 and
                     point.y <= box.max.y + 0.0001 and
                     point.z <= box.max.z + 0.0001)
    }
}

// Players advance, loop and clamp, and two players blend by weight.
#test
{
    var player = AnimationPlayer{clip: 0}
    player.advance(2.5, 2)
    Swag.require(Math.isEqualEpsilon(player.time, 0.5, 0.0001))
    player.speed = -1
    player.advance(1, 2)
    Swag.require(Math.isEqualEpsilon(player.time, 1.5, 0.0001))
    player.looping = false
    player.speed   = 1
    player.advance(5, 2)
    Swag.require(player.time == 2)
    player.paused = true
    player.advance(-5, 2)
    Swag.require(player.time == 2)

    let scene    = expect Scene.load(testFixturePath("khronos/interpolation-test.glb"))
    let rig      = AnimationRig.create(ref scene)
    var world: RenderWorld
    var instance = AnimationInstance.create(ref rig)
    let node     = nodeIndex(scene, "Cube.009")
    instance.players.add(AnimationPlayer{clip: clipIndex(scene, "Linear Translation"), time: 0.3, weight: 0.5, looping: false})
    instance.evaluate(ref world)

    // Half the clip, half the rest pose.
    requireVector(instance.nodePose(node).position, {-3.4, (9.2 + 6.8) / 2, 0})

    // Two clips at half weight each: the other clip leaves this node at rest.
    instance.players.add(AnimationPlayer{clip: clipIndex(scene, "Linear Scale"), time: 0.3, weight: 0.5, looping: false})
    instance.evaluate(ref world)
    requireVector(instance.nodePose(node).position, {-3.4, (9.2 + 6.8) / 2, 0})
    requireVector(instance.nodePose(nodeIndex(scene, "Cube.001")).scale, {0.7, 0.7, 0.7})
}

// Many instances attached to one world evaluate in parallel to the same result as one by one.
#test
{
    let scene = expect Scene.load(testFixturePath("khronos/fox.glb"))
    let rig   = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    const Count = 40
    var instances: Array!{*AnimationInstance}
    for index in Count
    {
        let instance = Memory.new!{AnimationInstance}()
        deref instance = AnimationInstance.create(ref rig)
        instance.root  = Matrix4x4.createTranslation({cast(f32, index) * 200, 0, 0})
        instance.players.add(AnimationPlayer{clip: cast(u32, index % 3), time: cast(f32, index) * 0.05})
        instance.attach(ref world)
        instances.add(instance)
    }

    defer
    {
        for instance in instances
        {
            Memory.delete(instance)
        }
    }

    var animator: Animator
    animator.batchSize = 3
    expect animator.evaluate(instances.toSlice(), ref world, 0.1)

    // Compare with a sequential evaluation of a copy.
    for index in Count
    {
        var single = AnimationInstance.create(ref rig)
        single.root = instances[index].root
        single.players.add(instances[index].players[0])
        var alone: RenderWorld
        single.evaluate(ref alone)
        let joint = rig.skins[0].joints[5]
        requireMatrix(single.nodeWorld(joint), instances[index].nodeWorld(joint))
        Swag.require(Math.isEqualEpsilon(instances[index].players[0].time, wrapTime(cast(f32, index) * 0.05 + 0.1, rig.duration(cast(u32, index % 3)), true), 0.0001))
    }

    Swag.require(world.instanceCount() == Count + 1)
}

// A carrier moved two units along X and turned a quarter around Y over two seconds, holding a
// firefly light one unit along its X axis, and a hidden child holding a light.
func fireflyScene()->Scene
{
    var result: #returntype
    result.lights.add(Light{kind: .Spot, intensity: 5})

    var carrier = Node{name: "Carrier"}
    carrier.children.add(1)
    carrier.children.add(2)
    result.nodes.add(#move carrier)
    result.nodes.add(Node{name: "Firefly", light: 0, translation: {1, 0, 0}})
    result.nodes.add(Node{name: "Hidden", light: 0, visible: false})
    result.roots.add(0)

    let half = Math.sqrt(0.5_f32)
    var clip: Animation
    clip.name = "Fly"
    let times: [2] f32 = [0, 2]
    var move = AnimationSampler{components: 3}
    move.times.add(times)
    let positions: [6] f32 = [0, 0, 0, 4, 0, 0]
    move.values.add(positions)
    var turn = AnimationSampler{components: 4}
    turn.times.add(times)
    let rotations: [8] f32 = [0, 0, 0, 1, 0, half, 0, half]
    turn.values.add(rotations)
    clip.samplers.add(#move move)
    clip.samplers.add(#move turn)
    clip.channels.add(AnimationChannel{node: 0, path: .Translation, sampler: 0})
    clip.channels.add(AnimationChannel{node: 0, path: .Rotation, sampler: 1})
    result.animations.add(#move clip)
    return result
}

// A light under an animated node follows the clip, in position and direction, whether the
// instance takes over the lights of an extracted world or adds its own; a hidden node's light
// stays out of both.
#test
{
    let scene = fireflyScene()
    let rig   = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.lightCount() == 1 and not world.lightOf(2).isValid())
    let light = world.lightOf(1)
    requireVector(world.lightPosition(light), {1, 0, 0})

    // At 0, 1 and 2 seconds the carrier stands at 0, 2 and 4 along X, turned 0, 45 and 90 degrees:
    // the light's offset (1, 0, 0) turns to (cos a, 0, -sin a), its axis -Z to (-sin a, 0, -cos a).
    let half     = Math.sqrt(0.5_f32)
    var instance = AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add(AnimationPlayer{clip: 0, looping: false})
    instance.evaluate(ref world)
    requireVector(world.lightPosition(light), {1, 0, 0})
    requireVector(world.lightDirection(light), {0, 0, -1})

    instance.players[0].time = 1
    instance.evaluate(ref world)
    requireVector(world.lightPosition(light), {2 + half, 0, -half})
    requireVector(world.lightDirection(light), {-half, 0, -half})

    instance.players[0].time = 2
    instance.evaluate(ref world)
    requireVector(world.lightPosition(light), {4, 0, -1})
    requireVector(world.lightDirection(light), {-1, 0, 0})
    Swag.require(world.lightCount() == 1)

    // An attached copy, placed by its root and advanced by an animator, adds its own light.
    var copies: RenderWorld
    var copy = AnimationInstance.create(ref rig)
    copy.root = Matrix4x4.createTranslation({0, 10, 0})
    copy.players.add(AnimationPlayer{clip: 0, looping: false})
    copy.attach(ref copies)
    Swag.require(copies.lightCount() == 1)
    let copied = LightHandle{0, 1}
    requireVector(copies.lightPosition(copied), {1, 10, 0})

    var animator:  Animator
    let instances: [1] *AnimationInstance = [ref copy]
    expect animator.evaluate(instances, ref copies, 1)
    requireVector(copies.lightPosition(copied), {2 + half, 10, -half})

    copy.detach(ref copies)
    Swag.require(copies.lightCount() == 0)
}
