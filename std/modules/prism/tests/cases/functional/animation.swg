#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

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
    var translation: AnimationSampler
    translation.components = 3
    translation.times.add(0)
    translation.times.add(2)
    translation.values.add(0)
    translation.values.add(0)
    translation.values.add(0)
    translation.values.add(4)
    translation.values.add(0)
    translation.values.add(0)
    clip.samplers.add(#move translation)

    var rotation: AnimationSampler
    rotation.components = 4
    rotation.times.add(0)
    rotation.times.add(2)
    rotation.values.add(0)
    rotation.values.add(0)
    rotation.values.add(0)
    rotation.values.add(1)
    rotation.values.add(0)
    rotation.values.add(half)
    rotation.values.add(0)
    rotation.values.add(half)
    clip.samplers.add(#move rotation)
    clip.channels.add(AnimationChannel{target: 0, path: .Translation, sampler: 0})
    clip.channels.add(AnimationChannel{target: 0, path: .Rotation, sampler: 1})
    result.animations.add(#move clip)
    return result
}

// Players wrap, run backwards, clamp and pause at the clip boundary.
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
}

// An animated carrier moves and turns a local light; a hidden child stays out of the world.
#test
{
    let scene = fireflyScene()
    let rig   = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.lightCount() == 1 and not world.lightOf(2).isValid())
    let light = world.lightOf(1)
    requireVector(world.lightPosition(light), {1, 0, 0})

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
