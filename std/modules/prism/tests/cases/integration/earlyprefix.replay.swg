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
    var handoff: WorldHandoff
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setOverlays([overlay])

    var settings: RenderSettings
    settings.setQuality(.Reference)
    view.setRenderSettings(settings)
    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var world: RenderWorld
    world.extract(ref scene)
    view.setScene(#move scene)
    view.attachWorld(ref handoff)
    Swag.require(handoff.publishFrame(ref world, [], 81))
    for _ in 5
    {
        replayFrame(view, camera)
    }

    let stats = view.frameStats()
    let lastWarmRequest = view.status().completedFrame
    Swag.require(stats.frameRequest > 0 and stats.frameRequest <= lastWarmRequest)
    Swag.require(stats.simulationTick.known and stats.simulationTick.value == 81)

    let beforeCapture = view.request(camera, 64, 48, {0, 0, 0, 1})
    discard expect view.snapshot.start(ref view.hud, 0)
    Threading.waitUntil("profile armed", func|view|()->bool => view.profileStatus().phase == .Recording)
    const Captured = 30
    const Drain    = 2
    var capturedRequests: [Captured] u64
    var pending, intermediate: [2] u64
    for i in Captured
    {
        Swag.require(handoff.publishFrame(ref world, [], i))
        tail.delayed = i % 2 == 1
        if i == 1 or i == 3
        {
            pending[i / 2]      = view.request(camera, 64, 48, {0, 0, 0, 1})
            intermediate[i / 2] = view.request(camera, 64, 48, {0, 0, 0, 1})
        }

        replayFrame(view, camera, present: i != 1)
        capturedRequests[i] = view.status().completedFrame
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
    let expected = Format.toString("\"presentation_events\":%,\"overwritten_presentation_events\":0", Captured + Drain - 1)
    Swag.require(metadata.contains(expected.toString()))
    Swag.require(metadata.contains("\"replaced_request_events\":5,\"overwritten_replaced_request_events\":0"))
    let published = Format.toString("\"publication_events\":%,\"overwritten_publication_events\":0", Captured + Drain)
    Swag.require(metadata.contains(published.toString()))
    let taken = Format.toString("\"take_events\":%,\"overwritten_take_events\":0", Captured + Drain)
    Swag.require(metadata.contains(taken.toString()))
    let timeline = String.from(expect File.readAllText(status.timeline))
    Swag.require(timeline.contains("\"name\":\"Host requested frame\",\"cat\":\"request\",\"ph\":\"I\""))
    Swag.require(timeline.contains("\"name\":\"Frame result published\",\"cat\":\"publication\",\"ph\":\"I\""))
    Swag.require(timeline.contains("\"name\":\"Presenter took frame\",\"cat\":\"take\",\"ph\":\"I\""))
    Swag.require(timeline.contains("\"name\":\"Host replaced pending frame\",\"cat\":\"request_replaced\",\"ph\":\"I\""))
    let outside = Format.toString("\"frame_request\":%,\"replacement_request\":%}", beforeCapture, capturedRequests[0])
    Swag.require(timeline.contains(outside.toString()))
    for chain in 2
    {
        let first = Format.toString("\"frame_request\":%,\"replacement_request\":%,\"requested_us\":", pending[chain], intermediate[chain])
        let last = Format.toString("\"frame_request\":%,\"replacement_request\":%,\"requested_us\":", intermediate[chain], capturedRequests[chain * 2 + 1])
        Swag.require(timeline.contains(first.toString()) and timeline.contains(last.toString()))
    }
    for tick in [0_u64, 1, Captured - 1]
    {
        let identity = Format.toString("\"frame_request\":%,\"simulation_tick\":%", capturedRequests[tick], tick)
        Swag.require(timeline.contains(identity.toString()))
    }

    Console.print(Format.toString("Prism timeline %\n", status.timeline))
}
