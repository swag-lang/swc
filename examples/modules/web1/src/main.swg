// A minimal web page viewer: type an address, press Enter. It runs no script and fills no form.
using Core, Gui, Net

var app:      Application
var g_Jar:    Http.CookieJar
var g_Client: Http.Client
var g_Loader: PageLoader

#main
{
    // The small caption reserves its strip, so the address field is not under the title bar.
    let flags = SurfaceFlags.SmallCaption |
                .MinimizeButton |
                .MaximizeButton |
                .CloseButton |
                .Border |
                .Resizable
    let surface = try app.createSurface(50, 50, 1000, 700, flags)
    surface.setTitle("Web1 Page Viewer")

    let root    = surface.view()
    let address = EditBox.create(root, "", {0, 0, 0, 30})
    address.dockStyle = .Top
    let page = HtmlView.createText(root, "<p>Type an address, then press Enter.</p>")
    page.dockStyle = .Center
    root.applyLayout()

    g_Client.cookies = ref g_Jar
    try g_Loader.open(page, ref g_Client)
    defer g_Loader.queue.close()
    address.sigSubmitted += func(wnd) { g_Loader.load((assume cast(*EditBox, wnd)).text()) }

    let args = Env.arguments()
    if args.count > 1
    {
        address.setText(args[1])
        g_Loader.load(args[1])
    }

    if Env.isSmokeRun()
    {
        app.maxRunFrame = 50
    }

    surface.show()
    app.run()
}
