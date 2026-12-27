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
// action. Its separate shape action shares the skinned mesh and keeps a distinct timeline.
#test
{
    let scene = expect Scene.load(testFixturePath("rigged-action-5.3.blend"))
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
    let influence = ref part.influences[0]
    for point, index in part.positions
    {
        let weights = influence.weights[index]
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
    Swag.require(baked.channels.count == 1 and baked.channels[0].target == ribbon and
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
