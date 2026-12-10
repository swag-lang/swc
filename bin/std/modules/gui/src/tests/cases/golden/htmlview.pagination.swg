#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// Paginated flow presents one line-aligned source interval in the viewport at a time.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(420, 280)
    host.theme.setLight()
    host.app.notifyThemeChanged()
    host.notify(.ThemeChanged)

    var source: String = "<html><head><style>body { margin: 0; padding: 12px; background: #ffffff; color: #17212b; font-size: 15px } h1 { margin: 0 0 12px; color: #315d85 } p { margin: 0 0 10px }</style></head><body>"
    source += "<h1>Paginated reading</h1>"
    for index in 16
    {
        source += Format.toString("<p>Page sample %. A paragraph stays together at line boundaries as the reader moves horizontally.</p>", index + 1)
    }

    source += "</body></html>"
    let view = HtmlView.createText(ref host.root, source.toString())
    view.resize(420, 280)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.setHorizontalPagination(true) == .Ready)
    Swag.require(view.pageCount() > 2 and view.showPage(1))

    var image = host.renderSettled(view)
    Pixel.Testing.assertImageGolden(ref image, "htmlview.pagination")
}
