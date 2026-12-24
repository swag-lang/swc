#global if #os == Swag.TargetOs.Linux
#global private

using Core

const HoldMs = 1100_u64     // Longer than the repeat delay of an X11 server.

func runFor(app: *Application, milliseconds: u64)
{
    var watch: Time.Stopwatch
    watch.start()
    while watch.elapsedMilliseconds() < milliseconds
    {
        app.runFrame()
    }
}

func waitForFocus(app: *Application, surface: *Surface)
{
    var watch: Time.Stopwatch
    watch.start()
    while app.nativeFocusSurface != surface
    {
        app.runFrame()
        Swag.require(watch.elapsedMilliseconds() < 10_000, "the window did not take the keyboard focus")
    }
}

// A key held across a modal box is one press: its repeats reach neither the box nor the window that takes the focus back.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var app: Application
    app.setMotionPreference(.Reduced)
    let surface = expect app.createSurface(60, 50, 320, 240, surfaceId: "linux-held-key")
    surface.show()
    surface.wnd.view.focusPolicy = .Click
    surface.wnd.view.setFocus()

    var presses, releases, boxPresses, boxRunes: u32
    surface.wnd.view.hookOnEvent = func|ref presses, ref releases, ref boxPresses, ref boxRunes|(wnd, event)->bool
    {
        if not (event is KeyEvent)
        {
            return false
        }

        let key = assume cast(*KeyEvent, event)
        if key.key != .O
        {
            return false
        }

        if key.kind == .Released
        {
            releases += 1
        }

        if key.kind == .Pressed
        {
            presses += 1
            if presses == 1
            {
                let dialog = Dialog.create(unwrap wnd.surface, 200, 120, "Box")
                dialog.hookOnEvent = func|ref boxPresses, ref boxRunes|(_, inner)->bool
                {
                    if inner is KeyEvent as innerKey
                    {
                        boxPresses += innerKey.kind == .Pressed ? 1 : 0
                        boxRunes   += innerKey.kind == .Character ? 1 : 0
                    }

                    return false
                }

                var watch: Time.Stopwatch
                watch.start()
                discard dialog.runModal(func|dialog, watch = ref watch|(_)
                {
                    if watch.elapsedMilliseconds() >= HoldMs
                    {
                        dialog.closeWithResult(Dialog.BtnOk)
                    }
                })
            }
        }

        return true
    }

    defer surface.wnd.view.hookOnEvent = null
    var input = Testing.DesktopInput.create(ref app, surface)
    waitForFocus(ref app, surface)
    input.sendNativeKey(.O, true)
    runFor(ref app, 50)
    runFor(ref app, 300)
    Swag.require(presses == 1, Format.toString("the held key was pressed % times in the window", presses))
    Swag.require(boxPresses == 0 and boxRunes == 0, Format.toString("the box took % presses and % characters", boxPresses, boxRunes))

    input.sendNativeKey(.O, false)
    runFor(ref app, 100)
    input.sendNativeKey(.O, true)
    runFor(ref app, 100)
    input.sendNativeKey(.O, false)
    runFor(ref app, 100)
    Swag.require(presses == 2 and releases >= 1, "a new press of the same key must be seen")
}

// Without key repetition, a held key writes its character once, however long the server repeats it.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var app: Application
    app.setMotionPreference(.Reduced)
    let surface = expect app.createSurface(60, 50, 320, 240, surfaceId: "linux-held-character")
    surface.show()
    surface.wnd.view.focusPolicy = .Click
    surface.wnd.view.setFocus()
    var characters: u32
    surface.wnd.view.hookOnEvent = func|ref characters|(_, event)->bool
    {
        if event is KeyEvent as key where key.kind == .Character
        {
            characters += 1
        }

        return false
    }

    defer surface.wnd.view.hookOnEvent = null
    var input = Testing.DesktopInput.create(ref app, surface)
    waitForFocus(ref app, surface)
    for repeated in [false, true]
    {
        characters = 0
        app.keyboard.repeatEnabled = repeated
        input.sendNativeKey(.O, true)
        runFor(ref app, HoldMs)
        input.sendNativeKey(.O, false)
        runFor(ref app, 100)
        Swag.require(repeated ? characters > 1 : characters == 1,
                     Format.toString("% characters were written with repetition %", characters, repeated))
    }
}
