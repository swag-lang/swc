#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

// Returns the ARGB value of the pixel at `x`, `y` of `image`, counted from the top.
//
// Image rows are stored bottom-up; `pixelColor` answers in top-down coordinates, the space every
// window rectangle in these tests is written in.
func pixelAt(image: *const Image, x, y: s32)->u32 => image.pixelColor(x, y).argb

// Renders a view-background child at logical (16, 8, 32, 24) on a 96 x 64 host scaled by `dpiScale`.
func renderViewChild(dpiScale: f32)->Image
{
    var host: Testing.HeadlessHost
    host.setup(96, 64, dpiScale)

    let child = Wnd.create!{Wnd}(ref host.root, {16, 8, 32, 24})
    child.backgroundStyle = .View
    return host.render()
}

// The plain application grounds are available as window background styles, so a composed
// surface can separate content and chrome without hardcoding palette colors.
#test
{
    var host: Testing.HeadlessHost
    host.setup(180, 20)

    let application = Wnd.create!{Wnd}(ref host.root, {0, 0, 20, 20})
    let view        = Wnd.create!{Wnd}(ref host.root, {20, 0, 20, 20})
    let window      = Wnd.create!{Wnd}(ref host.root, {40, 0, 20, 20})
    let infoBar     = Wnd.create!{Wnd}(ref host.root, {60, 0, 20, 20})
    let commandBar  = Wnd.create!{Wnd}(ref host.root, {80, 0, 20, 20})
    let toolBar     = Wnd.create!{Wnd}(ref host.root, {100, 0, 20, 20})
    let panel       = Wnd.create!{Wnd}(ref host.root, {120, 0, 20, 20})
    let panelHost   = Wnd.create!{Wnd}(ref host.root, {140, 0, 20, 20})
    let viewPanel   = Wnd.create!{Wnd}(ref host.root, {160, 0, 20, 20})
    application.backgroundStyle = .Application
    view.backgroundStyle        = .View
    window.backgroundStyle      = .Window
    infoBar.backgroundStyle     = .InformationBar
    commandBar.backgroundStyle  = .CommandBar
    toolBar.backgroundStyle     = .ToolBar
    panel.backgroundStyle       = .Panel
    panelHost.backgroundStyle   = .ToolBar
    viewPanel.backgroundStyle   = .Panel

    // The charter grounds the window, the view and the bands alike, so the host of the integrated
    // panel is given a ground of its own for the panel corner to show against.
    panelHost.style.addStyleSheetColors("toolBar_Bk $raised")
    viewPanel.style.addStyleSheetColors("wnd_Bk $view_Bk")

    let integratedPanel = Wnd.create!{Wnd}(panelHost, {0, 0, 20, 20})
    integratedPanel.backgroundStyle = .Panel

    let image = host.render()
    Swag.require(pixelAt(ref image, 10, 10) == host.theme.colors.ground.argb)
    Swag.require(pixelAt(ref image, 30, 10) == host.theme.colors.view_Bk.argb)
    Swag.require(pixelAt(ref image, 50, 10) == host.theme.colors.wnd_Bk.argb)
    Swag.require(pixelAt(ref image, 70, 10) == host.theme.colors.informationBar_Bk.argb)
    Swag.require(pixelAt(ref image, 90, 10) == host.theme.colors.commandBar_Bk.argb)
    Swag.require(pixelAt(ref image, 110, 10) == host.theme.colors.toolBar_Bk.argb)
    Swag.require(pixelAt(ref image, 130, 10) == host.theme.colors.wnd_Bk.argb)
    Swag.require(pixelAt(ref image, 140, 0) == host.theme.colors.raised.argb)
    var antialiasedCorner: bool
    for y in 0 until 7
    {
        for x in 140 until 147
        {
            let pixel = pixelAt(ref image, x, y)
            if pixel != host.theme.colors.raised.argb and pixel != host.theme.colors.wnd_Bk.argb
            {
                antialiasedCorner = true
            }
        }
    }

    Swag.require(antialiasedCorner)
    Swag.require(pixelAt(ref image, 150, 10) == host.theme.colors.wnd_Bk.argb)
    Swag.require(pixelAt(ref image, 170, 10) == host.theme.colors.view_Bk.argb)
}

// A device scale of 2 renders the same logical tree into a doubled physical target:
// logical geometry lands on scaled device pixels while the window tree stays logical.
#test
{
    var host: Testing.HeadlessHost
    host.setup(96, 64, dpiScale: 2)

    Swag.require(host.surface.dpiScale == 2)
    Swag.require(host.surface.size().x == 96 and host.surface.size().y == 64)

    let background = host.render()
    Swag.require(background.width == 192 and background.height == 128)

    // A view-background child at logical (16, 8, 32, 24) must cover the physical
    // rectangle (32, 16, 64, 48).
    let child = Wnd.create!{Wnd}(ref host.root, {16, 8, 32, 24})
    child.backgroundStyle = .View
    let framed = host.render()

    let inside  = pixelAt(ref framed, 48, 28)
    let outside = pixelAt(ref framed, 24, 28)
    Swag.require(inside != outside)

    // The edges sit on the device grid: just outside the left edge (x = 32) still
    // shows the parent background, just inside shows the child, and likewise around
    // the right edge (x = 96).
    Swag.require(pixelAt(ref framed, 30, 28) == outside)
    Swag.require(pixelAt(ref framed, 34, 28) == inside)
    Swag.require(pixelAt(ref framed, 94, 28) == inside)
    Swag.require(pixelAt(ref framed, 98, 28) == outside)
}

// The identical logical tree rendered at scale 1 and scale 2 must agree: the scaled
// image is the same picture with doubled geometry, not a different layout.
#test
{
    let image1 = renderViewChild(1)
    let image2 = renderViewChild(2)

    // Compare well inside each region, away from antialiased edges.
    Swag.require(pixelAt(ref image1, 24, 20) == pixelAt(ref image2, 48, 40))
    Swag.require(pixelAt(ref image1, 8, 8) == pixelAt(ref image2, 16, 16))
    Swag.require(pixelAt(ref image1, 90, 60) == pixelAt(ref image2, 180, 120))
}
