#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Returns a clip of one second that turns node 0 sixty degrees about +Y while it moves half a unit along +X.
func spinClip()->Animation
{
    var result: #returntype
    result.name = "Spin"
    var translation: AnimationSampler
    translation.components = 3
    translation.times.add(0)
    translation.times.add(1)
    translation.values.add([0, 0, 0, 0.5, 0, 0])
    var rotation: AnimationSampler
    rotation.components = 4
    rotation.times.add(0)
    rotation.times.add(1)
    rotation.values.add([0, 0, 0, 1, 0, 0.5, 0, 0.866])
    result.samplers.add(#move translation)
    result.samplers.add(#move rotation)
    result.channels.add(AnimationChannel{target: 0, path: .Translation, sampler: 0})
    result.channels.add(AnimationChannel{target: 0, path: .Rotation, sampler: 1})
    return result
}

// Poses `scene` at `times` of its first clip and renders each pose into a golden `<name>-<index>`.
// The poses must differ from each other: the animation moves what is drawn.
func renderPoses(rig: *GoldenRig, scene: *Prism.Scene, camera: Prism.OrbitCamera, times: [..] const f32, name: string)
{
    expect rig.renderer.upload(scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(scene)
    let animation = AnimationRig.create(scene)
    var pose      = AnimationInstance.create(ref animation)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, looping: false})

    var images: Array!{Pixel.Image}
    for time, index in times
    {
        pose.players[0].time = time
        pose.evaluate(ref world)
        var image = expect rig.twice(ref world, camera, 64, 64)
        goldenCheck(ref image, Format.toString("cpu/animation/%-%", name, index))
        for other in images
        {
            requireDifferent(image, other, 20, "two poses render the same image")
        }

        images.add(#move image)
    }
}

// A skinned model at the start, the middle and the end of its clip: the joint matrices of the
// frame reach the deformed draw.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene  = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    var camera = orbit(ref scene, 25, 15)
    camera.target   = {1.5, 0.5, 0}
    camera.distance = 5
    renderPoses(ref rig, ref scene, camera, [0, 0.5, 1], "skin")
}

// A rigid node animated by translation and rotation at the start, the middle and the end.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Scene.load(testFixturePath("cube.gltf"))
    scene.animations.add(spinClip())
    renderPoses(ref rig, ref scene, orbit(ref scene, 35, 20, 1.6), [0, 0.5, 1], "spin")
}
