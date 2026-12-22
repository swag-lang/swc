#global private

using Core, Gui, Pixel

// The dimmed desktop and the zone meet without a gap at every scale, wherever the zone falls
// between two logical units: over a white desktop, no pixel along its edges is left black.
#test
{
    for scale in [1_f32, 1.25, 1.5, 2]
    {
        var host: Gui.Testing.HeadlessHost
        let main = testSetupSurfaceMain(ref host, dpiScale: scale)
        defer
        {
            host.shutdown()
            g_Main = null
        }

        let width   = cast(s32, 1024 * scale)
        let height  = cast(s32, 640 * scale)
        var desktop = Image.create(width, height, .BGRA8)
        desktop.fill(Argb.White)
        g_DesktopTexture = host.app.renderer.addImage(desktop)
        defer host.app.renderer.removeTexture(ref g_DesktopTexture)
        g_DesktopX, g_DesktopY = 0
        g_ScreenWidth          = width
        g_ScreenHeight         = height
        beginAreaSelection()
        main.captureOptions.drawCross = false

        with let overlay = Wnd.create!{CaptureRectWnd}(ref host.surfaceWnd, {0, 0, 1024, 640})
        {
            .main = main
        }

        overlay.applyLayout()
        for offset in 4
        {
            g_StartGrabX = 300 + offset
            g_StartGrabY = 200 + offset
            g_EndGrabX   = 701 + 2 * offset
            g_EndGrabY   = 451 + 2 * offset
            let image = host.render(overlay)
            Swag.require(image.width == width and image.height == height)
            for x in width
            {
                let color = image.pixelColor(x, 320)
                Swag.require(Math.max(color.r, color.g, color.b) >= 150)
            }

            // To the right of the size chip, which stands on the left end of the zone.
            for y in height
            {
                let color = image.pixelColor(680, y)
                Swag.require(Math.max(color.r, color.g, color.b) >= 150)
            }
        }

        beginAreaSelection()
    }
}
