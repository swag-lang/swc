#global if #os == Swag.TargetOs.Windows
#global private

using Core, Gui, Pixel, Win32

func captureChoice(app: *Application, choice: *Wnd)->Image
{
    // Let the hover animation finish and read the frame Windows actually composited.
    Threading.waitUntil("the hover animation to end", func|app|()->bool
    {
        app.runFrame()
        return app.animator.activeCount() == 0
    })

    app.runFrame()
    discard DwmFlush()

    let rect    = choice.surfaceRect()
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
func waitChoice(app: *Application, choice: *Wnd, rest: Image, differs: bool, what: string)->Image
{
    var result: Image
    Threading.waitUntil(what, func|app, choice, ref rest, differs, ref result|()->bool
    {
        result = captureChoice(app, choice)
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
    let clipboard = assume cast(*IconButton, choices.children[0])
    let annotate  = assume cast(*IconButton, choices.children[1])
    let delays    = assume cast(*StackLayoutCtrl, menu.children[1])
    let delay     = assume cast(*IconButton, delays.children[2])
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
    let clipboardRest = captureChoice(journey.app, clipboard)
    let annotateRest  = captureChoice(journey.app, annotate)
    let delayRest     = captureChoice(journey.app, delay)

    input.moveTo(clipboard, clipboard.surfaceRect().center())
    discard waitChoice(journey.app, clipboard, clipboardRest, true,
                       "the Clipboard button to respond to the pointer coming from a menu row")

    input.moveTo(annotate, annotate.surfaceRect().center())
    discard waitChoice(journey.app, annotate, annotateRest, true, "a selected button to respond to the pointer")
    discard waitChoice(journey.app, clipboard, clipboardRest, false, "the Clipboard button to rest")
    input.moveTo(delay, delay.surfaceRect().center())
    discard waitChoice(journey.app, delay, delayRest, true, "the delay to respond to the pointer")
    discard waitChoice(journey.app, annotate, annotateRest, false, "the selected button to rest")
    input.moveTo(menu, entry)
    discard waitChoice(journey.app, delay, delayRest, false, "the delay to rest")
    input.moveTo(delay, delay.surfaceRect().center())
    let delayHot = waitChoice(journey.app, delay, delayRest, true, "the delay to respond again after leaving and reentering it")
    Swag.require(annotate.isChecked and not clipboard.isChecked and not delay.isChecked)

    input.click(delay)
    Swag.require(delay.isChecked and journey.main.captureOptions.delay == 3)
    let delaySelected = captureChoice(journey.app, delay)

    // Sample the fill between the glyph and the label, inside the selection outline.
    let x = delayHot.width / 2
    let y = delayHot.height / 2
    Swag.require(delayHot.pixelColor(x, y) == delaySelected.pixelColor(x, y),
                 "the hover and selected backgrounds must use the same tint")
}
