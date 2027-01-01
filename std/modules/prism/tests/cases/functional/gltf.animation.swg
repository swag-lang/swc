#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// A local eight-joint scene imports its clip and samples the same translation at its keyframes.
#test
{
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    Swag.require(scene.skins.count == 1 and scene.skins[0].joints.count == 8)
    Swag.require(scene.animations.count == 1 and scene.animations[0].name == "JointMove")
    Swag.require(scene.animations[0].channels.count == 1)
    Swag.require(scene.animations[0].channels[0].path == .Translation)
    Swag.require(scene.animations[0].samplers[0].interpolation == .Linear)
    Swag.require(Math.isEqualEpsilon(scene.animations[0].duration(), 1, Tolerance))

    let rig      = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add(AnimationPlayer{clip: 0, time: 0.5, looping: false})
    var world: RenderWorld
    instance.evaluate(ref world)
    requireVector(instance.nodePose(1).position, {0, 0.5, 0})
}

// A held pose matches a fresh evaluation through edits, and restores external changes to
// the world even when sampling the same player again.
#test
{
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    let rig = AnimationRig.create(ref scene)
    var world, referenceWorld: RenderWorld
    world.extract(ref scene)
    referenceWorld.extract(ref scene)
    var pose = AnimationInstance.create(ref rig)
    var reference = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    reference.bind(ref referenceWorld)
    pose.players.add(AnimationPlayer{clip: 0, time: 0.5, paused: true})
    reference.players.add(AnimationPlayer{clip: 0, time: 0.5, paused: true})

    for step in 12
    {
        if step == 2
        {
            pose.players[0].time = 0.8
            reference.players[0].time = 0.8
        }
        if step == 3
        {
            pose.players[0].weight = 0.5
            reference.players[0].weight = 0.5
        }
        if step == 4
        {
            pose.root = Matrix4x4.createTranslation({1, 2, 3})
            reference.root = pose.root
        }
        if step == 5
        {
            var joints: [8] Matrix4x4
            for ref joint in joints
            {
                deref joint = Matrix4x4.createTranslation({3, 0, 0})
            }
            world.setJointMatrices(world.instanceOf(0), joints)
            referenceWorld.setJointMatrices(referenceWorld.instanceOf(0), joints)
        }
        if step == 6
        {
            pose.players.add(AnimationPlayer{clip: 0, time: 0.2, weight: 0.3})
            reference.players.add(AnimationPlayer{clip: 0, time: 0.2, weight: 0.3})
        }
        if step == 7
        {
            discard pose.players.popBack()
            discard reference.players.popBack()
        }
        if step == 8
        {
            pose.players[0].clip = NoAnimation
            reference.players[0].clip = NoAnimation
        }
        if step == 9
        {
            world.clear()
            referenceWorld.clear()
            world.extract(ref scene)
            referenceWorld.extract(ref scene)
            pose.bind(ref world)
            reference.bind(ref referenceWorld)
        }
        if step == 10
        {
            pose.players[0].clip = 0
            reference.players[0].clip = 0
            pose.players[0].paused = false
            reference.players[0].paused = false
        }

        reference.cachedPose = false
        pose.evaluate(ref world)
        reference.evaluate(ref referenceWorld)
        Swag.require(world.transforms.toSlice() == referenceWorld.transforms.toSlice())
        Swag.require(world.boxes.toSlice() == referenceWorld.boxes.toSlice())
        Swag.require(world.deformationData() == referenceWorld.deformationData())
        for node in scene.nodes.count
        {
            let a = pose.nodeWorld(cast(u32, node))
            let b = reference.nodeWorld(cast(u32, node))
            Swag.require(Memory.bytesEqual(ref a, ref b))
        }
    }
}

// Cameras remain usable after import, including a camera moved by an animated parent.
#test
{
    var scene: Scene
    scene.cameras.add(Camera{name: String.from("Shared lens"), verticalFov: Angle.fromDegrees(39)})
    scene.nodes.add(Node{camera: 0, name: String.from("Street"), translation: {0, 2, 1}})
    scene.nodes.add(Node{camera: 0, translation: {0, 3, 5}})
    scene.nodes.add(Node{translation: {3, 0, 0}, scale: {2, 2, 2}})
    scene.nodes[2].children.add(0)
    scene.roots.add(2)
    scene.roots.add(1)

    var translation = AnimationSampler{components: 3}
    translation.times.add([0_f32, 2_f32])
    translation.values.add([3_f32, 0_f32, 0_f32, 7_f32, 0_f32, 0_f32])
    var rotation = AnimationSampler{components: 4}
    rotation.times.add([0_f32, 2_f32])
    rotation.values.add([0_f32, 0_f32, 0_f32, 1_f32, 0_f32, 1_f32, 0_f32, 0_f32])
    var clip: Animation
    clip.channels.add(AnimationChannel{2, .Translation, 0})
    clip.channels.add(AnimationChannel{0, .Rotation, 1})
    clip.samplers.add(#move translation)
    clip.samplers.add(#move rotation)
    scene.animations.add(Animation{})
    scene.animations.add(#move clip)

    let summary = SceneSummary.of(ref scene)
    let cameras = ref summary.cameras
    Swag.require(summary.hasAuthored and cameras.items.count == 2)
    Swag.require(cameras.items[0].name == "Street" and cameras.items[1].name == "Shared lens")
    Swag.require(cameras.items[0].clips.count == 1 and cameras.items[0].clips[0] == 1)
    Swag.require(cameras.items[1].clips.isEmpty())
    requireVector(summary.authored.position(), {3, 4, 2})

    var pose = cameras.createPose()
    pose.players.add(AnimationPlayer{clip: 1, time: 1, paused: true})
    pose.evaluateNodes()
    let animated = cameras.frame(0, ref pose)
    requireVector(animated.position(), {5, 4, 2})
    Swag.require(Math.isEqualEpsilon(Math.abs(animated.yaw.toDegrees()), 90, Tolerance))
    Swag.require(Math.isEqualEpsilon(animated.verticalFov.toDegrees(), 39, Tolerance))
    requireVector(cameras.frame(1, ref pose).position(), {0, 3, 5})

    pose.players.clear()
    pose.evaluateNodes()
    requireVector(cameras.frame(0, ref pose).position(), {3, 4, 2})
}

// The optics of the cameras play too: the magnification of an orthographic camera and the field of
// view of another, whose nodes stay in place. Another camera of the scene keeps its own.
#test
{
    var scene: Scene
    scene.cameras.add(Camera{verticalFov: Angle.fromDegrees(20)})
    scene.cameras.add(Camera{kind: .Orthographic, xMagnify: 4, yMagnify: 2, farPlane: 10})
    scene.cameras.add(Camera{verticalFov: Angle.fromDegrees(30)})
    for index in 3_u32
    {
        scene.nodes.add(Node{camera: index, translation: {0, 0, 5}})
        scene.roots.add(index)
    }

    var clip: Animation
    var magnify = AnimationSampler{components: 1}
    magnify.times.add([0_f32, 1])
    magnify.values.add([2_f32, 6])
    var fov = AnimationSampler{components: 1}
    fov.times.add([0_f32, 1])
    fov.values.add([Angle.fromDegrees(30).radians, Angle.fromDegrees(60).radians])
    clip.channels.add(AnimationChannel{1, .YMagnify, 0})
    clip.channels.add(AnimationChannel{2, .VerticalFov, 1})
    clip.samplers.add(#move magnify)
    clip.samplers.add(#move fov)
    scene.animations.add(#move clip)

    let summary = SceneSummary.of(ref scene)
    let cameras = ref summary.cameras
    Swag.require(cameras.items.count == 3 and cameras.items[0].clips.isEmpty())
    Swag.require(cameras.items[1].clips.count == 1 and cameras.items[2].clips.count == 1)
    Swag.require(not cameras.items[0].rest.isOrthographic() and cameras.items[1].rest.halfHeight == 2)

    var pose = cameras.createPose()
    pose.players.add(AnimationPlayer{clip: 0, time: 0.5, paused: true})
    pose.evaluateNodes()
    Swag.require(Math.isEqualEpsilon(cameras.frame(0, ref pose).verticalFov.toDegrees(), 20, Tolerance))
    Swag.require(Math.isEqualEpsilon(cameras.frame(1, ref pose).halfHeight, 4, Tolerance))
    Swag.require(Math.isEqualEpsilon(cameras.frame(2, ref pose).verticalFov.toDegrees(), 45, 1e-3))
    requireVector(cameras.frame(1, ref pose).position(), {0, 0, 5})
}

// A minimal document with one node, a one-triangle mesh, and the buffer of `cube.gltf`'s style:
// accessor 0 is three positions, accessor 1 two times, accessor 2 two translations.
const AnimatedTriangle = #raw """

    {
    "asset": {"version": "2.0"},
    "buffers": [{"byteLength": 68, "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAAAAAACAPwAAAAA="}],
    "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 8}, {"buffer": 0, "byteOffset": 44, "byteLength": 24}],
    "accessors": [
    {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
    {"bufferView": 1, "componentType": 5126, "count": 2, "type": "SCALAR"},
    {"bufferView": 2, "componentType": 5126, "count": 2, "type": "VEC3"}],
    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
    "nodes": [{"mesh": 0}],
    "animations": [ANIMATION]
    }

    """

// Returns `AnimatedTriangle` with `animation` as its only animation.
func withAnimation(animation: string)->String
{
    var result: String = AnimatedTriangle
    result.replace("ANIMATION", animation)
    return result
}

// Returns the failure of `AnimatedTriangle` with `animation` as its only animation.
func animationFailure(animation: string)->String => decodeFailure(withAnimation(animation))

// Malformed animations are refused with the reason.
#test
{
    let valid = withAnimation(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""")
    let scene = expect Scene.decode(valid, "")
    Swag.require(scene.animations[0].samplers[0].values.count == 6)
    requireVector({scene.animations[0].samplers[0].values[3], scene.animations[0].samplers[0].values[4], scene.animations[0].samplers[0].values[5]}, {0, 1, 0})

    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 3, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF animation 0 channel 0 refers to missing sampler 3")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "color"}}]}""") ==
                 "glTF animation 0 channel 0 animates the unknown property \"color\"")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2, "interpolation": "CUBICSPLINE"}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF animation 0 channel 0 has 2 output values for 2 keyframes")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "weights"}}]}""") ==
                 "glTF animation 0 channel 0 animates the morph weights of a node without morph targets")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 1, "output": 2, "interpolation": "SMOOTH"}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF animation 0 channel 0 has the unknown interpolation \"SMOOTH\"")
    Swag.require(animationFailure(#raw """{"samplers": [{"input": 2, "output": 2}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}""") ==
                 "glTF accessor 2 holds keyframe times that are not float scalars")

    // A channel without a node is ignored.
    let unbound = withAnimation(#raw """{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"path": "translation"}}]}""")
    Swag.require((expect Scene.decode(unbound, "")).animations[0].channels.isEmpty())
}
