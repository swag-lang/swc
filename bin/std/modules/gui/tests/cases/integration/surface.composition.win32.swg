#global if #os == Swag.TargetOs.Windows
#global private

using Core, Pixel, Win32, Win32.Gdi32

struct CompositionView
{
    using wnd: Wnd
    upper:     Color = Argb.Red
}

impl IWnd for CompositionView
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        painter.fillRect({0, 0, 500, 48}, .upper)
        painter.fillRect({0, 56, 500, 300}, Argb.Blue)
    }
}

func expectDesktopColor(app: *Application, view: *CompositionView, point: Math.Point, color: Color, channelTolerance: s32 = 0)
{
    let origin = view.surfaceRect()
    var screen = point + Math.Point{origin.x, origin.y}
    view.surface!.surfaceToScreen(ref screen)
    var wait: Time.Stopwatch
    wait.start()
    while wait.elapsedMilliseconds() < 2000
    {
        app.runFrame()
        discard DwmFlush()
        let dc     = GetDC(null)
        let actual = Color.fromAbgr(GetPixel(dc, cast(s32, screen.x), cast(s32, screen.y)) | 0xFF000000)
        discard ReleaseDC(null, dc)
        if Math.abs(cast(s32, actual.r) - color.r) <= channelTolerance and
           Math.abs(cast(s32, actual.g) - color.g) <= channelTolerance and
           Math.abs(cast(s32, actual.b) - color.b) <= channelTolerance
        {
            return
        }
    }

    Swag.require(false, "DirectComposition did not publish the expected desktop pixel")
}

// On a WGL/D3D11 interop device, the compositor presents in GPU memory across paints and resizes.
#[Swag.TestTag("integration.host.windows.composition")]
#test
{
    var app: Application
    let flags   = SurfaceFlags.StandardWindow | .NoShadow | .TopMost
    let surface = expect app.createSurface(140, 140, 360, 240, flags)
    let view    = Wnd.create!{CompositionView}(surface.wnd)
    surface.setView(view)
    surface.show()
    Swag.require(surface.composition.hasPresented(), surface.composition.failure)
    let style = GetWindowLongPtrW(surface.win32Handle(), GWL_EXSTYLE)
    Swag.require(style & WS_EX_NOREDIRECTIONBITMAP)
    Swag.require(not (style & WS_EX_LAYERED))

    expectDesktopColor(ref app, view, {90, 22}, Argb.Red)
    expectDesktopColor(ref app, view, {90, 115}, Argb.Blue)
    view.upper = Argb.Green
    view.invalidateRect({0, 0, 200, 30})
    surface.paint()
    expectDesktopColor(ref app, view, {90, 22}, Argb.Green)
    expectDesktopColor(ref app, view, {90, 115}, Argb.Blue)

    surface.setPosition({140, 140, 456, 271})
    app.runFrame()
    Swag.require(surface.composition.hasPresented(), surface.composition.failure)
    Swag.require(surface.composition.width == 456 and surface.composition.height == 271)
    expectDesktopColor(ref app, view, {90, 22}, Argb.Green)
    expectDesktopColor(ref app, view, {90, 115}, Argb.Blue)
}

// A transparent tool surface is composited over another window with premultiplied alpha.
#[Swag.TestTag("integration.host.windows.composition")]
#test
{
    var app: Application
    let base   = expect app.createSurface(140, 140, 320, 220, .NoShadow | .TopMost)
    let behind = Wnd.create!{CompositionView}(base.wnd)
    behind.upper = Argb.Blue
    base.setView(behind)
    base.show()
    expectDesktopColor(ref app, behind, {80, 22}, Argb.Blue)

    let overlay = expect app.createSurface(140, 140, 320, 220, .NoShadow | .TopMost | .ToolWindow | .NoActivate)
    let view    = Wnd.create!{CompositionView}(overlay.wnd)
    overlay.setView(view)
    overlay.setOpacity(0.5)
    overlay.show()
    Swag.require(overlay.composition.hasPresented(), overlay.composition.failure)
    expectDesktopColor(ref app, view, {80, 22}, Color.fromRgb(128, 0, 127), channelTolerance: 2)
}
