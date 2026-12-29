#global private

using Core, Core.Math

// Scene replacement can happen while a presenter still uses an earlier target.
// The first new image of every retained view should match that of a fresh renderer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    let options = RendererOptions{quality: .Reference, cook: {enabled: false}, pacing: .Fixed,
                                  brdfTableSize: 8, brdfTableSamples: 4}
    var renderer = expect Renderer.create(gpu, options)
    var fresh    = expect Renderer.create(gpu, options)
    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.shadows.enabled  = false
    settings.samples          = 1
    settings.toneMapper       = .Clamp
    settings.screenSpace.temporal.jitter = true
    settings.volumetricFog    = {enabled: true, density: 0.18, heightFalloff: 0, albedo: 0,
                                 noiseStrength: 1, wind: {16, 5, 2}, ambient: 0, maxDistance: 8,
                                 horizon: 0, slices: 32, tileSize: 4, temporalBlend: 0.05}
    renderer.settings = settings
    fresh.settings    = settings

    var a = texturedSquares(1, {})
    var b = texturedSquares(1, {})
    a.materials[0] = {unlit: true, baseColor: {0.15, 0.12, 0.1, 1}}
    b.materials[0] = {unlit: true, baseColor: {1, 0.8, 0.6, 1}}
    var first, second: RenderWorld
    first.extract(ref a)
    second.extract(ref b)
    expect renderer.upload(ref a)
    expect fresh.upload(ref b)

    let previous       = expect gpu.createTarget({width: 64, height: 48, sampled: true})
    let target         = expect gpu.createTarget({width: 64, height: 48})
    let expectedTarget = expect gpu.createTarget({width: 64, height: 48})
    let previousInset  = expect gpu.createTarget({width: 40, height: 32})
    let inset          = expect gpu.createTarget({width: 40, height: 32})
    let expectedInset  = expect gpu.createTarget({width: 40, height: 32})
    defer
    {
        for image in [previous, target, expectedTarget, previousInset, inset, expectedInset]
        {
            gpu.destroyTarget(image)
        }
    }

    let primary        = renderer.createView()
    let secondary      = renderer.createView()
    let freshPrimary   = fresh.createView()
    let freshSecondary = fresh.createView()
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    var distant = camera
    distant.distance *= 1.4
    let clear = Vector4{0.25, 0.3, 0.35, 1}

    let prior: [2] RenderView = [{view: primary, settings: settings, target: previous, camera: camera, background: clear},
                                 {view: secondary, settings: settings, target: previousInset, camera: distant, background: clear}]
    for frame in 5
    {
        expect renderer.render(ref first, camera, target, clear)
        expect renderer.renderViews(ref first, prior[until (frame < 3 ? 2 : 1)])
    }

    let retained = expect Prism.readTarget(gpu, previous)
    expect renderer.upload(ref b)
    expect renderer.render(ref second, camera, target, clear)
    expect fresh.render(ref second, camera, expectedTarget, clear)
    let standalone         = expect Prism.readTarget(gpu, target)
    let expectedStandalone = expect Prism.readTarget(gpu, expectedTarget)
    Swag.check(standalone.pixels.toSlice() == expectedStandalone.pixels.toSlice(),
               "the standalone view carried the previous scene into the new one")

    let requests: [2] RenderView = [{view: primary, settings: settings, target: target, camera: camera, background: clear},
                                    {view: secondary, settings: settings, target: inset, camera: distant, background: clear}]
    let references: [2] RenderView = [{view: freshPrimary, settings: settings, target: expectedTarget, camera: camera, background: clear},
                                      {view: freshSecondary, settings: settings, target: expectedInset, camera: distant, background: clear}]
    expect renderer.renderViews(ref second, requests)
    expect fresh.renderViews(ref second, references)
    for request, index in requests
    {
        let actual   = expect Prism.readTarget(gpu, request.target)
        let expected = expect Prism.readTarget(gpu, references[index].target)
        Swag.check(actual.pixels.toSlice() == expected.pixels.toSlice(),
                   "the retained view carried the previous scene into the new one")
    }

    // A window can replace the catalog on its device thread inside the next frame.
    expect renderer.upload(ref a)
    for _ in 3
    {
        expect renderer.render(ref first, camera, target, clear)
    }

    renderer.deviceThread = ref executor
    defer renderer.deviceThread = null
    let prepare = func||(_: Threading.TaskJob) fail {}
    let upload  = func|renderer = ref renderer, scene = ref b|(_: Threading.TaskJob) fail
    {
        try renderer.uploadScene(scene)
    }

    let complete = func||(failure: maybe any)
    {
        Swag.require(not failure)
    }

    expect renderer.renderPrepared(ref second,
                                   prepare,
                                   {camera: camera, target: target, settings: settings, background: clear},
                                   complete,
                                   prepareScene: upload)
    renderer.finishFrames()
    Swag.check(renderer.frameSlots[renderer.frameSlot].camera.temporalFrame == 0)
    let prepared = expect Prism.readTarget(gpu, target)
    Swag.check(prepared.pixels.toSlice() == expectedStandalone.pixels.toSlice(),
               "the device-thread scene upload kept the previous camera phase")

    let stillDisplayed = expect Prism.readTarget(gpu, previous)
    Swag.check(stillDisplayed.pixels.toSlice() == retained.pixels.toSlice(),
               "replacing a scene changed a previously submitted display target")
    Swag.check(device.stats().stateMismatches == 0)
}
