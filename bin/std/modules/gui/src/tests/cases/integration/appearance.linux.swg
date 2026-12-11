#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Linux
#global private

using Core, Pixel

func waitForNativeTheme(app: *Application, ack, wanted: string, light: bool)->bool
{
    let deadline = Time.monotonicMilliseconds() + 4000
    while Time.monotonicMilliseconds() < deadline
    {
        app.runFrame()
        let response = catch File.readAllText(ack) orelse String.from("")
        if response == wanted and app.usesLightTheme() == light
        {
            return true
        }
    }

    return false
}

func waitForNativeMotion(app: *Application, ack, wanted: string, reduced: bool)->bool
{
    let deadline = Time.monotonicMilliseconds() + 4000
    while Time.monotonicMilliseconds() < deadline
    {
        app.runFrame()
        let response = catch File.readAllText(ack) orelse String.from("")
        if response == wanted and app.isReducedMotion() == reduced
        {
            return true
        }
    }

    return false
}

// An independent XSETTINGS owner changes the actual native GUI while it remains open.
#[Swag.TestTag("integration.desktop")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1")
    var temporary = Path.combine(Env.getSpecialDirectory(.Temp), "swag-native-theme-XXXXXX")
    Swag.require(Linux.mkdtemp(temporary.storage()) == temporary.buffer)
    defer expect Directory.delete(temporary, recurse: true)
    let script = Path.combine(testSourceRoot(), "fixtures/py/xsettings.x11.peer.py")
    var peer   = expect Env.startProcess(Env.StartInfo{fileName: "python3",
                                                       arguments: [script.toString(), temporary.toString()],
                                                       standardOutput: .Pipe, standardError: .Pipe})
    defer { discard catch peer.kill(); discard catch peer.waitForExit(); }
    let ready    = Path.combine(temporary, "ready")
    let deadline = Time.monotonicMilliseconds() + 3000
    while not File.exists(ready) and Time.monotonicMilliseconds() < deadline
    {
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(File.exists(ready), peer.standardError())

    var app: Application
    app.setMotionPreference(.Reduced)
    let surface = expect app.createSurface(60, 50, 400, 300, surfaceId: "linux-native-theme")
    surface.show()
    app.refreshSystemAppearance()
    app.setAppearance(.System)
    for 8
    {
        app.runFrame()
    }

    Swag.require(app.usesLightTheme())
    var themeChanges: u32
    surface.wnd.view.hookOnEvent = func|ref themeChanges|(_, event)->bool
    {
        if event is NotifyEvent as notice where notice.kind == .ThemeChanged
        {
            themeChanges += 1
        }

        return false
    }

    defer surface.wnd.view.hookOnEvent = null
    let lightPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)

    let command = Path.combine(temporary, "command")
    let ack     = Path.combine(temporary, "ack")
    discard expect File.writeAllText(command, "dark")
    Swag.require(waitForNativeTheme(ref app, ack.toString(), "dark", false))
    for 4
    {
        app.runFrame()
    }

    let darkPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)
    Swag.require(lightPixel != darkPixel, "native surface did not repaint with the dark theme")
    Swag.require(themeChanges > 0, "dark theme did not emit a portable notification")
    let changesAfterDark = themeChanges

    discard expect File.writeAllText(command, "light")
    Swag.require(waitForNativeTheme(ref app, ack.toString(), "light", true))
    for 4
    {
        app.runFrame()
    }

    let restoredPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)
    Swag.require(restoredPixel == lightPixel, "native surface did not restore the light theme")
    Swag.require(themeChanges > changesAfterDark, "light theme did not emit a portable notification")

    // A live desktop motion change must finish already running decoration and allow it again
    // when animations are reenabled.
    app.setMotionPreference(.System)
    Swag.require(not app.isReducedMotion())
    var options: AnimationOptions
    options.duration = 10000_ms
    let first = app.animator.animateF32(surface.wnd.view,
                                        AnimationChannel.from("linux.native.motion.first"),
                                        0,
                                        1,
                                        func(_, _) {},
                                        options)
    Swag.require(app.animator.isActive(first))
    discard expect File.writeAllText(command, "reduce")
    Swag.require(waitForNativeMotion(ref app, ack.toString(), "reduce", true))
    Swag.require(not app.animator.isActive(first), "running decoration survived reduced motion")

    discard expect File.writeAllText(command, "restore")
    Swag.require(waitForNativeMotion(ref app, ack.toString(), "restore", false))
    let second = app.animator.animateF32(surface.wnd.view,
                                         AnimationChannel.from("linux.native.motion.second"),
                                         0,
                                         1,
                                         func(_, _) {},
                                         options)
    Swag.require(app.animator.isActive(second), "desktop animation preference did not recover")
    app.animator.cancel(second)

    discard expect File.writeAllText(command, "dark")
    Swag.require(waitForNativeTheme(ref app, ack.toString(), "dark", false))
    discard expect File.writeAllText(command, "reduce")
    Swag.require(waitForNativeMotion(ref app, ack.toString(), "reduce", true))
    let changesBeforeExit = themeChanges
    discard expect peer.kill()
    discard expect peer.waitForExit()
    let fallbackDeadline = Time.monotonicMilliseconds() + 4000
    while (not app.usesLightTheme() or app.isReducedMotion()) and Time.monotonicMilliseconds() < fallbackDeadline
    {
        app.runFrame()
    }

    Swag.require(app.usesLightTheme() and not app.isReducedMotion(), "XSettings owner loss did not restore defaults")
    Swag.require(themeChanges > changesBeforeExit, "XSettings owner loss did not notify the theme change")
    for 4
    {
        app.runFrame()
    }

    let fallbackPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)
    Swag.require(fallbackPixel == lightPixel, "XSettings owner loss did not repaint the native surface")

    // The next selection owner announces itself with a MANAGER event. A running surface must
    // take up its settings without reopening the display or creating another application.
    let changesBeforeHandoff = themeChanges
    peer = expect Env.startProcess(Env.StartInfo{fileName: "python3",
                                                 arguments: [script.toString(), temporary.toString(), "dark", "reduce"],
                                                 standardOutput: .Pipe, standardError: .Pipe})
    let handoffDeadline = Time.monotonicMilliseconds() + 4000
    while (app.usesLightTheme() or not app.isReducedMotion()) and Time.monotonicMilliseconds() < handoffDeadline
    {
        app.runFrame()
    }

    Swag.require(not app.usesLightTheme() and app.isReducedMotion(), peer.standardError())
    Swag.require(themeChanges > changesBeforeHandoff, "new XSettings owner did not notify the theme change")
    for 4
    {
        app.runFrame()
    }

    let handoffPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)
    Swag.require(handoffPixel == darkPixel, "new XSettings owner did not repaint the native surface")
}
