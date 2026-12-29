#global private

using Core

// The same final display pass, with and without a stall on its recording worker.
struct PrefixTail
{
    delayed:  bool
    draining: bool
}

impl IRenderOverlay for PrefixTail
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        let label = .draining ? "replay drain" : (.delayed ? "replay late overlay 20ms" : "replay late overlay 0ms")
        discard graph.addScreenDraw(label, me)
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

func replayFrame(view: *View, camera: OrbitCamera, present = true)
{
    let serial = view.request(camera, 64, 48, {0, 0, 0, 1})
    Threading.waitUntil("the borrowed profile frame completes", func|view, serial, present|()->bool
    {
        discard expect view.drawBorrowedRequest()
        let frame = view.takeBorrowedFrame()
        if frame.lease.isValid()
        {
            Swag.require(frame.serial == serial)
            if present
            {
                view.setPresentedFrame(serial)
                view.setPresentedFrame(serial)
            }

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

    let stats = view.frameStats()
    Swag.require(stats.frameRequest > 0 and stats.frameRequest <= view.status().completedFrame)

    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("profile armed", func|view|()->bool => view.profileStatus().phase == .Recording)
    const Captured = 30
    const Drain    = 2
    for i in Captured
    {
        tail.delayed = i % 2 == 1
        replayFrame(view, camera, present: i != 1)
    }

    // Publish the delayed GPU timings of the final measured frames before stopping.
    tail.delayed  = false
    tail.draining = true
    for _ in Drain
    {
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
    Swag.require(status.frames == Captured + Drain)
    let metadata = String.from(expect File.readAllText(Path.combine(status.directory, "capture.json")))
    let expected = Format.toString("\"presentation_events\":%,\"skipped_presentation_events\":0", Captured + Drain - 1)
    Swag.require(metadata.contains(expected.toString()))
    Console.print(Format.toString("Prism timeline %\n", status.timeline))
}
