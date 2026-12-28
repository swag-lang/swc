#global if #os == Swag.TargetOs.Windows
#global private

using Core

// Publishing a native frame must eventually leave the window idle, including after a repaint.
#[Swag.TestTag("integration.host.windows")]
#test
{
    var app: Application
    app.frameTrace.enabled  = true
    app.frameTrace.warmedUp = 20
    let surface = expect app.createSurface(40, 40, 320, 180, surfaceId: "gui-idle-presentation-test")
    surface.show()

    for _ in 2
    {
        surface.invalidate()

        // Idle is sixteen turns in a row that present nothing: a late native message can ask for
        // one more frame, which starts the count again.
        var frames: u64
        var idle:   u32
        Threading.waitUntil("the window to stop presenting", func|ref app, surface, ref frames, ref idle|()->bool
        {
            app.runFrame()
            if surface.isDirty or app.frameTrace.frames != frames
            {
                frames = app.frameTrace.frames
                idle   = 0
                return false
            }

            idle += 1
            return idle >= 16
        })
    }

    surface.invalidate()
    Swag.require(app.nativeFrameWaitMicroseconds(0) == 0)
}
