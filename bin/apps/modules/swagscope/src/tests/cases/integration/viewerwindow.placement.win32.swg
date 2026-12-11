#global if #os == Swag.TargetOs.Windows
#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Win32

// Logical placement and the native HWND must agree after every presentation transition.
func assertViewerNativeBounds(surface: *Surface)
{
    var bounds: RECT
    let measured = GetWindowRect(surface.win32Handle(), ref bounds)
    Swag.require(measured)
    Swag.require(bounds.left == cast(s32, surface.position.x) and
                 bounds.top == cast(s32, surface.position.y) and
                 bounds.right == cast(s32, surface.position.right()) and
                 bounds.bottom == cast(s32, surface.position.bottom()))
}

// Optional capture pacing belongs to the observer, never to the placement implementation.
func observeViewerPlacement(app: *Application)
{
    app.runFrame()
    if Env.variable("SWAG_SCOPE_PLACEMENT_CAPTURE").isEmpty()
    {
        return
    }

    var watch: Time.Stopwatch
    watch.restart()
    while watch.elapsedMicroseconds() < 500_000
    {
        app.runFrame()
        Threading.Thread.sleep(1_ms)
    }
}

// Set SWAG_SCOPE_PLACEMENT_DOCUMENT to exercise a local document instead of the shipped fixture.
// Calls target this viewer directly, so another application's focus cannot redirect the test.
#[Swag.TestTag("integration.host.windows")]
#test
{
    var app: Application
    registerAppStrings(ref app.resources)
    let surface = expect app.createSurface(80, 50, ViewerWindow.MinWidth, 680, surfaceId: "scope-placement-test")
    app.theme.setDark()
    app.notifyThemeChanged()
    let window   = ViewerWindow.create(surface.wnd, createViewerPluginRegistry())
    var fileName = Env.variable("SWAG_SCOPE_PLACEMENT_DOCUMENT")
    if fileName.isEmpty()
    {
        fileName = Path.combine(testSourceRoot(#curlocation), "fixtures/md/markdown-images.md")
    }

    window.openFile(fileName, remember: false)
    surface.show()

    var watch: Time.Stopwatch
    watch.restart()
    while watch.elapsedMicroseconds() < 10_000_000
    {
        app.runFrame()
        if window.currentView is Markdown.View as view where not view.isLoading()
        {
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    Swag.require(not expect cast(*Markdown.View, window.currentView).isLoading())
    let normal = surface.position
    Swag.require(not surface.isMaximized)
    observeViewerPlacement(ref app)

    for fromMaximized in [false, true, false, true, false, true]
    {
        if fromMaximized
        {
            surface.showMaximized()
            observeViewerPlacement(ref app)
        }

        let previous = surface.position
        window.sendCommandEvent(ViewerCommands.FullScreen)
        Swag.require(window.fullScreen and not surface.isMaximized)
        Swag.require(surface.position == Env.monitorForRectangle(normal).physicalBounds)
        Swag.require(IsWindowVisible(surface.win32Handle()))
        observeViewerPlacement(ref app)
        assertViewerNativeBounds(surface)
        Swag.require(window.currentView!.padding.y == 0 and window.documentHost.padding.y == 0)
        Swag.require(expect Testing.verifyNativePresentation(surface))

        window.sendCommandEvent(ViewerCommands.FullScreen)
        Swag.require(not window.fullScreen and surface.isMaximized == fromMaximized)
        Swag.require(surface.position == previous)
        Swag.require(IsWindowVisible(surface.win32Handle()))
        observeViewerPlacement(ref app)
        assertViewerNativeBounds(surface)
        Swag.require(window.currentView.padding.y == window.stripInset())
        Swag.require(expect Testing.verifyNativePresentation(surface))
        surface.showNormal()
        Swag.require(surface.position == normal)
        observeViewerPlacement(ref app)
    }
}
