#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// Reading grounds, chrome and outline stay coherent across document and application appearances.
func assertMarkdownSilence(light: bool, appearance: u32, golden: string)
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {themeIndex: appearance}
    let fileName = goldenTempFile("scope-silence.md")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllText(fileName, "# Reading quietly\n\nA document keeps **emphasis**, `inline code` and [links](https://example.org) in the same reading line.\n\n## A second section\n\nThe outline stays beside the work.\n")

    var host: HeadlessHost
    host.setup(1280, 560)
    shipFrame(ref host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))
    if light
    {
        host.theme.setLight()
    }

    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    if appearance != 0
    {
        window.applyTheme(cast(u32, AppearanceTheme.Document))
    }

    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let zoom = assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])
    Swag.require(not zoom.outline!.load.started)
    host.surface.setTitle("Reading quietly.md")
    window.applyLayout()
    host.settleAnimations(window)

    let view = assume cast(*Markdown.View, window.currentView)
    Swag.require(window.paneBar.isVisible() and window.documentHost.padding.y == window.stripInset())
    Swag.require(view.padding.y == 0)
    Swag.require(window.readingLine.isLocallyVisible() and not window.viewerBar.isLocallyVisible())
    var image  = host.render(ref host.surfaceWnd)
    let ground = view.themeColors().view_Bk
    Swag.require(image.pixelColor(10, 10) == ground)
    Swag.require(image.pixelColor(10, 100) == ground)
    assertScopeImageGolden(ref image, golden)

    let viewport = host.surface.position
    window.setFullScreen(true)
    host.surface.showNormalAt(viewport)
    window.applyLayout()
    Swag.require(view.padding.y == 0 and window.stripInset() == 0)
    window.setFullScreen(false)
    Swag.require(window.documentHost.padding.y == window.stripInset() and view.padding.y == 0)
    Swag.require(host.surface.position == viewport)
    if appearance != 0
    {
        Swag.require(host.surfaceWnd.themeColors().wnd_Bk == ground)
        zoom.outline.toggle.setChecked(true)
        zoom.outline.toggle.sigCheckedChanged.call(zoom.outline.toggle)
        completeViewerBackgroundLoad(ref host, ref zoom.outline.load)
        Swag.require(zoom.outline.loaded and zoom.outline.headings.count == 2)
        window.applyLayout()
        host.settleAnimations(window)
        let colors = view.themeColors()
        Swag.require(zoom.outline.list.themeColors().listItem_Text == colors.label_Text)
        Swag.require(zoom.outline.filterBox.themeColors().edit_Text == colors.label_Text)
        Swag.require(zoom.outline.filterBox.themeColors().edit_FocusBk == colors.edit_Bk)
        host.surface.setTitle("Reading quietly.md")
        var outlineImage  = host.render(ref host.surfaceWnd)
        let outlineGolden = Format.toString("%.outline", golden)
        assertScopeImageGolden(ref outlineImage, outlineGolden.toString())
    }
}

func assertMarkdownPlanAppearance(light: bool, readerTheme: u32, title, source, golden: string)
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {themeIndex: readerTheme}

    let fileName = goldenTempFile("scope-plan-appearance.md")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllText(fileName, source)

    var host: HeadlessHost
    host.setup(1280, 720)
    shipFrame(ref host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))
    if light
    {
        host.theme.setLight()
    }

    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.applyTheme(cast(u32, light ? AppearanceTheme.Light : AppearanceTheme.Dark))
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)

    let view    = assume cast(*Markdown.View, window.currentView)
    let zoom    = assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])
    let outline = unwrap zoom.outline
    outline.toggle.setChecked(true)
    outline.toggle.sigCheckedChanged.call(outline.toggle)
    completeViewerBackgroundLoad(ref host, ref outline.load)
    window.applyLayout()
    host.settleAnimations(window)

    let appColors = window.themeColors()
    Swag.require(view.themeColors().view_Bk != appColors.view_Bk)
    let colors = view.themeColors()
    Swag.require(outline.themeColors().view_Bk == colors.view_Bk)
    Swag.require(outline.list.themeColors().listItem_Text == colors.label_Text)
    Swag.require(outline.filterBox.themeColors().edit_Text == colors.label_Text)
    let rows = outline.list.themeColors()
    Swag.require(rows.listItem_SelectedText.contrastRatio(rows.listItem_SelectedBk) >= 4.5)
    host.surface.setTitle(title)

    var image = host.renderSettled(window)
    let body  = window.documentPanel.position
    let seam  = window.documentHost.position.x
    for offset in [-5, -3, -1, 0, 1]
    {
        Swag.require(image.pixelColor(cast(s32, seam) + offset, cast(s32, body.vertCenter())) == colors.view_Bk)
    }

    assertScopeImageGolden(ref image, golden)
}

#[Swag.TestTag("golden")]
#test { assertMarkdownSilence(false, 0, "viewer.markdown.silence.encre") }

#[Swag.TestTag("golden")]
#test { assertMarkdownSilence(true, 0, "viewer.markdown.silence.paper") }

#[Swag.TestTag("golden")]
#test { assertMarkdownSilence(false, 5, "viewer.markdown.silence.whitey") }

#[Swag.TestTag("golden")]
#test
{
    assertMarkdownPlanAppearance(false,
                                 1,
                                 "GitHub.md",
                                 "# The northern route\n\nThe reader keeps a light page in a dark workspace.\n\n## Departure\n\nA calm outline beside the text.\n\n## Arrival\n\nThe outline follows the reading appearance.\n",
                                 "viewer.markdown.plan.github.encre")
}

#[Swag.TestTag("golden")]
#test
{
    assertMarkdownPlanAppearance(true,
                                 3,
                                 "Night.md",
                                 "# Carnet des saisons\n\nLa page garde son apparence sombre.\n\n## Automne\n\nLes notes restent lisibles.\n\n### Première marche\n\nLe sommaire accompagne la lecture.\n",
                                 "viewer.markdown.plan.night.paper")
}
