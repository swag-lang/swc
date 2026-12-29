#global if #os == Swag.TargetOs.Linux
#global private

using Core, Pixel

func waitForNativeTheme(app: *Application, ack, wanted: string, light: bool)
{
    Threading.waitUntil("the native theme change", func|app, ack, wanted, light|()->bool
    {
        app.runFrame()
        let response = catch File.readAllText(ack) orelse String.from("")
        return response == wanted and app.usesLightTheme() == light
    })
}

func waitForNativeMotion(app: *Application, ack, wanted: string, reduced: bool)
{
    Threading.waitUntil("the native motion preference change", func|app, ack, wanted, reduced|()->bool
    {
        app.runFrame()
        let response = catch File.readAllText(ack) orelse String.from("")
        return response == wanted and app.isReducedMotion() == reduced
    })
}

// An independent XSETTINGS owner changes the actual native GUI while it remains open.
#[Swag.TestTag("integration.desktop")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1")
    var temporary = Path.combine(Env.getSpecialDirectory(.Temp), "swag-native-theme-XXXXXX")
    Swag.require(Linux.mkdtemp(temporary.storage()) == temporary.buffer)
    defer expect Directory.delete(temporary, recurse: true)
    let script = guiTestFixturePath("xsettings.x11.peer.py")
    var peer   = expect Env.startProcess(Env.StartInfo{fileName: "python3",
                                                       arguments: [script.toString(), temporary.toString()],
                                                       standardOutput: .Pipe, standardError: .Pipe})
    defer { discard catch peer.kill()
        discard catch peer.waitForExit() }
    let ready = Path.combine(temporary, "ready")
    Threading.waitUntil("the XSETTINGS peer to be ready", func|ready = ready.toString(), ref peer|()->bool
    {
        discard expect peer.tryWaitForExit(0_ms)
        Swag.require(peer.isRunning() or File.exists(ready), peer.standardError())
        return File.exists(ready)
    })

    var app: Application
    app.setMotionPreference(.Reduced)
    let surface = expect app.createSurface(60, 50, 400, 300, surfaceId: "linux-native-theme")
    surface.show()
    app.refreshSystemAppearance()
    app.setAppearance(.System)
    for _ in 8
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
    waitForNativeTheme(ref app, ack.toString(), "dark", false)
    for _ in 4
    {
        app.runFrame()
    }

    let darkPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)
    Swag.require(lightPixel != darkPixel, "native surface did not repaint with the dark theme")
    Swag.require(themeChanges > 0, "dark theme did not emit a portable notification")
    let changesAfterDark = themeChanges

    discard expect File.writeAllText(command, "light")
    waitForNativeTheme(ref app, ack.toString(), "light", true)
    for _ in 4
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
    waitForNativeMotion(ref app, ack.toString(), "reduce", true)
    Swag.require(not app.animator.isActive(first), "running decoration survived reduced motion")

    discard expect File.writeAllText(command, "restore")
    waitForNativeMotion(ref app, ack.toString(), "restore", false)
    let second = app.animator.animateF32(surface.wnd.view,
                                         AnimationChannel.from("linux.native.motion.second"),
                                         0,
                                         1,
                                         func(_, _) {},
                                         options)
    Swag.require(app.animator.isActive(second), "desktop animation preference did not recover")
    app.animator.cancel(second)

    discard expect File.writeAllText(command, "dark")
    waitForNativeTheme(ref app, ack.toString(), "dark", false)
    discard expect File.writeAllText(command, "reduce")
    waitForNativeMotion(ref app, ack.toString(), "reduce", true)
    let changesBeforeExit = themeChanges
    discard expect peer.kill()
    discard expect peer.waitForExit()
    Threading.waitUntil("the loss of the XSettings owner to restore the defaults", func|ref app|()->bool
    {
        app.runFrame()
        return app.usesLightTheme() and not app.isReducedMotion()
    })
    Swag.require(themeChanges > changesBeforeExit, "XSettings owner loss did not notify the theme change")
    for _ in 4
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
    Threading.waitUntil("the settings of the next XSettings owner", func|ref app|()->bool
    {
        app.runFrame()
        return not app.usesLightTheme() and app.isReducedMotion()
    })
    Swag.require(themeChanges > changesBeforeHandoff, "new XSettings owner did not notify the theme change")
    for _ in 4
    {
        app.runFrame()
    }

    let handoffPixel = app.renderer.readRenderTarget(ref surface.rt, 200, 150, 1, 1).pixelColor(0, 0)
    Swag.require(handoffPixel == darkPixel, "new XSettings owner did not repaint the native surface")
}
