#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// A light reading preset must leave the caption in the selected dark application theme.
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {themeIndex: 5}
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("md/comprehensive.md"), false)
    let view   = assume cast(*Markdown.View, window.currentView)
    let paper  = view.themeColors().view_Bk
    let ink    = ThemeColors.encrePalette().ground
    Swag.require(paper != ink)
    var frame = host.renderSettled(ref host.surfaceWnd)
    Swag.require(frame.pixelColor(60, 8) == ink)
    Swag.require(view.themeColors().view_Bk == paper)

    window.applyTheme(cast(u32, AppearanceTheme.Document))
    frame = host.renderSettled(ref host.surfaceWnd)
    Swag.require(frame.pixelColor(60, 8) == paper)

    window.applyTheme(cast(u32, AppearanceTheme.Dark))
    frame = host.renderSettled(ref host.surfaceWnd)
    Swag.require(frame.pixelColor(60, 8) == ink)
}

// A missing optional family must fall back without installing or loading an application asset.
#test
{
    let absent = MarkdownText.systemFaces(["Swag Scope unavailable font family 794501"])
    for face in absent
    {
        Swag.require(face == null)
    }

    let absentAgain = MarkdownText.systemFaces(["Swag Scope unavailable font family 794501"])
    Swag.require(absent == absentAgain)

    // A test run sees no installed family, so every appearance reads in the embedded faces
    // whatever the machine holds.
    Swag.require(FontFamily.enumerateSystemFonts().isEmpty())
    for face in MarkdownText.systemFaces(["Segoe UI", "Arial", "Times New Roman", "Consolas", "DejaVu Sans"])
    {
        Swag.require(face == null)
    }
}

// Markdown places its options on the line of readings, and floats no commands over the document.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(markdownFixturePath(), remember: false)
    completeQueuedViewerFile(ref host, window)

    let actions = unwrap window.currentActions
    Swag.require(actions.parent == window.readingLine and actions.isLocallyVisible())
    Swag.require(window.currentCommands == null)
    window.revealViewerBar()
    Swag.require(not window.viewerBar.isLocallyVisible())
    let options = assume cast(*IconButton, actions.children[0])
    Swag.require(options.arrowPosition == .None)
}

internal func markdownFixturePath()->String       => scopeTestFixturePath("md/comprehensive.md")
internal func markdownWhiteyFixturePath()->String => scopeTestFixturePath("md/whitey.md")

// Changing files keeps the old page until a manuscript's first streamed block can paint.
#test
{
    let path = Testing.tempFilePath("scope-markdown-first-page-", ".md")
    defer discard catch File.delete(path)
    var source = String.from("```text\n")
    for _ in 420
    {
        source += "A long opening block must finish loading before it replaces the previous page.\n"
    }

    source += "```\n\n# The next chapter\n"
    expect File.writeAllText(path, source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/sample.txt"), false)
    defer host.shutdown()
    let previous = window.currentView
    window.queueFile(path)
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.activeChoiceIndex < window.instances.count)
    let instance = ref window.instances[window.activeChoiceIndex]
    let markdown = assume cast(*Markdown.View, instance.view)
    Swag.require(markdown.readingOffset() == Swag.U64.Max)
    Swag.require(window.currentView == previous and window.outgoingView == previous)
    host.fireTimers()
    Swag.require(window.currentView == previous)
    completeQueuedViewerFile(ref host, window)
    Swag.require(markdown.readingOffset() != Swag.U64.Max)
    if window.loadingTimer
    {
        host.fireTimer(window.loadingTimer)
    }

    Swag.require(window.currentView == markdown and window.outgoingView == null and markdown.isVisible())
}

// Theme and line width are viewer preferences, not properties of one Markdown file.
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {themeIndex: 3, widthIndex: 2}

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    var first         = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, markdownFixturePath(), commandParent: ref host.root)
    let firstOptions  = assume cast(*IconButton, first.actions!.children[0])
    let firstZoom     = assume cast(*MarkdownText.ZoomButton, first.info!.children[0])
    let firstMarkdown = assume cast(*Markdown.View, first.view)
    assertViewerInfoButton(firstZoom)
    Swag.require(first.info.preferredSize.x == Viewer.ZoomSlotWidth)

    var options: OptionSheet.Page
    MarkdownText.describeOptions(ref options, firstMarkdown, firstZoom)
    Swag.require(options.rows[0].kind == .Heading and options.rows[3].label == MarkdownText.texts().ui_Wide and options.rows[3].checked)
    Swag.require(options.rows.back().value == "Night")

    host.activateOptionRowWhenShown(MarkdownText.texts().ui_Narrow)
    host.thenActivateOptionRow(MarkdownText.texts().ui_Theme)
    host.thenActivateOptionRow("Whitey")
    MarkdownText.showOptions(firstOptions, firstMarkdown, firstZoom)
    Swag.require(host.autoHandled and not firstMarkdown.hasFocus())
    Swag.require(MarkdownText.g_ViewerSettings.widthIndex == 0 and MarkdownText.g_ViewerSettings.themeIndex == 5)

    var second = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, markdownWhiteyFixturePath(), commandParent: ref host.root)
    var secondOptions: OptionSheet.Page
    MarkdownText.describeOptions(ref secondOptions, assume cast(*Markdown.View, second.view), assume cast(*MarkdownText.ZoomButton, second.info!.children[0]))
    Swag.require(secondOptions.rows[1].label == MarkdownText.texts().ui_Narrow and secondOptions.rows[1].checked)
    Swag.require(secondOptions.rows.back().value == "Whitey")

    let oldWidth = String.from(MarkdownText.texts().ui_Narrow)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    var translated: OptionSheet.Page
    MarkdownText.describeOptions(ref translated, firstMarkdown, firstZoom)
    Swag.require(translated.rows[1].label == MarkdownText.texts().ui_Narrow and translated.rows[1].label.text != oldWidth and translated.rows[1].checked)
    Swag.require(firstOptions.toolTip == "Options")
    Swag.require(firstZoom.toolTip == MarkdownText.texts().ui_ZoomMenu)
    Swag.require(MarkdownText.g_ViewerSettings.widthIndex == 0 and MarkdownText.g_ViewerSettings.themeIndex == 5)
    firstZoom.sendCommandEvent(MarkdownText.ConfigureReading, ["width: Fluid", "theme:", "GitHub", "zoom:", "120"])
    Swag.require(MarkdownText.g_ViewerSettings.widthIndex == 3 and
                 MarkdownText.g_ViewerSettings.themeIndex == 1 and
                 firstZoom.zoomPercent == 120)
    expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    Swag.require(oldWidth == MarkdownText.texts().ui_Narrow)
}

// File-open failures cross the viewer boundary instead of becoming viewer-specific content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let fileName = Gui.Testing.tempFilePath("scope-markdown-missing-", ".md")
    var result   = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view == null and result.commands == null)
    Swag.require(not result.failureReason.isEmpty())
}

#test
{
    let fileName = Gui.Testing.tempFilePath("scope-markdown-", ".md")
    defer discard catch File.delete(fileName)

    var source = expect File.readAllText(markdownFixturePath())
    for _ in 160
    {
        source += "A README paragraph remains available for progressive wheel navigation.\n\n"
    }

    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(960, 680)

    let infoBar = Wnd.create!{Wnd}(ref host.root, {0, 0, 0, 40})
    infoBar.dockStyle = .Bottom

    var result = openTestViewer(MarkdownText.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root, infoParent: infoBar)
    let wnd    = result.view
    Swag.require(wnd != null)
    Swag.require(result.actions != null)
    Swag.require(result.revealMatch != null and result.searchBounds != null and result.clearSearch != null)
    Swag.require(result.isLoading != null and result.isLoading())
    Swag.require(Utf8.contains(result.details, "Markdown"))
    let commands = result.actions
    commands.applyLayout()

    // Opening a document and using its options with the pointer leave the keyboard unassigned.
    let optionsButton = assume cast(*IconButton, commands.children[0])
    Swag.require(not assume cast(*Markdown.View, wnd).hasFocus())
    host.activateOptionRowWhenShown(MarkdownText.texts().ui_Medium)
    host.clickWnd(optionsButton)
    Swag.require(host.autoHandled)
    Swag.require(not assume cast(*Markdown.View, wnd).hasFocus())
    Swag.require(not optionsButton.hasFocus())

    // The application spinner follows scheduled work, not lazy source left on disk.
    completeLoading(ref host, "the markdown document to load", func|result = ref result|()->bool => result.isLoading!())

    Swag.require(not result.isLoading!())
    Swag.require(assume cast(*Markdown.View, wnd).hasUnloadedSource())
}

// Reveals a marker beyond the initial resident window of a multi-megabyte Markdown document while
// leaving the remaining source on disk.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-markdown-large-", ".md")
    defer discard catch File.delete(fileName)

    let fixture       = expect File.readAllText(markdownFixturePath())
    let query         = "distant markdown verification marker"
    let fixtureOffset = Utf8.indexOf(fixture, query)
    Swag.require(fixtureOffset != Swag.U64.Max)
    var source: String
    for _ in 32_000
    {
        source += "## Streamed section\n\nA paragraph remains outside the resident window.\n\n"
    }

    let offset = source.length + fixtureOffset
    source += fixture
    for _ in 8_000
    {
        source += "A trailing paragraph keeps the document large.\n\n"
    }

    Swag.require(source.length >= 2 * 1024 * 1024)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    with let view = Markdown.View.createFile(ref host.root, fileName)
    {
        .resize(960, 680)
        .applyLayout()
    }

    let revealed = view.revealFileOffset(offset, query)
    Swag.require(revealed)

    var found:  bool
    var bounds: Math.Rectangle
    Threading.waitUntil("the revealed match to be laid out", func|host = ref host, view, ref found, ref bounds|()->bool
    {
        host.fireTimers()
        found = view.searchMatchRect(ref bounds)
        return found or not view.hasUnloadedSource()
    })

    Swag.require(found and not bounds.isEmpty())
    Swag.require(view.hasUnloadedSource())
    Swag.require(view.loadedDocumentHeight() > view.documentStyle.topInset)
    let revealedBounds = bounds
    for _ in 64
    {
        host.fireTimers()
    }

    Swag.require(view.searchMatchRect(ref bounds))
    Swag.require(Math.abs(bounds.y - revealedBounds.y) < 1)
    view.clearSearchHighlight()
    Swag.require(not view.searchMatchRect(ref bounds))
}

// Exercises every shipped appearance headlessly, including page color, typography, reading
// measure, and Whitey's light, spaced, centered headings.
#test
{
    let source = expect File.readAllText(markdownFixturePath())
    let backgrounds: [6] u32 = [0xFF17181C, 0xFFFFFFFF, 0xFFF3F2EE, 0xFF363B40, 0xFFFFFFFF, 0xFFFEFEFE]
    var host:        Testing.HeadlessHost
    host.setup(960, 680)

    for themeIndex in backgrounds.count
    {
        let view = Markdown.View.createText(ref host.root, source)
        view.resize(960, 680)
        MarkdownText.applyViewerStyle(view, themeIndex, 1)
        view.applyLayout()
        view.computeStyle()
        Swag.require(view.themeColors().view_Bk.argb == backgrounds[themeIndex])
        Swag.require(view.documentStyle.lineHeight >= 1.5)
        if themeIndex == 5
        {
            Swag.require(view.documentStyle.headingAlignment == .Center)
            Swag.require(view.documentStyle.headingFontStyles[0] == .Regular)
            Swag.require(view.documentStyle.headingFontStyles[1] == .Regular)
            Swag.require(view.documentStyle.headingFontStyles[2] == .Italic)
        }

        Testing.assertContentFits(view)
        var image = host.render(view)
        Swag.require(image.isValid())
        view.destroy()
    }
}

// Fences use the existing tokenizer. The longer keyword and attribute strings pin off-ASCII
// byte offsets and a multiline token without requiring a second set of language rules.
#test
{
    let palette = Code.genericSyntaxColors()
    const Samples: [6] struct {language, source, token: string, style: Code.GenericLexer.Style} = [
        {"js",         "import MarkdownIt from 'markdown-it'", "import",       .Keyword},
        {"JavaScript", "const décor = 'été';",                 "'été'",        .String},
        {"css",        ".wrapper {\n  display: grid;\n}",      "display",      .Type},
        {"html",       "<div class=\"wrapper\">One</div>",     "\"wrapper\"",  .String},
        {"html",       "<div class=\"wrapper\">One</div>",     "<div class=",  .Keyword},
        {"js",         "/* α\ncontinued */ const value = 12",  "continued */", .Comment}]

    for sample in Samples
    {
        let spans = MarkdownText.highlightFence(sample.language, sample.source)
        let begin = Utf8.indexOf(sample.source, sample.token)
        var covered: bool
        for span in spans where span.start <= begin and span.end >= begin + sample.token.count
        {
            Swag.require(span.color == palette[cast(u64, sample.style)])
            covered = true
        }

        Swag.require(covered, sample.source)
    }

    Swag.require(MarkdownText.highlightFence("unknown", "const name = 'plain'").isEmpty())
}
