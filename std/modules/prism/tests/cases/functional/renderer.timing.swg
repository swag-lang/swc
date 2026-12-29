#global private

using Core, Core.Math

// Different presentation rates reach the same exposure and fade progress. The fog advances
// with simulation time, including a catch-up step for a skipped view, and freezes when paused.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, pacing: .Fixed, cook: {enabled: false}})
    renderer.setMeshLevelFade(1)
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var settings = RenderSettings{samples: 1, environmentIntensity: 0}
    settings.shadows.enabled = false
    settings.autoExposure.enabled = true
    settings.autoExposure.adaptationSpeed = 3
    settings.volumetricFog = {enabled: true, density: 0.1, wind: {2, 0, 0}, slices: 16}
    let span = 1.0_f32 / 30
    var timing: [3] RenderViewTiming = [{span, span / 2}, {span / 2, span / 4}, {span / 4, span / 8}]
    var views: [3] RenderView
    defer
    {
        for view in views
        {
            renderer.destroyView(view.view)
            gpu.destroyTarget(view.target)
        }
    }

    for ref view, index in views
    {
        deref view = {view: renderer.createView(), camera: camera, settings: settings,
                      target: expect gpu.createTarget({width: 32, height: 24}), timing: ref timing[index]}
    }

    expect renderer.renderViews(ref world, views)
    var exposure: [3] f32 = [1, 1, 1]
    var fade: [3] f32
    var batch: Array!{RenderView}
    for tick in 1_u32 to 4
    {
        batch.clear()
        for view, index in views where tick % (4_u32 >> index) == 0
        {
            batch.add(view)
        }

        expect renderer.renderViews(ref world, batch.toSlice())
        for view, index in views where tick % (4_u32 >> index) == 0
        {
            let state = unwrap renderer.stateOf(view.view)
            exposure[index] *= 1 - state.post.exposurePass.resolving.limits.z
            fade[index] += state.levelFades.step
        }
    }

    for view, index in views
    {
        let state = unwrap renderer.stateOf(view.view)
        Swag.require(Math.abs(state.screenSpace.fogDrift.x - span) < 1e-6)
        Swag.require(Math.abs(exposure[index] - Math.exp(-3 * span)) < 1e-6)
        Swag.require(Math.abs(fade[index] - span) < 1e-6)
    }

    // One view keeps adapting while paused, another freezes both clocks, and an omitted timing
    // uses the renderer's fixed pacing on the same view that previously had explicit timing.
    timing[0] = {span, 0}
    timing[1] = {}
    views[2].timing = null
    expect renderer.renderViews(ref world, views)
    let pause = unwrap renderer.stateOf(views[0].view)
    let still = unwrap renderer.stateOf(views[1].view)
    let fixed = unwrap renderer.stateOf(views[2].view)
    Swag.require(Math.abs(pause.screenSpace.fogDrift.x - span) < 1e-6 and pause.post.exposurePass.resolving.limits.z > 0)
    Swag.require(still.post.exposurePass.resolving.limits.z == 0 and still.levelFades.step == 0)
    Swag.require(Math.abs(still.screenSpace.fogDrift.x - span) < 1e-6)
    Swag.require(Math.abs(fixed.levelFades.step - FramePacing.FrameSeconds) < 1e-6)
    Swag.require(Math.abs(fixed.screenSpace.fogDrift.x - span - 2 * FramePacing.FrameSeconds) < 1e-6)

    let submitted = device.batches.count
    for invalid in [RenderViewTiming{-1, 0}, RenderViewTiming{0, -1}, RenderViewTiming{Swag.F32.NaN, 0}, RenderViewTiming{0, Swag.F32.Inf}]
    {
        timing[1] = invalid
        requireError(try renderer.renderViews(ref world, views))
        Swag.require(device.batches.count == submitted)
    }
}
