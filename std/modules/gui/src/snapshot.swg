#global public

using Core, Pixel

#[Swag.NoCopy]
private struct ViewSnapshot
{
    app:      Application
    renderer: RenderCpu
    surface:  Surface
    frame:    SurfaceWnd
    root:     Wnd
}

private impl ViewSnapshot
{
    mtd render(width, height: s32, colors: *const ThemeColors, populate: func||(*Wnd))->Image fail
    {
        .app.setRenderer(ref .renderer)
        .app.setMotionPreference(.Reduced)

        .surface.rc = try .app.renderer.createContext(null, width, height)
        .surface.bindPainterToRenderer(.app.renderer)
        .app.renderer.setCurrentContext(.surface.rc)
        .app.renderer.init()
        defer .surface.destroyRendering()

        registerDefaultThemeResources(ref .app.resources)
        registerDefaultStrings(ref .app.resources)
        let theme = Memory.new!{Theme}()
        theme.setupDefault(.app.renderer, ref .app.resources)
        theme.colors                          = deref colors
        theme.metrics.surfaceWnd_ShadowSize   = 0
        theme.metrics.surfaceWnd_CornerRadius = 0
        .app.theme                            = theme
        .app.style.own(theme, ref .app)
        defer .app.releaseRenderResources()

        .surface.app = ref .app
        .surface.setDpiScaleRaw(1)
        .surface.position = {0, 0, cast(f32, width), cast(f32, height)}
        .app.mainSurface  = ref .surface

        .root.itf     = .root
        .root.surface = ref .surface
        .root.style.share(ref .app.style)
        .root.position        = .surface.position
        .root.backgroundStyle = .View

        .frame.itf     = .frame
        .frame.surface = ref .surface
        .frame.style.share(ref .app.style)
        .frame.position = .root.position
        .surface.wnd    = ref .frame
        .frame.view     = ref .root

        .root.sendCreateEvent()
        .root.sendResizeEvent()
        defer
        {
            .root.destroy()
            .app.sendDestroyEvents()
            .app.sendPostedEvents()
            .app.deletePointers()
        }

        populate(ref .root)
        .root.applyLayout()
        .surface.invalidate()
        .surface.paintWnd(ref .root)
        if not .surface.renderFailure.isEmpty()
        {
            return {}
        }

        return .app.renderer.readRenderTarget(ref .surface.rt, 0, 0, width, height)
    }
}

// Paints a borrowed view tree into an owned software image.
//
// The callback builds its controls under the supplied root. It runs synchronously on the
// calling thread, and the root and all its children are destroyed before this function returns.
// Populate the controls with data that is already available. No native window, input loop,
// or timers run during the snapshot. Width and height are both logical and physical pixels.
func renderViewImage(width, height: s32, colors: *const ThemeColors, populate: func||(*Wnd))->Image fail
{
    var snapshot: ViewSnapshot
    return try snapshot.render(width, height, colors, populate)
}
