#global private

using Core, Gui, Pixel

// Details align file information and show local dates and media durations in both languages.
#[Swag.TestTag("golden")]
#test
{
    for language in [ReferenceLanguage, "fr"]
    {
        var host: Testing.HeadlessHost
        host.setup(ViewerWindow.MinWidth, 680)
        defer host.shutdown()
        shipFrame(ref host)
        registerAppStrings(ref host.app.resources)
        host.theme.setLight()
        host.notify(.ThemeChanged)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.onlineMovies = false
        window.onlineMusic  = false
        let explorer = Explorer.create(window.documentPanel, window)
        window.explorer       = explorer
        window.explorerActive = true
        expect host.app.setLanguage(language)
        host.notify(.LanguageChanged)

        // These displayed levels describe the fixture, independently of native drive syntax.
        explorer.address.breadcrumb.clear()
        explorer.address.breadcrumb.addItem("Z:/", tag: "Z:/")
        explorer.address.breadcrumb.addItem("Films", hasArrow: false, tag: "Z:/Films")
        explorer.address.setText("Z:/Films")
        explorer.address.refreshPath()
        explorer.title.setText("Films")
        explorer.entries.add({name: "A Film.mkv", path: "A Film.mkv", size: 2_400_000_000,
                              duration: 7020, when: {2026, 10, 12, 14, 26, 0, 0}, attempted: true})
        explorer.entries.add({name: "A Song.flac", path: "A Song.flac", size: 42_000_000,
                              duration: 237, when: {2025, 3, 5, 9, 8, 0, 0}, attempted: true})
        explorer.entries.add({name: "notes.txt", path: "notes.txt", size: 12_000, attempted: true})
        explorer.setMode(.Details)
        explorer.fill()
        explorer.selected = 0
        explorer.list.setFocusedIndex(0, ensureVisible: false)
        explorer.list.selectLine(0)
        explorer.show()
        window.updateSearchAvailability()
        window.applyLayout()

        Swag.require(explorer.list.header.items.count == 5)
        Swag.require(explorer.list.header.itemAt(4).name.text == appStrings().explore_Duration)
        let fillLine = unwrap explorer.list.onFillVirtualLine
        var first:  ListLine
        var second: ListLine
        var third:  ListLine
        fillLine(explorer.list, ref first, 0)
        fillLine(explorer.list, ref second, 1)
        fillLine(explorer.list, ref third, 2)
        for column in 0_u32 until 5
        {
            Swag.require(explorer.list.header.itemAt(column).horzAlign == .Left)
            Swag.require(first.itemAt(column).horzAlign == .Left)
        }

        Swag.require(first.itemAt(3).name.text == (language == "fr" ? "12/10/2026  14:26" : "10/12/2026  14:26"))
        Swag.require(second.itemAt(3).name.text == (language == "fr" ? "05/03/2025  09:08" : "03/05/2025  09:08"))
        Swag.require(third.itemAt(3).name.text.isEmpty())
        Swag.require(first.itemAt(4).name.text == "1:57:00")
        Swag.require(second.itemAt(4).name.text == "3:57")
        let image = host.render(window)
        let name  = language == "fr" ? "explorer.details.paper.fr" : "explorer.details.paper"
        Pixel.Testing.assertImageGolden(ref image, name)
    }
}
