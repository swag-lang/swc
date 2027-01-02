#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Renders a sequence of `count` frames of `scene` while the camera orbits four degrees a frame for
// the first five frames and then holds still, and records the golden `<name>-<frame>` of each
// frame in `keep`. A renderer with `settings` keeps its history from one frame to the next.
func sequence(rig: *GoldenRig, scene: *Prism.Scene, settings: Prism.RenderSettings, count: u32, keep: [..] const u32, name: string)->Array!{Pixel.Image}
{
    var result: #returntype
    rig.renderer.settings = settings
    expect rig.renderer.upload(scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(scene)
    for frame in count
    {
        let image = expect rig.frame(ref world, orbit(scene, 20 + 4 * cast(f32, Math.min(frame, 5)), 20), 64, 64)
        for wanted in keep where wanted == frame
        {
            var copy   = image
            let golden = Format.toString("cpu/temporal/%-%", name, frame)
            goldenCheck(ref copy, golden)
            result.add(#move copy)
        }
    }

    return result
}

// Temporal anti-aliasing accumulates jittered frames: the first frame, the frame the orbit stops
// at, and a settled frame are each exact and each differs, and the settled frame differs from
// the same view without the accumulation.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))

    var settings = cpuRenderSettings()
    settings.screenSpace.enabled              = true
    settings.screenSpace.occlusion.enabled    = false
    settings.screenSpace.reflections.enabled  = false
    settings.screenSpace.diffuse.enabled      = false
    settings.screenSpace.antiAliasing.enabled = true
    let keep: [3] u32 = [0, 5, 30]
    var images        = sequence(ref rig, ref scene, settings, 31, keep, "taa")
    requireDifferent(images[0], images[2], 10, "the history changes nothing")
    requireDifferent(images[1], images[2], 5, "the history settles")

    // The same final view drawn once without accumulation.
    var plain = cpuRenderSettings()
    plain.screenSpace.enabled = false
    rig.renderer.settings     = plain
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let still = expect rig.frame(ref world, orbit(ref scene, 40, 20), 64, 64)
    requireDifferent(images[2], still, 5, "temporal anti-aliasing is inert")
}

// The temporal upscaler reconstructs a half-size render at the target's size from the jittered
// frames of the orbit; its settled frame differs from the spatial upscale of the same view.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))

    var settings = cpuRenderSettings()
    settings.screenSpace.enabled             = true
    settings.screenSpace.occlusion.enabled   = false
    settings.screenSpace.reflections.enabled = false
    settings.screenSpace.diffuse.enabled     = false
    settings.resolution.maxScale             = 0.5
    settings.resolution.upscaling            = .Temporal
    let keep: [2] u32 = [5, 30]
    var images        = sequence(ref rig, ref scene, settings, 31, keep, "upscale")
    requireDifferent(images[0], images[1], 5, "the upscaler history settles")

    settings.resolution.upscaling = .Spatial
    discard sequence(ref rig, ref scene, settings, 30, [], "")
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let still = expect rig.frame(ref world, orbit(ref scene, 40, 20), 64, 64)
    requireDifferent(images[1], still, 20, "temporal upscaling is inert")
}
