#global private

using Swag, Core, Pixel

// File names keep their leading column, even when both the name and the path need shortening.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let lens  = lensSetup(ref host)
    let glyph = host.theme.icon(.FileVideo)
    lens.addSource(.File, func|glyph|(results)
    {
        let section        = results.addSection("Indexed Files", 487)
        with let shortPath = section.addEntry("Weekend.mp4")
        {
            .glyph      = glyph
            .detail     = "C:/Videos"
            .monoDetail = true
            .pathDetail = true
        }

        with let longPath = section.addEntry("Feature-length recording from the mountain observatory.mp4")
        {
            .glyph      = glyph
            .detail     = "C:/Media/Archive/Production/Source Footage/Observatory/Night Sky/Camera Originals"
            .monoDetail = true
            .pathDetail = true
        }

        with let exportPath = section.addEntry("Trailer.mp4")
        {
            .glyph      = glyph
            .detail     = "D:/Premiere/Exports"
            .monoDetail = true
            .pathDetail = true
        }
    })
    lens.open("/.mp4")
    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.filepaths.ink")
}

// At a fractional scale a title is measured as it is drawn: it shows whole when its column can hold
// it, and ends with an ellipsis, never a cut letter, when it cannot.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 480, dpiScale: 1.25)
    host.theme.setLight()
    host.notify(.ThemeChanged)

    let lens = Lens.View.create(ref host.root)
    lens.addSource(.None, func(results)
    {
        let section = results.addSection("Folder")
        for title in ["Refresh", "Analyze Space", "Analyze the Space Used by Every Folder of This Volume"]
        {
            with let entry = section.addEntry(title)
            {
                .answered = true
                .about    = "Read again."
            }
        }
    })
    lens.open("a")
    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.titles.scaled.paper")
}

// French source links remain legible beside a checkable result in a narrow lens.
#[Swag.TestTag("golden")]
#test
{
    let light = false
    var host: Testing.HeadlessHost
    host.setup(480, 560)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    if light
    {
        host.theme.setLight()
        host.notify(.ThemeChanged)
    }

    expect host.app.setLanguage("fr")
    let lens = lensSetup(ref host)
    lens.addSource(.File, func(_) {})
    lens.open("center")
    Swag.require(lens.chosenEntry()!.checked)
    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, light ? "lens.narrow.fr.paper" : "lens.narrow.fr.ink")
    host.click(lensFooterActionPosition(lens))
    Swag.require(lens.results.prefix == .Action and lens.results.query == "center")
}

// The lens over a document, with lines, a command family and the keys at its foot, in Papier.
#[Swag.TestTag("golden")]
#test
{
    let light = true
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    if light
    {
        host.theme.setLight()
        host.notify(.ThemeChanged)
    }

    with let document = Label.create(ref host.root, "impl ViewerActionBar\n{\n    func create(parent: *Wnd)->*ViewerActionBar\n    {\n        with let result = Wnd.create!{ViewerActionBar}(parent)\n    }\n}", {120, 60, 600, 400})
    {
        .style.setFont(host.theme.createDefaultFontFamilyFs(14))
        .setTextAlignment(.Left, .Top)
    }

    let lens = lensSetup(ref host)
    lens.open("center")
    host.keyPress(.Down)

    var image = host.render()
    Pixel.Testing.assertImageGolden(ref image, light ? "lens.paper" : "lens.ink")
}

// The lens with a row of segments, the keys on a segment beside the one in force, in Encre and
// in Papier.
#[Swag.TestTag("golden")]
#test
{
    let light  = false
    var chosen = Swag.U64.Max
    var host: Testing.HeadlessHost
    host.setup(800, 680)
    if light
    {
        host.theme.setLight()
        host.notify(.ThemeChanged)
    }

    with let document = Label.create(ref host.root, "impl ViewerActionBar\n{\n    func create(parent: *Wnd)->*ViewerActionBar\n    {\n        with let result = Wnd.create!{ViewerActionBar}(parent)\n    }\n}", {120, 60, 600, 400})
    {
        .style.setFont(host.theme.createDefaultFontFamilyFs(14))
        .setTextAlignment(.Left, .Top)
    }

    let lens = lensSetup(ref host)
    lens.addSource(.None, func|chosen = ref chosen|(results) { addViewAsSection(results, chosen) })
    lens.open("center")
    for _ in 3
    {
        host.keyPress(.Down)
    }

    host.keyPress(.Left)

    var image = host.render()
    Pixel.Testing.assertImageGolden(ref image, light ? "lens.inline.paper" : "lens.inline.ink")
}

// The foot teaches Ctrl Enter on a setting, in Encre.
#[Swag.TestTag("golden")]
#test
{
    let light = true
    var host: Testing.HeadlessHost
    host.setup(800, 480)
    if light
    {
        host.theme.setLight()
        host.notify(.ThemeChanged)
    }

    let lens = lensSetup(ref host)
    lens.open(">")
    for _ in 2
    {
        host.keyPress(.Down)
    }

    var image = host.render()
    Pixel.Testing.assertImageGolden(ref image, light ? "lens.stay.paper" : "lens.stay.ink")
}

// Overflow has visible pointer controls; the last page is reachable and filtering resets it.
#[Swag.TestTag("golden")]
#test
{
    let light = false
    var host: Testing.HeadlessHost
    host.setup(480, 560, 1.25)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    if light
    {
        host.theme.setLight()
        host.notify(.ThemeChanged)
    }

    let lens = lensSetup(ref host)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    lens.addSource(.Action, func(results)
    {
        if results.query.count != 0
        {
            return
        }

        let section = results.addSection("Results")
        for index in 20
        {
            section.addEntry(Format.toString("Result %", index + 1))
        }
    })
    lens.open(">")
    Swag.require(lens.input.name.text == strings().lens_Placeholder)
    Swag.require(lens.nextPage.isVisible() and lens.nextPage.isEnabled())
    Swag.require(lens.previousPage.isVisible() and not lens.previousPage.isEnabled())
    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, light ? "lens.overflow.paper" : "lens.overflow.ink")
    for _ in 10
    {
        if not lens.nextPage.isEnabled()
        {
            break
        }

        host.clickWnd(lens.nextPage)
    }

    Swag.require(lens.scroll > 0 and lens.previousPage.isEnabled() and not lens.nextPage.isEnabled())

    // At its end, the list still opens on a whole row: its top is the start of one.
    var whole = false
    for row in lens.rows where Math.abs(row.top - lens.themeMetrics().lens_RowInset - lens.scroll) < 0.5
    {
        whole = true
    }

    Swag.require(whole)
    Swag.require(host.app.keyboardFocusWnd == ref lens.input.wnd)
    host.clickWnd(lens.previousPage)
    Swag.require(lens.nextPage.isEnabled())
    host.root.resize(800, 2400)
    lens.itf.onLayout()
    Swag.require(lens.scroll == 0 and not lens.nextPage.isVisible())
    host.root.resize(480, 560)
    lens.itf.onLayout()
    lens.setQuery(">save")
    Swag.require(lens.scroll == 0 and not lens.nextPage.isVisible())

    // Removing the prefix returns to the general search with the same words.
    host.keyPress(.Home)
    host.keyPress(.Delete)
    Swag.require(lens.query() == "save" and lens.results.prefix == .None)
}

// A command line, in Encre: the command typed after `>`, its argument help wrapped under the
// label, and the examples of the window as lines of their own.
#[Swag.TestTag("golden")]
#test
{
    var received: Array!{String}
    var host:     Testing.HeadlessHost
    host.setup(800, 480)
    lensConsoleHost(ref host, ref received)

    let lens = Lens.View.create(ref host.root)
    lens.addCommand("File", "test.open")
    lensConsoleExamples(lens, ref host.root)
    lens.open(">test.open \"/tmp/my file.txt\"")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.commandline.ink")
}

// The commands of a module target, found by a search under the label of their target, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var zoom: s32
    var host: Testing.HeadlessHost
    host.setup(800, 420)
    host.theme.setLight()
    host.notify(.ThemeChanged)

    let lens = Lens.View.create(ref host.root)
    lensCatalogSource(lens, ref zoom)
    lens.open(">view")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.modulecommands.paper")
}

// A search that finds one command opens its help page, which says why it cannot run now.
#[Swag.TestTag("golden")]
#test
{
    var zoom: s32
    var host: Testing.HeadlessHost
    host.setup(800, 360)

    let lens = Lens.View.create(ref host.root)
    lensCatalogSource(lens, ref zoom)
    lens.open(">reset")

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.console.unavailable.ink")
}

// The toast that answers a command of a module target run from the lens, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var zoom: s32
    var host: Testing.HeadlessHost
    host.setup(800, 300)
    host.theme.setLight()
    host.notify(.ThemeChanged)

    let lens = Lens.View.create(ref host.root)
    lensCatalogSource(lens, ref zoom)
    lens.open(">test.view.zoom zoom: 150")
    lens.runChosen()

    var image = host.renderSettled(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "lens.moduleresult.paper")
}
