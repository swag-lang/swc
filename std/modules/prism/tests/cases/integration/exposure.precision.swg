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

// A small dark subject keeps the same lighting under a bright background.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.occlusion.enabled = true
    renderer.settings.background = .Environment
    renderer.settings.environmentIntensity = 1
    expect renderer.setEnvironment(uniformEnvironment(1), {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16, sheenSize: 16})
    renderer.settings.autoExposure = {enabled: true, localStrength: 0, adaptationSpeed: 0}
    var scene = texturedSquares(1, {})
    scene.materials[0] = {baseColor: {0, 0, 0, 1}, emissive: {0.1, 0.1, 0.1}, visibleEmissionOnly: true}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 257, height: 193})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 6, sceneRadius: 2}

    expect renderer.render(ref world, camera, target, {1, 1, 1, 1})
    let whole = readFloats(gpu, renderer.post.exposure, 0, 4)
    renderer.settings.autoExposure.meterSurfaces = true
    expect renderer.render(ref world, camera, target, {1, 1, 1, 1})
    let subject = readFloats(gpu, renderer.post.exposure, 0, 4)
    Swag.check(subject[0] < whole[0] - 1, "the preview background still dominates surface metering")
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

// A hard camera cut meters the new scene on the first frame; the next continuous
// frame and the separate view retain their own adaptation.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, pacing: .Fixed, cook: {enabled: false}, preparePipelines: false,
                                                brdfTableSize: 8, brdfTableSamples: 4})
    var scene = texturedSquares(2, {})
    scene.nodes[0].translation = {0, 0, -1.5}
    scene.nodes[1].translation = {0, 0, 1.5}
    scene.materials[0] = {baseColor: {0, 0, 0, 1}, emissive: {4, 4, 4}, visibleEmissionOnly: true, doubleSided: true}
    scene.materials[1] = {baseColor: {0, 0, 0, 1}, emissive: {0.05, 0.05, 0.05}, visibleEmissionOnly: true, doubleSided: true}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let changingTarget = expect gpu.createTarget({width: 96, height: 64})
    let steadyTarget   = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(changingTarget)
    defer gpu.destroyTarget(steadyTarget)
    let lens       = Camera{verticalFov: Angle.fromDegrees(52), nearPlane: 0.1, farPlane: 20}
    let projection = lens.projectionMatrix(1.5)
    let bright     = RenderCamera{view: Matrix4x4.createLookAt({}, {0, 0, -1}, Vector3.UnitY), projection: projection}
    let dark       = RenderCamera{view: Matrix4x4.createLookAt({}, {0, 0, 1}, Vector3.UnitY), projection: projection}
    let timing     = RenderViewTiming{simulationSeconds: 1.0_f32 / 60, displaySeconds: 1.0_f32 / 60}

    var settings = cpuRenderSettings()
    settings.exposure                    = {1}
    settings.environmentIntensity        = 0
    settings.autoExposure                = {enabled: true, localStrength: 0, adaptationSpeed: 2}
    settings.screenSpace.enabled         = true
    settings.screenSpace.occlusion       = {radius: 0.1, slices: 1, steps: 2}
    settings.screenSpace.diffuse.enabled = false
    settings.screenSpace.reflections.enabled = false
    settings.screenSpace.antiAliasing.enabled = false
    var views: [2] RenderView = [
        {view: renderer.createView(), explicitCamera: ref bright, target: changingTarget, settings, timing: ref timing},
        {view: renderer.createView(), explicitCamera: ref dark, target: steadyTarget, settings, timing: ref timing}]
    expect renderer.renderViews(ref world, views)

    let changing = unwrap renderer.stateOf(views[0].view)
    let steady   = unwrap renderer.stateOf(views[1].view)
    let brightEv = readFloats(gpu, changing.post.exposure, 0, 4)[0]
    let darkEv   = readFloats(gpu, steady.post.exposure, 0, 4)[0]
    Swag.require(brightEv - darkEv > 5)

    views[0].explicitCamera = ref dark
    expect renderer.renderViews(ref world, views)
    let onCut = readFloats(gpu, changing.post.exposure, 0, 4)[0]
    Console.println(Format.toString("Exposure at the dark cut %, fresh dark %, previous bright %", onCut, darkEv, brightEv))
    Swag.check(Math.abs(onCut - darkEv) < 0.01, "the first dark frame kept exposure from the bright view")
    Swag.check(Math.abs(readFloats(gpu, steady.post.exposure, 0, 4)[0] - darkEv) < 0.002)

    views[0].settings.autoExposure.compensation = 1
    expect renderer.renderViews(ref world, views)
    let continuous = readFloats(gpu, changing.post.exposure, 0, 4)[0]
    Swag.check(Math.abs(continuous - (darkEv - PostProcess.adaptation(timing.displaySeconds, 2))) < 0.002,
               "the frame after a cut must resume normal adaptation")

    views[0].explicitCamera = ref bright
    views[0].settings.autoExposure.compensation = 0
    expect renderer.renderViews(ref world, views)
    Swag.check(Math.abs(readFloats(gpu, changing.post.exposure, 0, 4)[0] - brightEv) < 0.01,
               "the first bright frame kept exposure from the dark view")
    Swag.check(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
