#global #[Swag.StrictSafety]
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
    let span   = 1.0_f32 / 30
    let origin = RenderViewClockSample{100_000_000, 100_000_000}
    var previous: [3] RenderViewClockSample = [origin, origin, origin]
    var timing:   [3] RenderViewTiming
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
        // The display advances every slice. The fixed-step simulation advances every other slice.
        let step  = cast(f64, span) / 4
        let clock = RenderViewClockSample{origin.displaySeconds + cast(f64, tick) * step,
                                          origin.simulationSeconds + cast(f64, tick / 2) * step}
        batch.clear()
        for view, index in views where tick % (4_u32 >> index) == 0
        {
            timing[index] = expect clock.elapsedSince(previous[index])
            if tick % 2
            {
                Swag.require(timing[index].simulationSeconds == 0)
            }

            batch.add(view)
        }

        expect renderer.renderViews(ref world, batch.toSlice())
        for view, index in views where tick % (4_u32 >> index) == 0
        {
            let state = unwrap renderer.stateOf(view.view)
            previous[index] = clock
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

    let zero = RenderViewClockSample{}
    requireError(try RenderViewClockSample{-1e-100, 0}.elapsedSince(zero), Errors.BadParameterError)
    requireError(try RenderViewClockSample{0, -1}.elapsedSince(zero), Errors.BadParameterError)
    requireError(try RenderViewClockSample{1e100, 0}.elapsedSince(zero), Errors.BadParameterError)
    requireError(try RenderViewClockSample{0, Swag.F64.NaN}.elapsedSince(zero), Errors.BadParameterError)

    let submitted     = device.batches.count
    var reports: [3] ViewSubmission
    let invalidClocks = [RenderViewTiming{-1, 0}, RenderViewTiming{0, -1},
                         RenderViewTiming{Swag.F32.NaN, 0}, RenderViewTiming{0, Swag.F32.Inf}]
    for invalid, index in invalidClocks
    {
        timing[1] = invalid
        let expected = index % 2 == 0 ? "view 2 needs a finite nonnegative display duration" :
                       "view 2 needs a finite nonnegative simulation duration"
        var rejected = false
        catch
        {
            try renderer.renderViews(ref world, views, reports)
        } as error
        {
            Swag.require(error is Errors.BadParameterError)
            Swag.require(Utf8.contains(Errors.message(error), expected))
            rejected = true
        }

        Swag.require(rejected and device.batches.count == submitted)
        for report in reports
        {
            Swag.require(report.status == .Skipped and report.serial == 0)
        }
    }

    timing[1] = {}
    expect renderer.renderViews(ref world, views, reports)
    for report in reports
    {
        Swag.require(report.status == .Submitted and report.serial != 0)
    }

    // The host keeps the last submitted clock sample if the device rejects this draw.
    let previousDrift = pause.screenSpace.fogDrift.x
    timing[0] = {span, span}
    device.submissionQuota = device.batches.count
    requireError(try renderer.renderViews(ref world, views[until 1], reports[until 1]), Swag.SystemError)
    Swag.require(reports[0].status == .Failed and reports[0].serial != 0)
    Swag.require(pause.screenSpace.fogDrift.x == previousDrift, "a failed draw consumed simulation time")

    device.submissionQuota = Swag.U64.Max
    expect renderer.renderViews(ref world, views[until 1], reports[until 1])
    Swag.require(reports[0].status == .Submitted)
    Swag.require(Math.abs(pause.screenSpace.fogDrift.x - previousDrift - 2 * span) < 1e-6)
}
