#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gui, Pixel

// Completion can land on either side of a UI tick. An authored pan should
// advance evenly through those ticks and stay on the clip's timeline.
#test
{
    var cadence: Viewers.Model.CameraCadence
    var time = cadence.advance(0.048)
    for _ in 40
    {
        let shortStep = cadence.advance(0.032)
        let longStep  = cadence.advance(0.064)
        Swag.require(shortStep > 0 and longStep > 0)
        Swag.require(Math.abs(longStep - shortStep) < 0.008)
        time += shortStep + longStep
    }

    Swag.require(Math.abs(time - 81 * 0.048) < 0.016)
    time += cadence.advance(0.5)
    Swag.require(Math.abs(time - (81 * 0.048 + 0.5)) < 0.0001)
    let resumed = cadence.advance(0.033)
    Swag.require(resumed == 0.033)
}

// Paints the window, which must ask the render thread for a frame, then waits for that frame
// and shows it. The view asks for frames without end, and the first one back may have been on
// its way before the paint: the second one back was asked for after it.
func awaitRequestedFrame(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *Viewers.Model.ModelView)->Image
{
    // Two frames can be on their way: one asked for from now on is the first to show what the test just changed.
    let asked = view.requestedFrame
    discard host.render(window)
    let first = view.framesShown
    Threading.waitUntil("the requested frame to be presented", func|host, view, asked|()->bool
    {
        host.runFrames(1)
        return view.collectedFrame > asked and
               view.texture.isValid() and
               not view.stale and
               not view.isLoading()
    })

    Swag.require(view.collectedFrame > asked and
                 view.texture.isValid() and
                 not view.stale and
                 not view.isLoading(),
                 Format.toString("% frames shown, texture %, stale %, loading %, in flight %, requested %, collected %: %",
                                 view.framesShown - first,
                                 view.texture.isValid(),
                                 view.stale,
                                 view.isLoading(),
                                 view.inFlight,
                                 view.requestedFrame,
                                 view.collectedFrame,
                                 view.failure.detail.toString()))
    return host.render(window)
}

// The view keeps asking for frames once the first one is back, though nothing changes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let {window: window, view: view, frame: _} = openModel(ref host)
    let shown = view.framesShown
    Threading.waitUntil("the view to keep asking for frames", func|host = ref host, view, shown|()->bool
    {
        host.runFrames(1)
        return view.framesShown >= shown + 3 and not view.stale
    })

    Swag.require(view.framesShown >= shown + 3 and not view.stale)
    discard host.render(window)
}

// Opens the scene fixture in the framed window and waits for its first frame.
func openModel(host: *Testing.HeadlessHost)->struct {window: *ViewerWindow, view: *Viewers.Model.ModelView, frame: Image}
{
    let window = openFramedViewerWindow(host, scopeTestFixturePath("glb/scene.glb"), false)
    let view   = assume cast(*Viewers.Model.ModelView, window.currentView)
    return {window, view, awaitRequestedFrame(host, window, view)}
}

// Returns the screen position of the center of `view`.
func screenCenter(view: *Viewers.Model.ModelView)->Math.Point
{
    var result = view.surfaceRect().center()
    view.surface!.surfaceToScreen(ref result)
    return result
}

// Number of rows and columns of the grid of points that compares frames.
const GridSize = 19_u32

// Returns point `index` of a grid of `GridSize` by `GridSize` points over `view`.
func gridPoint(view: *Viewers.Model.ModelView, index: u32)->struct {x: s32, y: s32}
{
    let rect   = view.surfaceRect()
    let column = index % GridSize + 1
    let row    = index / GridSize + 1
    let x      = rect.x + rect.width * column / (GridSize + 1)
    let y      = rect.y + rect.height * row / (GridSize + 1)
    return {cast(s32, x), cast(s32, y)}
}

// Returns how many points of the grid over `view` differ between two frames of the window.
func changedPoints(view: *Viewers.Model.ModelView, before, after: Image)->u32
{
    var result: u32
    for index in GridSize * GridSize
    {
        let point = gridPoint(view, index)
        if before.pixelColor(point.x, point.y).argb != after.pixelColor(point.x, point.y).argb
        {
            result += 1
        }
    }

    return result
}

// Dragging turns the camera around the scene by the distance travelled, and the window asks for
// and shows a frame from the new point of view.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let {window: window, view: view, frame: first} = openModel(ref host)
    let yaw    = view.camera.yaw.toDegrees()
    let pitch  = view.camera.pitch.toDegrees()
    let center = screenCenter(view)

    host.drag(center, {center.x + 50, center.y - 20})
    Swag.require(view.gesture == .None)
    finishModelNavigation(ref host, view)
    Swag.require(Math.isEqualEpsilon(view.camera.yaw.toDegrees(), yaw - 20, 0.01))
    Swag.require(Math.isEqualEpsilon(view.camera.pitch.toDegrees(), pitch - 8, 0.01))

    let turned = awaitRequestedFrame(ref host, window, view)
    Swag.require(changedPoints(view, first, turned) > 20)

    // Once the button is up, moving the pointer leaves the camera alone.
    host.moveMouse({center.x - 80, center.y + 40})
    Swag.require(Math.isEqualEpsilon(view.camera.yaw.toDegrees(), yaw - 20, 0.01))
}

// Each wheel step brings the camera closer or takes it back, and the window shows the new frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let {window: window, view: view, frame: first} = openModel(ref host)
    let distance = view.camera.distance
    let center   = screenCenter(view)

    host.mouseWheel(center, 1)
    finishModelNavigation(ref host, view)
    Swag.require(Math.isEqualEpsilon(view.camera.distance, distance * 0.85, distance * 0.0001))
    let closer = awaitRequestedFrame(ref host, window, view)
    Swag.require(changedPoints(view, first, closer) > 20)

    host.mouseWheel(center, -1)
    host.mouseWheel(center, -1)
    finishModelNavigation(ref host, view)
    Swag.require(Math.isEqualEpsilon(view.camera.distance, distance / 0.85, distance * 0.0001))
    discard awaitRequestedFrame(ref host, window, view)
}

// A new window size asks for a frame of that size, at the density of the display.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    let {window: window, view: view, frame: _} = openModel(ref host)
    let rect = view.clientRect()
    Swag.require(view.frameWidth == cast(u32, Math.round(rect.width)))
    Swag.require(view.frameHeight == cast(u32, Math.round(rect.height)))

    window.resize(720, 420)
    window.applyLayout()
    let resized = view.clientRect()
    Swag.require(resized.width != rect.width and resized.height != rect.height)

    discard awaitRequestedFrame(ref host, window, view)
    Swag.require(view.frameWidth == cast(u32, Math.round(resized.width)))
    Swag.require(view.frameHeight == cast(u32, Math.round(resized.height)))
}

// The viewer reports the size of the scene, and ignores the pointer until the scene is imported.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Viewers.Model.viewerPlugin(), ref host.root, scopeTestFixturePath("glb/scene.glb"))
    let view   = assume cast(*Viewers.Model.ModelView, result.view)
    let before = view.camera.distance

    var wheel = MouseEvent{kind: .Wheel}
    wheel.delta.y = 1
    view.sendEvent(ref wheel)
    Swag.require(not wheel.accepted and view.camera.distance == before)

    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.identity() == "20 triangles, 2 meshes, 2 nodes")
}
