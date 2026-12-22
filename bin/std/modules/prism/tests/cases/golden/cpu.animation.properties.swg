#global private

using Core, Core.Math

// Returns a floor under a sun and a dark lamp, three balls of distinct materials, and a hidden box
// that carries nothing but itself.
func stage()->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.6, 0.6, 0.6}))
    result.materials.add(lambertian({0.8, 0.1, 0.1}))
    result.materials.add(Material{baseColor: {0.9, 0.95, 1, 1}, metallic: 0, roughness: 0})
    result.materials.add(lambertian({0.05, 0.05, 0.05}))
    result.materials.add(lambertian({0.1, 0.3, 0.8}))

    var floor: Array!{Primitive}
    var ground = primitiveOf(0)
    addQuad(ref ground, {-4, 0, 4}, {8, 0, 0}, {0, 0, -8})
    floor.add(#move ground)
    placeMesh(ref result, #move floor)
    for ball in 1_u32 until 4
    {
        var parts: Array!{Primitive}
        var part = primitiveOf(ball)
        addSphere(ref part, 0.7, 10)
        parts.add(#move part)
        placeMesh(ref result, #move parts)
        result.nodes[ball].translation = {cast(f32, ball) * 1.8 - 3.6, 0.8, 0.6}
    }

    addBoxNode(ref result, {-1.2, 0, -2.2}, {1.2, 1.8, -1.2})
    result.meshes[4].primitives[0].material = 4
    result.nodes[4].visible = false

    result.lights.add(Light{kind: .Directional, intensity: 2.5})
    result.lights.add(Light{kind: .Spot, color: {1, 1, 1}, intensity: 0, range: 12, outerConeAngle: Angle.fromDegrees(20)})
    result.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-60).radians)})
    result.nodes.add(Node{light: 1, translation: {2.5, 4, 1}, rotation: Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-90).radians)})
    result.roots.add([5, 6])
    return result
}

// Adds to `clip` a channel from `rest` at zero to `end` at one second.
func addRamp(clip: *Animation, target: u32, path: AnimationPath, rest, end: [..] const f32)
{
    var sampler = AnimationSampler{components: path.components(), interpolation: path == .Visibility ? .Step : .Linear}
    sampler.times.add([0, 1])
    sampler.values.add(rest)
    sampler.values.add(end)
    clip.channels.add({target, path, cast(u32, clip.samplers.count)})
    clip.samplers.add(#move sampler)
}

// Returns how far apart the farthest channels of two images are, on average over the pixels.
func meanDifference(a, b: Pixel.Image)->f32
{
    var total = 0.0_f32
    for y in a.height
    {
        for x in a.width
        {
            let p = a.pixelColor(x, y)
            let q = b.pixelColor(x, y)
            total += cast(f32, Math.max(Math.abs(cast(s32, p.r) - cast(s32, q.r)), Math.abs(cast(s32, p.g) - cast(s32, q.g)), Math.abs(cast(s32, p.b) - cast(s32, q.b))))
        }
    }

    return total / cast(f32, a.width * a.height)
}

// Visibility, lights and materials play together: a box appears with its shadow, a lamp turns on,
// one ball changes color, one becomes glass and one starts to glow. The last frame shows what a
// scene authored with the final values shows, and no frame of the playback needs another pipeline.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = stage()
    var clip: Animation
    addRamp(ref clip, 4, .Visibility, [0], [1])
    addRamp(ref clip, 1, .LightIntensity, [0], [60])
    addRamp(ref clip, 1, .LightColor, [1, 1, 1], [0.2, 1, 0.3])
    addRamp(ref clip, 1, .OuterConeAngle, [Angle.fromDegrees(20).radians], [Angle.fromDegrees(40).radians])
    addRamp(ref clip, 1, .BaseColor, [0.8, 0.1, 0.1, 1], [0.9, 0.8, 0.1, 1])
    addRamp(ref clip, 2, .Transmission, [0], [1])
    addRamp(ref clip, 3, .Emissive, [0, 0, 0], [1, 0.4, 0.1])
    scene.animations.add(#move clip)

    let camera = orbit(ref scene, 20, 30, 0.75)
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let animation = AnimationRig.create(ref scene)
    var pose      = AnimationInstance.create(ref animation)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, looping: false})

    var images:    Array!{Pixel.Image}
    var pipelines: u64
    let times:     [3] f32 = [0, 0.5, 1]
    for time, index in times
    {
        pose.players[0].time = time
        pose.evaluate(ref world)
        var image = expect rig.twice(ref world, camera, 96, 96)
        goldenCheck(ref image, Format.toString("cpu/animation/properties-%", index))
        if index
        {
            requireDifferent(image, images[index - 1], 200, "two poses render the same image")
        }

        images.add(#move image)
        if not index
        {
            pipelines = rig.renderer.pipelines.count()
        }

        Swag.require(rig.renderer.pipelines.count() == pipelines, "the playback needs another pipeline")
    }

    // The still scene has the shaders its own values need, which round a few levels apart.
    var still = stage()
    still.nodes[4].visible          = true
    still.lights[1].intensity       = 60
    still.lights[1].color           = {0.2, 1, 0.3}
    still.lights[1].outerConeAngle  = Angle.fromDegrees(40)
    still.materials[1].baseColor    = {0.9, 0.8, 0.1, 1}
    still.materials[2].transmission = 1
    still.materials[3].emissive     = {1, 0.4, 0.1}
    let authored = expect rig.renderStill(ref still, camera, 96)
    let distance = meanDifference(images[2], authored)
    Swag.require(distance < 0.5, "the last pose differs from the scene it reaches")
}

impl GoldenRig
{
    // Uploads `scene` and renders it from `camera`.
    mtd renderStill(scene: *const Scene, camera: OrbitCamera, size: u32)->Pixel.Image fail
    {
        try .renderer.upload(scene)
        var world: RenderWorld
        world.extract(scene)
        return try .frame(ref world, camera, size, size)
    }
}
