#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// A manuscript can interleave HTML spreads and Markdown figures, with local SVG resources.
func assertMarkdownImages(themeIndex: u32, dpiScale: f32, golden: string)
{
    var host: Testing.HeadlessHost
    host.setup(960, 680, dpiScale)

    let fileName = scopeTestFixturePath("md/markdown-images.md")
    var result   = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, fileName)
    Swag.require(result.view != null and result.failureReason.isEmpty())
    let view = assume cast(*Markdown.View, result.view)
    MarkdownText.applyViewerStyle(view, themeIndex, 1)
    view.resize(960, 680)
    view.applyLayout()
    completeLoading(ref host, "the whole document to load", func|view|()->bool => view.hasUnloadedSource())

    Swag.require(not view.hasUnloadedSource())
    Swag.require(view.findText("Before after."))
    Swag.require(view.findText("FIG. 5 — The center."))
    Swag.require(not view.findText("*FIG.") and not view.findText("**The center"))
    Swag.require(not view.findText("Opening spread") and not view.findText("</div>"))
    view.clearSearchHighlight()
    Swag.require(view.revealHeading(0))
    Testing.assertContentFits(view)
    var image = host.renderSettled(view)
    assertScopeImageGolden(ref image, golden)
}

// Whitey's bold-italic face can lack arrows even though the family itself is installed.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 200)
    let view = Markdown.View.createText(ref host.root, "> ***530 → 780 → 470 → 580 → 600 → 500 → 420 → 560 → 650 → 520***")
    view.resize(960, 200)
    MarkdownText.applyViewerStyle(view, 5, 1)
    view.applyLayout()
    Testing.assertContentFits(view)
    var image = host.render(view)
    assertScopeImageGolden(ref image, "viewer.markdown.whitey.arrows")
}

// Full-screen reading reaches every edge; transient controls never resize the document.
#[Swag.TestTag("golden")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {themeIndex: 1}
    var host: Testing.HeadlessHost
    host.setup(1280, 720, 1.5)
    shipFrame(ref host)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())

    // Complete first-show initialization before measuring the windowed layout.
    host.surface.show()
    window.applyTheme(cast(u32, AppearanceTheme.Dark))
    let fileName = scopeTestFixturePath("md/markdown-images.md")
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let padding  = window.documentHost.padding
    let viewport = host.surface.position
    Swag.require(padding.y > 0 and padding.y == window.stripInset())
    window.setFullScreen(true)

    // Keep the virtual monitor fixed; the desktop monitor belongs to the machine running the test.
    host.surface.showNormalAt(viewport)
    window.applyLayout()
    completeLoading(ref host, "the document to load", func|window|()->bool => (assume cast(*Markdown.View, window.currentView)).isLoading())

    Swag.require(window.documentHost.padding == Math.Vector4{})
    Swag.require(window.documentPanel.backgroundStyle == .View)
    Swag.require(window.currentView!.surfaceRect().width == window.clientRect().width)
    let bounds = window.currentView.surfaceRect()
    window.notePointer({10, 1})
    Swag.require(window.currentView.surfaceRect() == bounds)
    window.notePointer({10, 719})
    Swag.require(window.currentView.surfaceRect() == bounds)
    window.concealViewerBar()
    var image = host.renderSettled(window)
    Swag.require(image.width == cast(u32, viewport.width) and image.height == cast(u32, viewport.height))
    Swag.require(image.pixelColor(0, 0).argb == 0xFFFFFFFF)
    assertScopeImageGolden(ref image, "viewer.markdown.fullscreen")
    window.setFullScreen(false)
    Swag.require(window.documentHost.padding == padding and window.documentPanel.backgroundStyle == .View)
    Swag.require(window.appearanceButton.appearanceTheme == .Dark)
}

// Zoom gestures share the menu's bounded scale and the next document keeps the preference.
#[Swag.TestTag("golden")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {}
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    var result = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, markdownFixturePath())
    let view   = assume cast(*Markdown.View, result.view)
    let zoom   = assume cast(*MarkdownText.ZoomButton, result.info!.children[0])
    view.resize(960, 680)
    view.applyLayout()
    completeLoading(ref host, "the document to load", func|view|()->bool => view.isLoading())

    host.focus(view)
    host.keyPress(.OemPlus, .Control)
    Swag.require(zoom.zoomPercent == 125 and view.documentStyle.bodyFontSize == 20)
    host.keyPress(.Subtract, .Control)
    Swag.require(zoom.zoomPercent == 100)
    host.mouseWheel({480, 300}, 120, .Control)
    Swag.require(zoom.zoomPercent == 125)
    host.mouseWheel({480, 300}, -120, .Control)
    Swag.require(zoom.zoomPercent == 100)
    zoom.applyZoom(0)
    host.keyPress(.OemMinus, .Control)
    Swag.require(zoom.zoomPercent == 50)
    zoom.applyZoom(400)
    host.keyPress(.Add, .Control)
    Swag.require(zoom.zoomPercent == 300)
    host.keyPress(.D0, .Control)
    Swag.require(zoom.zoomPercent == 100)
    zoom.applyZoom(150)
    Testing.assertContentFits(view)
    var image = host.render(view)
    assertScopeImageGolden(ref image, "viewer.markdown.zoom")
    var second     = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, markdownFixturePath())
    let secondZoom = assume cast(*MarkdownText.ZoomButton, second.info!.children[0])
    Swag.require(secondZoom.zoomPercent == 150)
    Swag.require(assume cast(*Markdown.View, second.view).documentStyle.bodyFontSize == 24)
}

// The information band reports the complete source, independently of progressive layout,
// and re-translates the totals without counting again.
#[Swag.TestTag("golden")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {}

    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let fileName = fileStepText(folder, "markdown-statistics.md", "Alpha beta\r\nthree\u00a0four\n")
    discard fileStepText(folder, "notes.md", "# Notes\n")

    var host: Testing.HeadlessHost
    host.setup(880, 560)
    shipFrame(ref host)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let button = assume cast(*MarkdownText.ZoomButton, window.currentInfo!.children[0])
    if button.statisticsLoad.isPending()
    {
        completeViewerBackgroundLoad(ref host, ref button.statisticsLoad)
    }

    Swag.require(window.readingLine.details.text() == "Markdown · 2 lines")
    Swag.require(Utf8.startsWith(window.readingLine.details.toolTip, "Markdown · UTF-8 · 2 lines · 4 words · 23 characters · "))
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.markdown.information")

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    window.applyLayout()
    Swag.require(window.readingLine.details.text() == "Markdown · 2 lignes")
    Swag.require(Utf8.startsWith(window.readingLine.details.toolTip, "Markdown · UTF-8 · 2 lignes · 4 mots · 23 caractères · "))
}

#[Swag.TestTag("golden")]
#test { assertMarkdownImages(1, 1, "viewer.markdown.images") }

#[Swag.TestTag("golden")]
#test { assertMarkdownImages(5, 1, "viewer.markdown.images.whitey") }

#[Swag.TestTag("golden")]
#test { assertMarkdownImages(1, 1.5, "viewer.markdown.images.hidpi") }

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)

    let source = expect File.readAllText(markdownFixturePath())
    let style  = MarkdownText.viewerStyle(0, 1)
    let view   = Markdown.View.createText(ref host.root, source, style)
    MarkdownText.applyViewerStyle(view, 0, 1)
    view.resize(960, 680)
    view.applyLayout()

    Swag.require(not view.isLoading())
    Swag.require(view.loadedDocumentHeight() > style.topInset)
    Swag.require(view.documentStyle.maxContentWidth == style.maxContentWidth)
    Testing.assertContentFits(view)
    var image = host.renderSettled(view)
    assertScopeImageGolden(ref image, "viewer.markdown.document")
    Swag.require(view.findText("Notes provide useful context"))
    Swag.require(view.findText("Alignment"))
    Swag.require(view.findText("fibonacci"))
    Swag.require(view.findText("begin{bmatrix}"))
    Swag.require(view.findText("Footnotes remain readable"))
}

// Whitey keeps soft-wrapped list items together, hangs wrapped lines beneath their wording, and
// draws list and task markers without depending on optional font glyphs.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 900)

    let source = expect File.readAllText(markdownWhiteyFixturePath())
    let view   = Markdown.View.createText(ref host.root, source)
    view.resize(960, 900)
    MarkdownText.applyViewerStyle(view, 5, 1)
    view.applyLayout()
    Testing.assertContentFits(view)
    var image = host.render(view)
    assertScopeImageGolden(ref image, "viewer.markdown.whitey")
}

// Whitey's justified fluid measure keeps an ordinary blank visible after styled text and between
// unstyled words at a fractional device scale.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(1160, 260, dpiScale: 1.5)

    let source = "L'unité que cet étalon porte a été prise au pays lui-même. Le mètre est le **dix-millionième** d'un **quart de méridien**, l'arc du pôle à l'équateur. On l'a mesuré sur le terrain du nord au sud, de Dunkerque à Barcelone **par Paris**, le long de cette ligne que le premier chant avait chiffrée sous *Devin* et que la flèche de Roncevaux avait ensuite abandonnée comme axe. Le bec du coq ouvrait un quart dès le premier matin, sans qu'on pût savoir lequel, et la géodésie, la science qui mesure la Terre, n'en connaît qu'un. Congédié comme direction, le méridien de Paris revient comme étalon. Il ne tient plus la carte, il tient l'unité avec quoi on la mesure."
    let view   = Markdown.View.createText(ref host.root, source)
    view.resize(1160, 260)
    MarkdownText.applyViewerStyle(view, 5, 3)
    view.applyLayout()
    var image = host.render(view)
    assertScopeImageGolden(ref image, "viewer.markdown.whitey.justified")
}

// The reading width is visible on the first page even in a short French window.
#[Swag.TestTag("golden")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {widthIndex: 1}
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 720, height: 420, light: true)
    defer host.shutdown()
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    workspace.openScene([markdownFixturePath()], .Single)
    openViews(ref host, workspace)
    let window = workspace.activeDocument()
    let view   = assume cast(*Markdown.View, window.currentView)
    let button = assume cast(*IconButton, window.instances[window.activeChoiceIndex].actions!.children[0])
    completeLoading(ref host, "the document to load", func|view|()->bool => view.isLoading())
    assertScopeAnchoredMenu(ref host, window, button, "viewer.markdown.options.paper.fr")
}
