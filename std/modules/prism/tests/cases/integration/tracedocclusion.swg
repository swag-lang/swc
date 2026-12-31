#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns the mean red of the five by five pixels around the pixel where `camera` sees `point`
// in a `width` by `height` image, from 0 to 255.
func occlusionAt(image: Pixel.Image, camera: Prism.OrbitCamera, point: Vector3, width, height: u32)->f32
{
    let m = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
    let p = [point.x, point.y, point.z, 1_f32]
    var clip: [4] f32
    for j in 4
    {
        for i in 4
        {
            clip[j] += p[i] * m.m[i, j]
        }
    }

    let x     = cast(s32, (clip[0] / clip[3] * 0.5 + 0.5) * width)
    let y     = cast(s32, (0.5 - clip[1] / clip[3] * 0.5) * height)
    var total = 0_f32
    for dy in 5
    {
        for dx in 5
        {
            total += cast(f32, image.pixelColor(x + cast(s32, dx) - 2, y + cast(s32, dy) - 2).r)
        }
    }

    return total / 25
}

func occlusionReadsHistory(renderer: *const Prism.Renderer)->bool
{
    let screen = ref renderer.screenSpace
    let filter = screen.temporalPipelines[cast(u32, ScreenTemporalSignal.Occlusion)]
    for ref dispatch in screen.dispatches where dispatch.pipeline.id == filter.id
    {
        let flags = cast(ScreenTemporalFlags, dispatch.constants[#offsetof(Shading.TemporalPush.flags) / 4])
        return (flags & ScreenTemporalFlags.HistoryValid) != 0
    }

    Swag.require(false, "the frame did not denoise occlusion")
    return false
}

// A floor runs under a ceiling slab `Height` meters above it. With a radius `Radius` and almost
// no fade, a cosine-distributed ray from the floor deep under the slab is blocked when it meets
// the ceiling within the radius, at cos(theta) above Height / Radius: the cosine-weighted share of
// those directions is 1 - (Height / Radius)^2, so the visibility is (Height / Radius)^2. The
// camera looks under the slab from its side, where the depth buffer shows the floor and the slab's
// edge but not the ceiling over the floor, so only rays through the scene measure it. The open
// floor beside the slab stays unoccluded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Height = 0.5_f32
    const Radius = 1.0_f32
    const Width  = 96_u32
    const Rows   = 64_u32

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features()) or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    addBoxNode(ref scene, {-6, -0.2, -6}, {6, 0, 6})
    addBoxNode(ref scene, {-6, Height, -6}, {6, Height + 0.1, 0})

    // The occlusion traces the scene in frames that trace it for the reflections.
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.screenSpace.enabled              = true
    renderer.settings.screenSpace.occlusion.traced     = false
    renderer.settings.screenSpace.occlusion.resolution = .Full
    renderer.settings.screenSpace.occlusion.radius     = Radius
    renderer.settings.screenSpace.occlusion.falloff    = 0.01
    renderer.settings.screenSpace.occlusion.rays       = 4
    renderer.settings.tracedReflections.enabled        = true
    renderer.settings.screenSpace.debugView            = .AmbientOcclusion
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0, -1}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(10)
    camera.sceneRadius = 8

    let target = expect gpu.createTarget({width: Width, height: Rows})
    defer gpu.destroyTarget(target)
    for _ in 6
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    Swag.require(renderer.viewPreparation.reflects and livePasses(ref renderer, "ambient occlusion") == 1)
    renderer.settings.screenSpace.occlusion.traced = true
    scope
    {
        // Leave the new variant queued while the existing horizon pass draws.
        let lanes = device.pipelineConcurrency()
        device.setPipelineConcurrency(0)
        defer device.setPipelineConcurrency(lanes)
        let before = device.stats()
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(livePasses(ref renderer, "ambient occlusion") == 1)
        Swag.require(livePasses(ref renderer, "traced occlusion") == 0)
        Swag.require(occlusionReadsHistory(ref renderer))
        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }

    device.waitForShaderCooks()

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(livePasses(ref renderer, "traced occlusion") == 1)
    Swag.require(not occlusionReadsHistory(ref renderer))
    for _ in 47
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    Swag.require(livePasses(ref renderer, "traced occlusion") == 1)
    Swag.require(occlusionReadsHistory(ref renderer))
    let image    = expect Prism.readTarget(gpu, target)
    let covered  = occlusionAt(image, camera, {0, 0, -1}, Width, Rows) / 255
    let open     = occlusionAt(image, camera, {0, 0, 1.2}, Width, Rows) / 255
    let expected = (Height / Radius) * (Height / Radius)
    Console.printf("traced occlusion: under the slab % (expected %), open floor %\n", covered, expected, open)
    Swag.require(Math.abs(covered - expected) < 0.06, "the traced visibility under the slab differs from the analytic share")
    Swag.require(open > 0.95, "the open floor is unoccluded")

    renderer.settings.screenSpace.occlusion.traced = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(livePasses(ref renderer, "ambient occlusion") == 1)
    Swag.require(not occlusionReadsHistory(ref renderer))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(occlusionReadsHistory(ref renderer))
}
