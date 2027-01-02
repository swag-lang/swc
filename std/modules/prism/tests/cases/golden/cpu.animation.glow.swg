#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

const Size = 48

// Uploads `scene`, plays its first clip at `time` when it has one, and returns the second frame of
// a new renderer that global illumination alone lights.
func renderRoom(scene: *const Scene, time: f32)->Pixel.Image fail
{
    var rig = try GoldenRig.open()
    defer rig.close()
    rig.renderer.settings = giCaseSettings({fixture: "", golden: "", exposure: 6, environment: 0, reflections: false}, true)
    try rig.renderer.upload(scene)
    settleUploadedImages(rig.renderer)
    var world: RenderWorld
    world.extract(scene)
    let animation = AnimationRig.create(scene)
    var pose      = AnimationInstance.create(ref animation)
    pose.bind(ref world)
    if scene.animations.count
    {
        pose.players.add(AnimationPlayer{clip: 0, time: time, looping: false})
    }

    pose.evaluate(ref world)
    let camera = orbit(scene, 0, 0)
    discard try rig.frame(ref world, camera, Size, Size)
    let result = try rig.frame(ref world, camera, Size, Size)
    Swag.require((rig.renderer.rayScene.lightTable.total > 0) == (time > 0), "the light list does not follow the clip")
    return result
}

// A clip turns on the strips that light a closed room alone. The room is black before, and then
// receives the light that the room authored bright does.
#[Swag.TestTag("golden")]
#test
{
    var scene    = expect Scene.load(testFixturePath("arcade-glow.glb"))
    let authored = expect renderRoom(ref scene, 1)

    var clip: Animation
    for ref material, index in scene.materials where not material.emissive.isZero()
    {
        var sampler = AnimationSampler{components: 1}
        sampler.times.add([0, 1])
        sampler.values.add([0, material.emissiveStrength])
        clip.channels.add(AnimationChannel{cast(u32, index), .EmissiveStrength, cast(u32, clip.samplers.count)})
        clip.samplers.add(#move sampler)
        material.emissiveStrength = 0
    }

    Swag.require(not clip.channels.isEmpty())
    scene.animations.add(#move clip)
    let dark = expect renderRoom(ref scene, 0)
    var lit  = expect renderRoom(ref scene, 1)
    Swag.require(meanLevel(ref dark) < meanLevel(ref authored) * 0.02, "the room is lit before its clip turns the strips on")
    Swag.require(countDifferent(lit, authored) == 0, "the probes do not see the animated emission")
    goldenCheck(ref lit, "cpu/animation/glow")
}
