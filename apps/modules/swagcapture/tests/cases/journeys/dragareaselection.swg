#global private

using Core, Gui, Pixel

// Dragging an area repaints the overlay at every move. Its edge is a hairline: the renderer must
// not work on the whole area it surrounds, which made a large selection slower to drag than a
// small one.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: CaptureJourney
    journey.setup()

    let desktop = expect getDesktopImage(false)
    g_DesktopTexture = g_App.renderer.addImage(desktop)
    defer g_App.renderer.removeTexture(ref g_DesktopTexture)
    beginAreaSelection()
    defer beginAreaSelection()
    g_DesktopX, g_DesktopY = 0
    g_ScreenWidth          = desktop.width
    g_ScreenHeight         = desktop.height
    journey.main.captureOptions.drawCross = true

    let overlay = expect createCaptureOverlay()
    defer overlay.destroy()
    let room      = overlay.size()
    with let area = Wnd.create!{CaptureRectWnd}(overlay.wnd)
    {
        .main = journey.main
        .setPosition(0, 0, room.x, room.y)
    }

    area.createHints()
    overlay.setView(area)
    overlay.show()

    // The real pointer of the desktop must not take part in the drag.
    area.enable(false)

    let ogl = assume cast(*RenderOgl, g_App.renderer)
    let k   = area.deviceScale()
    for share in [0.2_f32, 0.9_f32]
    {
        const Warmup = 5_u32
        const Frames = 10_u32
        var pointer = MouseEvent{kind: .Pressed, button: .Left, surfacePos: {8, 8}}
        area.sendEvent(ref pointer)
        pointer.kind = .Move
        for step in Warmup + Frames
        {
            if step == Warmup
            {
                ogl.resetScratchCounters()
            }

            let back = cast(f32, step)
            pointer.surfacePos = {room.x * share - back, room.y * share - back}
            area.sendEvent(ref pointer)
            g_App.runFrame()
        }

        // The loupe and the guides stay under a quarter of a million device pixels a frame.
        let zone = getGrabRect()
        Swag.require(area.startGrab and zone.width > room.x * k * share * 0.8)
        let perFrame = ogl.scratchClearedPixels / Frames
        Swag.require(perFrame > 0 and perFrame < cast(u64, 250_000 * k * k))
        area.startGrab = false
    }
}
