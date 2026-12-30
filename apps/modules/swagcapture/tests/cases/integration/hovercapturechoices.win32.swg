#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Pixel, Win32

func captureChoice(app: *Application, choice: *ComboBox, index: u32)->Image
{
    // Let the hover animation finish and read the frame Windows actually composited.
    Threading.waitUntil("the hover animation to end", func|app|()->bool
    {
        app.runFrame()
        return app.animator.activeCount() == 0
    })

    app.runFrame()
    discard DwmFlush()

    let segment = choice.segmentBounds(index)
    let corner  = choice.localToSurface(segment.topLeft())
    let rect    = Math.Rectangle{corner.x, corner.y, segment.width, segment.height}
    let surface = unwrap choice.surface
    var origin  = rect.topLeft()
    surface.surfaceToScreen(ref origin)
    return expect getScreenRectImage(false, cast(s32, origin.x), cast(s32, origin.y), cast(s32, rect.width * surface.dpiScale), cast(s32, rect.height * surface.dpiScale))
}

func visiblyDiffers(rest, current: Image)->bool
{
    var changed = 0_u32
    for y in rest.height
    {
        for x in rest.width
        {
            let a     = rest.pixelColor(cast(s32, x), cast(s32, y))
            let b     = current.pixelColor(cast(s32, x), cast(s32, y))
            let red   = Math.abs(cast(s32, a.r) - b.r)
            let green = Math.abs(cast(s32, a.g) - b.g)
            let blue  = Math.abs(cast(s32, a.b) - b.b)
            if Math.max(red, Math.max(green, blue)) >= 8
            {
                changed += 1
            }
        }
    }

    return changed >= 20
}

// The pointer message reaches the window on the desktop's own time: frames are read until the
// choice looks as expected.
func waitChoice(app: *Application, choice: *ComboBox, index: u32, rest: Image, differs: bool, what: string)->Image
{
    var result: Image
    Threading.waitUntil(what, func|app, choice, index, ref rest, differs, ref result|()->bool
    {
        result = captureChoice(app, choice, index)
        return visiblyDiffers(rest, result) == differs
    })
    return result
}

// Move across the capture window's choices, then select a delay with the mouse.
#[Swag.TestTag("integration.capture.hub.hover")]
#test
{
    Swag.require(Env.hasArgument("swag.capture.native-screen=true"), "this integration requires actual desktop pixels")
    var journey: CaptureJourney
    journey.setup()
    journey.app.setAppearance(.Dark)
    journey.main.captureOptions.pictureDestination = .InPlace
    journey.main.captureOptions.delay = 0

    // Keep the window on the fixture's monitor regardless of where the desktop pointer starts.
    journey.main.hubBounds = journey.surface.position
    journey.main.showHub()
    let panel     = unwrap journey.main.residentPanel
    let menu      = panel.menu
    let choices   = unwrap panel.pictureChoices
    let delays    = testDelayChoice(menu.children[1])
    let surface   = unwrap panel.surface

    // Screen samples must come from this test window even when another app repaints behind it.
    surface.updateFlags(add: .TopMost)
    var input = Gui.Testing.DesktopInput.create(journey.app, surface)

    let row   = unwrap menu.items[1]
    let entry = menu.localToSurface(Math.Point{menu.position.width * 0.5, row.pos + row.size * 0.5})
    journey.waitFor("capture window accepts desktop input", func|surface, entry|()->bool
    {
        var screen = entry
        surface.surfaceToScreen(ref screen)
        let hit = WindowFromPoint({cast(s32, screen.x), cast(s32, screen.y)})
        return hit and GetAncestor(hit, GA_ROOT) == surface.win32Handle()
    })
    input.moveTo(menu, entry)
    let clipboardRest = captureChoice(journey.app, choices, 0)
    let delayRest     = captureChoice(journey.app, delays, 1)

    input.moveTo(choices, testSegmentCenter(choices, 0))
    discard waitChoice(journey.app, choices, 0, clipboardRest, true, "Clipboard to respond to the pointer coming from a menu row")
    input.moveTo(delays, testSegmentCenter(delays, 1))
    discard waitChoice(journey.app, delays, 1, delayRest, true, "the delay to respond to the pointer")
    discard waitChoice(journey.app, choices, 0, clipboardRest, false, "Clipboard to rest")
    input.moveTo(menu, entry)
    discard waitChoice(journey.app, delays, 1, delayRest, false, "the delay to rest")

    var point = testSegmentCenter(delays, 1)
    input.moveTo(delays, point)
    discard waitChoice(journey.app, delays, 1, delayRest, true, "the delay to respond again after leaving and reentering it")
    Swag.require(choices.selectedIndex == 1 and delays.selectedIndex == 0)
    surface.surfaceToScreen(ref point)
    input.clickDesktopPoint(point)
    Swag.require(delays.selectedIndex == 1 and journey.main.captureOptions.delay == 3)
}
