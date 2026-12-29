#global private

using Core, Core.Math

// Stepping just across a histogram bin must not make a brighter flat field display darker.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure             = {1}
    renderer.settings.environmentIntensity = 0
    renderer.settings.autoExposure         = {enabled: true, localStrength: 0, adaptationSpeed: 0}

    var scene  = texturedSquares(1, {})
    let target = expect gpu.createTarget({width: 131, height: 131})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 1.5, sceneRadius: 2}

    var previous: u8
    for brightness, index in [1.186_f32, 1.190, 1.195, 1.200]
    {
        scene.materials[0] = {baseColor: {0, 0, 0, 1}, emissive: {brightness, brightness, brightness}, visibleEmissionOnly: true}
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

        let state  = readFloats(gpu, renderer.post.exposure, 0, 4)
        let actual = (expect Prism.readTarget(gpu, target)).pixelColor(60, 60).r
        Swag.check(Math.abs(state[0] - (Math.log2(brightness) + 3)) < 0.006,
                   "the exposure follows the bin center rather than the measured luminance")
        if index != 0
        {
            Swag.check(Math.abs(cast(s32, actual) - cast(s32, previous)) <= 1,
                       "a small light change caused a visible jump in the metered frame")
        }

        previous = actual
    }
}

// A coordinate shift keeps exposure adapting in the continuous view. A view with
// a camera cut and a rebase with default options both restart the meter.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, pacing: .Fixed, streamOnUpload: false, cook: {enabled: false}})
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0] = {baseColor: {0, 0, 0, 1}, emissive: {0.5, 0.5, 0.5}, visibleEmissionOnly: true}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let home = WorldCell{2_000_000_000, -2_000_000_000}
    let next = WorldCell{home.x + 1, home.z}
    expect cells.setGridOrigin(home, 128)
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    expect cells.prefetchCell(home, placements)
    Swag.require(cells.setVisible(home.id(), true))

    let first  = expect gpu.createTarget({width: 32, height: 32})
    let second = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(second)
    defer gpu.destroyTarget(first)
    let camera = OrbitCamera{distance: 1.5, sceneRadius: 2}
    var settings = cpuRenderSettings()
    settings.exposure = {1}
    settings.environmentIntensity = 0
    settings.autoExposure = {enabled: true, localStrength: 0, adaptationSpeed: 2}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera, target: first, settings},
        {view: renderer.createView(), camera, target: second, settings}]
    expect renderer.renderViews(ref world, views)

    let continuous = unwrap renderer.stateOf(views[0].view)
    let cut = unwrap renderer.stateOf(views[1].view)
    let before = readFloats(gpu, continuous.post.exposure, 0, 4)[0]
    Swag.require(Math.abs(before - readFloats(gpu, cut.post.exposure, 0, 4)[0]) < 0.001)

    expect cells.setGridOrigin(next, 128, preserveExposure: true)
    expect renderer.resetView(views[1].view)
    for ref view in views
    {
        view.camera.target.x -= 128
        view.settings.autoExposure.compensation = 1
    }

    expect renderer.renderViews(ref world, views)
    let metered = readFloats(gpu, continuous.post.exposure, 0, 4)[0]
    let restarted = readFloats(gpu, cut.post.exposure, 0, 4)[0]
    let delta = 1 - Math.exp(-2 * FramePacing.FrameSeconds)
    Swag.require(Math.abs(metered - (before - delta)) < 0.002)
    Swag.require(Math.abs(restarted - (before - 1)) < 0.002)

    expect cells.setGridOrigin(home, 128)
    for ref view in views
    {
        view.camera.target.x += 128
    }

    expect renderer.renderViews(ref world, views)
    Swag.require(Math.abs(readFloats(gpu, continuous.post.exposure, 0, 4)[0] - restarted) < 0.002)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
