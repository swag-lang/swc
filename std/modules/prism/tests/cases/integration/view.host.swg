#global private

using Core

struct UnrenderableHostOverlay {}

impl IRenderOverlay for UnrenderableHostOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        fail Errors.BadParameterError{"host overlay rejected the frame"}
    }

    mtd impl release(_: IDevice) {}
}

// A host device observes the accepted request, its submitted target and a later terminal failure.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:    IDevice = device
    var broken: UnrenderableHostOverlay
    let view = expect View.openBorrowed(device)
    defer View.close(view)
    view.setProfiling(false)
    view.setRenderSettings(cpuRenderSettings())

    var scene = screenCube()
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    let replaced = view.request(camera, 24, 16, {0, 0, 0, 1})
    let wanted   = view.request(camera, 32, 24, {0, 0, 0, 1})
    let pending  = view.status()
    Swag.require(wanted == replaced + 1 and pending.requestedFrame == wanted and pending.completedFrame == 0)

    let previous = device.graphicsTicket()
    Swag.require(expect view.drawBorrowedRequest(), view.frameFailure())
    let submitted = device.graphicsTicket()
    let completed = view.status()
    Swag.require(completed.completedFrame == wanted and completed.failure.isEmpty())
    Swag.require(completed.resolution.outputWidth == 32 and completed.resolution.outputHeight == 24)
    Swag.require(submitted.value > previous.value)

    var copiedSerial = Swag.U64.Max
    Swag.require(view.takeFrame(ref copiedSerial).pixels.isEmpty() and copiedSerial == 0)
    expect gpu.wait(submitted)
    Swag.require(not (expect view.drawBorrowedRequest()))
    let presented = view.takeBorrowedFrame()
    Swag.require(presented.lease.isValid() and
                 presented.serial == wanted and
                 presented.ready.value == submitted.value)
    defer Swag.require(view.releaseBorrowedFrame(presented.lease))
    view.setPresentedFrame(presented.serial)
    Swag.require(not view.takeBorrowedFrame().lease.isValid())

    let overlays: [1] IRenderOverlay = [ref broken]
    view.setOverlays(overlays)
    let failed = view.request(camera, 32, 24, {0, 0, 0, 1})
    Swag.require(not (expect view.drawBorrowedRequest()))
    let terminal = view.status()
    Swag.require(terminal.requestedFrame == failed and terminal.completedFrame == failed)
    Swag.require(terminal.failure.contains("host overlay rejected the frame"))
    copiedSerial = Swag.U64.Max
    Swag.require(view.takeFrame(ref copiedSerial).pixels.isEmpty() and copiedSerial == 0)
    Swag.require(not view.takeBorrowedFrame().lease.isValid())

    expect gpu.wait(device.graphicsTicket())
    Swag.require(not (expect view.drawBorrowedRequest()) and view.status().completedFrame == failed)
}
