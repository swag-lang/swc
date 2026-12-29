#global private

using Core, Core.Math, Core.Threading

const HostRate   = 120_u32
const MapPeriod  = 12_u32
const PauseStart = 36_u32
const PauseEnd   = 44_u32

struct LoopView
{
    clock:     RenderViewClockSample
    pending:   ViewSubmission
    presented: u64
    draws:     u32
    samples:   u32
}

impl LoopView
{
    mtd present(gpu: IDevice)
    {
        if not .pending.serial
        {
            return
        }

        Swag.require(expect .pending.pollReady(gpu))
        Swag.require(.pending.serial > .presented)
        .presented = .pending.serial
        .pending   = {}
        .samples   += 1
    }
}

func originAt(tick: u64)->u64   => tick < 30 ? 1 : 2
func positionAt(tick: u64)->f32 => cast(f32, tick) / 16 - (tick < 30 ? 0 : 2)

// Replays a fixed-step host whose presenter skips several ticks and then catches up to the
// simulation. The recording device makes each view's output ready on the next host slice.
func replayHostLoop(displayRate: u32) fail
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene           = screenCube()
    try renderer.upload(ref scene)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    let actor = source.instanceOf(0)
    var handoff:  WorldHandoff
    var frame:    WorldFrameSnapshot
    var graph:    TaskGraph
    var requests: [2] RenderView
    var views:    [2] LoopView
    defer
    {
        device.completeAll()
        for request in requests where request.target.isValid()
        {
            gpu.destroyTarget(request.target)
        }
    }

    for ref request, index in requests
    {
        deref request = {view: renderer.createView(),
                         camera: {distance: 4, halfHeight: index ? 1 : 2, sceneRadius: 2},
                         target: try gpu.createTarget({width: 16, height: 16}),
                         settings: {neutralLighting: true, samples: 1}}
    }

    device.holdQueues = true
    let interval = HostRate / displayRate
    var published, rejected, received, repeated: u64
    var serial: u64
    for slice in 0_u32 to HostRate
    {
        device.completeAll()
        for ref view in views
        {
            view.present(gpu)
        }

        if slice % 2 == 0
        {
            let tick = cast(u64, slice / 2)
            let x    = positionAt(tick)
            source.setTransform(actor, Matrix4x4.createTranslation({x, 0, 0}))
            for ref request in requests
            {
                request.camera.target.x = x
            }

            if handoff.publishFrame(ref source, requests, tick, originRevision: originAt(tick))
            {
                published += 1
            }
            else
            {
                rejected += 1
            }
        }

        if slice % interval or (slice >= PauseStart and slice < PauseEnd)
        {
            continue
        }

        received += handoff.receiveFrame(ref mirror, ref frame)
        Swag.require(frame.hasFrame())
        let tick = frame.simulationTick()
        let x    = positionAt(tick)
        let origin = frame.originRevision()
        Swag.require(origin == originAt(tick))
        Swag.require(mirror.transform(actor).m[3, 0] == x)

        let clock = RenderViewClockSample{cast(f64, slice) / HostRate, cast(f64, tick) / 60}
        var draws:       [2] RenderView
        var timings:     [2] RenderViewTiming
        var submissions: [2] ViewSubmission
        let count = slice % MapPeriod ? 1 : 2
        for index in count
        {
            draws[index] = frame.views()[index]
            Swag.require(draws[index].camera.target.x == x)
            timings[index]      = try clock.elapsedSince(views[index].clock)
            draws[index].timing = ref timings[index]
        }

        if views[0].draws and not timings[0].simulationSeconds
        {
            repeated += 1
        }

        graph.reset()
        device.batches.clear()
        device.submissions.clear()
        let reports   = submissions[until count]
        let submitted = try renderer.scheduleViews(ref graph, ref mirror, draws[until count], reports)
        let observe   = graph.addCaller(func|reports, ref serial, origin|(_)
        {
            for report in reports
            {
                serial += 1
                Swag.require(report.status == .Submitted and report.serial == serial and report.originRevision == origin)
            }
        })
        graph.precede(submitted, observe)
        try graph.run()
        for report, index in reports
        {
            views[index].clock   = clock
            views[index].draws   += 1
            views[index].pending = report
        }
    }

    device.completeAll()
    for ref view in views
    {
        view.present(gpu)
        Swag.require(view.samples == view.draws and view.clock.simulationSeconds == 1)
    }

    Swag.require(published + rejected == HostRate / 2 + 1 and rejected > 0 and received == published)
    Swag.require(frame.simulationTick() == HostRate / 2 and frame.originRevision() == 2)
    Swag.require(views[0].draws == displayRate + 1 - (PauseEnd - PauseStart) / interval)
    Swag.require(views[1].draws == HostRate / MapPeriod)
    Swag.require(serial == views[0].samples + views[1].samples)
    Swag.require((repeated != 0) == (displayRate == HostRate))
}

#test
{
    for rate in [30_u32, 60, 120]
    {
        expect replayHostLoop(rate)
    }
}
