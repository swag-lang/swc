#global if #os == Swag.TargetOs.Linux
#global private

using Core, Gui

// X11 reports the native origin; full-window pixel comparison also verifies its size.
func waitForViewerNativeBounds(app: *Application, surface: *Surface, expected: Math.Rectangle) fail
{
    Threading.waitUntil("the requested native X11 bounds", func|app, surface, expected|()->bool
    {
        app.runFrame()
        var origin = Math.Point{0, 0}
        surface.surfaceToScreen(ref origin)
        return surface.position == expected and
               origin == {expected.x, expected.y} and
               surface.renderingContext().width == cast(s32, expected.width) and
               surface.renderingContext().height == cast(s32, expected.height) and
               expect Testing.verifyNativePresentation(surface)
    })
}

// Repeated full-screen transitions must restore normal placement and document insets.
#[Swag.TestTag("integration.application.placement")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1")
    var app: Application
    registerAppStrings(ref app.resources)
    let surface = expect app.createSurface(80, 50, ViewerWindow.MinWidth, 680, surfaceId: "scope-linux-placement-test")
    let window  = ViewerWindow.create(surface.wnd, createViewerPluginRegistry())
    window.openFile(Path.combine(testSourceRoot(#curlocation), "fixtures/md/markdown-images.md"), remember: false)
    surface.show()

    Threading.waitUntil("the document to load", func|app = ref app, window|()->bool
    {
        app.runFrame()
        if not (window.currentView is Markdown.View)
        {
            return false
        }

        return not (assume cast(*Markdown.View, window.currentView)).isLoading()
    })

    Swag.require(not expect cast(*Markdown.View, window.currentView).isLoading())
    let normal  = surface.position
    let monitor = Env.monitorForRectangle(normal)
    expect waitForViewerNativeBounds(ref app, surface, normal)

    for fromMaximized in [false, true, false]
    {
        if fromMaximized
        {
            surface.showMaximized()
            expect waitForViewerNativeBounds(ref app, surface, monitor.physicalWorkArea)
            Swag.require(surface.isMaximized)
        }

        let previous = surface.position
        window.sendCommandEvent(ViewerCommands.FullScreen)
        Swag.require(window.fullScreen and not surface.isMaximized)
        expect waitForViewerNativeBounds(ref app, surface, monitor.physicalBounds)
        Swag.require(window.currentView!.padding.y == 0 and window.documentHost.padding.y == 0)

        window.sendCommandEvent(ViewerCommands.FullScreen)
        expect waitForViewerNativeBounds(ref app, surface, previous)
        Swag.require(not window.fullScreen and surface.isMaximized == fromMaximized)
        Swag.require(window.currentView.padding.y == window.stripInset())
        surface.showNormal()
        expect waitForViewerNativeBounds(ref app, surface, normal)
    }
}
