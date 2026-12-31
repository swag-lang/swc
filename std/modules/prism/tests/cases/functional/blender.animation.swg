#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

func nodeNamed(scene: *const Scene, name: string)->u32
{
    for ref node, index in scene.nodes where node.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false, name)
    return Swag.U32.Max
}

func clipNamed(scene: *const Scene, name: string)->u32
{
    for ref clip, index in scene.animations where clip.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false, name)
    return NoAnimation
}

// Blender 5.3 puts a pose bone and an independently animated marker in different slots of one
// action. Its separate shape action shares the skinned mesh and keeps a distinct timeline. The
// ribbon's normal map uses a mirrored quad and a rotated chart, with frames checked in Blender.
#test
{
    let path  = testFixturePath("rigged-action-5.3.blend")
    let scene = expect Scene.load(path, {maxVertices: 13})
    requireError(try Scene.load(path, {maxVertices: 12}), Errors.OverflowError)
    let ribbon = nodeNamed(ref scene, "Skinned ribbon")
    let marker = nodeNamed(ref scene, "Animated marker")
    let tip = nodeNamed(ref scene, "Tip \"hinge\"")
    let root = nodeNamed(ref scene, "Root")
    Swag.require(scene.skins.count == 1 and scene.meshes.count == 2)
    Swag.require(scene.animations.count == 2)
    let motion = clipNamed(ref scene, "Rig motion")
    let shape = clipNamed(ref scene, "Ribbon shape")
    Swag.require(scene.animations[motion].channels.count == 2)
    Swag.require(Math.abs(scene.animations[motion].duration() - 1) < 1e-5)

    let skin = ref scene.skins[scene.nodes[ribbon].skin]
    Swag.require(skin.joints.count == 2 and skin.joints[0] == root and skin.joints[1] == tip)
    Swag.require(skin.skeleton == nodeNamed(ref scene, "Animated armature"))
    let part = ref scene.meshes[scene.nodes[ribbon].mesh].primitives[0]
    Swag.require(part.targets.count == 1 and part.influences.count == 1)
    Swag.require(scene.materials[part.material].texture(.Normal).isPresent())
    Swag.require(part.triangleCount() == 4 and part.positions.count == 10 and part.tangents.count == 10)
    let frames: [4] Vector4 = [{1, 0, 0, 1}, {-1, 0, 0, -1}, {0, 0, 1, 1}, {0, 0, 1, 1}]
    for frame, triangle in frames
    {
        for corner in 3_u32
        {
            let vertex = part.indices[triangle * 3 + corner]
            Swag.require(part.tangents[vertex].isEqualEpsilon(frame, 1e-5))
        }
    }

    let influence = ref part.influences[0]
    Swag.require(influence.joints.count == 4 * part.positions.count and
                 influence.weights.count == part.positions.count and
                 part.targets[0].positions.count == part.positions.count)
    for point, index in part.positions
    {
        let weights = influence.weights[index]
        let offset  = part.targets[0].positions[index]
        let widen   = point.z == 2 ? (point.x > 0 ? 0.2 : -0.2) : 0
        let bulge   = point.z == 1 and point.x > 0 ? 0.125 : 0
        Swag.require(offset.isEqualEpsilon({widen, bulge, 0}, 1e-5))
        if point.z == 1
        {
            Swag.require(weights.x == 0.5 and weights.y == 0.5)
            let first = influence.joints[index * 4]
            let second = influence.joints[index * 4 + 1]
            Swag.require(first != second and first < 2 and second < 2)
        }
        else
        {
            Swag.require(weights.x == 1 and weights.y == 0)
            Swag.require(influence.joints[index * 4] == (point.z == 0 ? 0 : 1))
        }
    }

    let baked = ref scene.animations[shape]
    Swag.require(baked.channels.count == 1 and
                 baked.channels[0].target == ribbon and
                 baked.channels[0].path == .Weights)
    let values = ref baked.samplers[baked.channels[0].sampler]
    Swag.require(values.components == 1 and values.values[0] == 0 and values.values.back() == 1)

    let rig = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    let rest = scene.worldTransforms()
    for joint, index in skin.joints
    {
        let placed = skin.inverseBindMatrices[index].multiplied(rest[joint])
        Swag.require(placed.transformPoint({}).isEqualEpsilon(rest[ribbon].transformPoint({}), 1e-5))
    }

    instance.players.add({clip: motion, looping: false, time: 0.5})
    instance.evaluateNodes()
    let halfTip = instance.nodeWorld(tip).transformPoint({0, 1, 0})
    Swag.require(halfTip.isEqualEpsilon({1, 1.7071068, 0.4571068}, 1e-4))
    let halfMarker = instance.nodeWorld(marker).transformPoint({})
    Swag.require(halfMarker.isEqualEpsilon({0.4694724, 1.25, -0.5}, 1e-4))

    instance.players[0].time = 0.99999
    instance.evaluateNodes()
    Swag.require(instance.nodeWorld(marker).transformPoint({}).y < 1.2501)
    instance.players[0].time = 1
    instance.evaluateNodes()
    Swag.require(instance.nodeWorld(marker).transformPoint({}).isEqualEpsilon({1.25, 1.75, -0.5}, 1e-4))
    Swag.require(instance.nodeWorld(tip).transformPoint({0, 1, 0}).isEqualEpsilon({1, 1, 0.75}, 1e-4))
}

// Blender 3.4 stores legacy F-Curve lists and FPoint samples. This marker action is
// bound by an NLA strip and imports as its own take, in the source action's time.
#test
{
    let scene = expect Scene.load(testFixturePath("rigged-action-3.4.blend"))
    let marker = nodeNamed(ref scene, "Animated marker")
    let tip = nodeNamed(ref scene, "Tip \"hinge\"")
    Swag.require(scene.skins.count == 1 and scene.animations.count == 3)
    let markerClip = clipNamed(ref scene, "Marker motion")
    let rigClip = clipNamed(ref scene, "Rig motion")
    let rig = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add({clip: markerClip, time: 0.5, looping: false})
    instance.players.add({clip: rigClip, time: 0.5, looping: false})
    instance.evaluateNodes()
    Swag.require(instance.nodeWorld(marker).transformPoint({}).isEqualEpsilon({0.4694724, 1.25, -0.5}, 1e-4))
    Swag.require(instance.nodeWorld(tip).transformPoint({0, 1, 0}).isEqualEpsilon({1, 1.7071068, 0.4571068}, 1e-4))
    instance.players[0].time = 1
    instance.evaluateNodes()
    Swag.require(instance.nodeWorld(marker).transformPoint({}).isEqualEpsilon({1.25, 1.75, -0.5}, 1e-4))
}

// Sampled from Blender 5.3 at frames 1, 13 and 25. One object attaches to a
// bone tail. The camera attaches in relative mode and animates its own offset.
#test
{
    let scene  = expect Scene.load(testFixturePath("bone-parent-5.3.blend"))
    let prop   = nodeNamed(ref scene, "Rigid prop")
    let camera = nodeNamed(ref scene, "Attached camera")
    Swag.require(scene.nodes[prop].mesh != NoMesh and scene.nodes[camera].camera != NoCamera)
    Swag.require(scene.triangleCount() == 1 and scene.ignoredExtensions.isEmpty())

    let rig      = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add({clip: clipNamed(ref scene, "Bone quarter turn"), looping: false})
    instance.players.add({clip: clipNamed(ref scene, "Camera slide"), looping: false})
    let expectedProp:   [3] Vector3 = [{2, 5.25, -2}, {0.1161165, 5.2980971, -2}, {-1.25, 4, -2}]
    let expectedAxis:   [3] Vector3 = [{3, 5.25, -2}, {0.8232233, 6.0052037, -2}, {-1.25, 5, -2}]
    let expectedCamera: [3] Vector3 = [{2, 3, -2.35}, {2.2928932, 2.2928932, -2.85}, {3, 2, -3.35}]
    for sample in 3
    {
        let time = cast(f32, sample) * 0.5
        instance.players[0].time = time
        instance.players[1].time = time
        instance.evaluateNodes()
        let propWorld = instance.nodeWorld(prop)
        Swag.require(propWorld.transformPoint({}).isEqualEpsilon(expectedProp[sample], 1e-4))
        Swag.require(propWorld.transformPoint(Vector3.UnitX).isEqualEpsilon(expectedAxis[sample], 1e-4))
        Swag.require(instance.nodeWorld(camera).transformPoint({}).isEqualEpsilon(expectedCamera[sample], 1e-4))
    }
}

// A fully smooth skinned mesh with no UV and no corner color keeps its corners merged, and
// every vertex keeps its weights. Both files derive from `rigged-action-5.3.blend`: the
// ribbon loses its UV map and its sharp faces. The second also has an empty second material
// slot, assigned to its second face.
#test
{
    for name, slots in ["rigged-smooth-5.3.blend", "rigged-smooth-slots-5.3.blend"]
    {
        let scene  = expect Scene.load(testFixturePath(name))
        let ribbon = nodeNamed(ref scene, "Skinned ribbon")
        let skin   = ref scene.skins[scene.nodes[ribbon].skin]
        let mesh   = ref scene.meshes[scene.nodes[ribbon].mesh]
        Swag.require(skin.joints.count == 2 and mesh.primitives.count == slots + 1)
        for ref part in mesh.primitives
        {
            Swag.require(part.positions.count == (slots ? 4 : 6) and part.influences.count == 1)
            let influence = ref part.influences[0]
            Swag.require(influence.weights.count == part.positions.count)
            Swag.require(influence.joints.count == 4 * part.positions.count)
            for point, index in part.positions
            {
                let weights = influence.weights[index]
                if point.z == 1
                {
                    Swag.require(weights.x == 0.5 and weights.y == 0.5)
                }
                else
                {
                    Swag.require(weights.x == 1 and weights.y == 0)
                    Swag.require(influence.joints[index * 4] == (point.z == 0 ? 0 : 1))
                }
            }

            // The renderer reads the same streams vertex by vertex when it draws the skin.
            Swag.require(buildSkinVertices(part).count == part.positions.count)
        }
    }
}
