#global private

using Core

// The same final display pass, with and without a stall on its recording worker.
struct PrefixTail
{
    delayed: bool
}

impl IRenderOverlay for PrefixTail
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        discard graph.addScreenDraw(.delayed ? "replay late overlay 20ms" : "replay late overlay 0ms", me)
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for PrefixTail
{
    mtd impl record(_: *CommandList)
    {
        if .delayed
        {
            Threading.Thread.sleep(20_ms)
        }
    }
}

func replayFrame(view: *View, camera: OrbitCamera)
{
    let serial = view.request(camera, 64, 48, {0, 0, 0, 1})
    Threading.waitUntil("the borrowed profile frame completes", func|view, serial|()->bool
    {
        discard expect view.drawBorrowedRequest()
        let frame = view.takeBorrowedFrame()
        if frame.lease.isValid()
        {
            Swag.require(frame.serial == serial)
            Swag.require(view.releaseBorrowedFrame(frame.lease))
            return true
        }

        let failure = view.frameFailure()
        Swag.require(failure.isEmpty(), failure)
        return false
    })
}

#[Swag.TestTag("integration.renderer.vulkan.earlyprefix")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    var tail: PrefixTail
    let overlay: IRenderOverlay = ref tail
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setOverlays([overlay])

    var settings: RenderSettings
    settings.setQuality(.Reference)
    view.setRenderSettings(settings)
    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    for _ in 5
    {
        replayFrame(view, camera)
    }

    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("profile armed", func|view|()->bool => view.profileStatus().phase == .Recording)
    for i in 30
    {
        tail.delayed = i % 2 == 1
        replayFrame(view, camera)
    }

    discard view.snapshot.stop()
    Threading.waitUntil("profile written", func|view|()->bool
    {
        let status = view.profileStatus()
        Swag.require(status.phase != .Failed, status.error)
        return status.phase == .Complete
    })

    let status = view.profileStatus()
    Swag.require(status.frames == 30)
    Console.print(Format.toString("Prism timeline %\n", status.timeline))
}
