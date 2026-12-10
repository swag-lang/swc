#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// Fixed CSS pages keep their aspect ratio and leave letterbox space around portrait content.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 280)
    host.theme.setLight()
    host.app.notifyThemeChanged()
    host.notify(.ThemeChanged)

    var source: String = "<html><head><style>body{margin:0;background:#f4e5c7;color:#27384a}"
    source += "h1{margin:20px;font-size:26px}p{margin:20px;width:210px}</style></head>"
    source += "<body><h1>Fixed page</h1>"
    source += "<p>The authored portrait page stays at its own ratio when the viewer gets wider.</p></body></html>"
    let view = HtmlView.createText(ref host.root, source)
    view.resize(420, 280)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.setFixedViewport(240, 360))

    var image = host.renderSettled(view)
    Pixel.Testing.assertImageGolden(ref image, "htmlview.fixedviewport")
}
