#global private

using Swag, Core, Gui

var g_Released: u32     // Windows of the test that were released.

struct ClosedWindow
{
    using frame: FrameWnd
}

impl ClosedWindow
{
    mtd opDrop() { g_Released += 1 }
}

// The command that records, and what called it, can still read a window that closes meanwhile.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    g_Released = 0

    let window  = Wnd.create!{ClosedWindow}(journey.main)
    let options = ref journey.main.captureOptions
    options.recordCountdown  = false
    options.captureCursor    = false
    options.recordMaxSeconds = 1

    var frames = 0_u32
    journey.watch.restart()
    journey.app.sigFrame += func|journey = ref journey, window, frames = ref frames|(_)
    {
        journey.requireProgress("the recording")
        deref frames += 1
        if deref frames == 2
        {
            window.destroy()
        }

        if deref frames == 5
        {
            g_Recorder!.cancel()
        }
    }

    let capture = expect Recorder.record(journey.main, {100, 100, 64, 48})
    journey.app.sigFrame.clear()
    Swag.require(capture == null and frames == 5)
    Swag.require(g_Released == 0 and window.isPendingDestroy)

    journey.app.runFrame()
    Swag.require(g_Released == 1 and journey.app.surfaces.count == 1)
}

// The selection of an area waits the same way.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()
    g_Released = 0

    let window = Wnd.create!{ClosedWindow}(journey.main)
    window.destroy()
    journey.app.sigFrame += func(_) { g_Exit = true }
    Swag.require(not waitForCapture())
    journey.app.sigFrame.clear()
    Swag.require(g_Released == 0 and window.isPendingDestroy)

    journey.app.runFrame()
    Swag.require(g_Released == 1)
}
