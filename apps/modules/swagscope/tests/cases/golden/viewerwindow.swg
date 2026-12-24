#global private

using Core, Pixel, Gui, Viewers

struct RetiringTestView
{
    using wnd: Wnd
    retired:   bool
}

func lensEntryOnFirstPage(window: *ViewerWindow, title: string)->bool
{
    let metrics    = window.lens.themeMetrics()
    let bounds     = window.lens.clientRect()
    let inset      = metrics.floating_Inset
    let top        = Math.max(Math.round(bounds.height * metrics.lens_TopRatio), window.stripInset() + inset)
    let fixed      = metrics.lens_InputHeight + metrics.lens_FooterHeight + 2 * metrics.separator_HairlineSize
    let room       = Math.max(Math.min(bounds.height * metrics.lens_MaxHeightRatio, bounds.height - inset - top), fixed)
    let listHeight = room - fixed
    for row in window.lens.rows where row.entry < row.section.entries.count
    {
        let entry = ref row.section.entries[row.entry]
        if entry.title == title
        {
            return row.top + row.height <= listHeight
        }
    }

    return false
}

func completeLensExplorer(host: *Testing.HeadlessHost, explorer: *Explorer)
{
    for 16
    {
        if not explorer.load.started
        {
            return
        }

        explorer.load.task.wait()
        host.pump()
    }

    Swag.require(false, "exploration did not settle")
}

// A golden can look plausibly rounded at fit-to-window scale while a square child has actually
// repainted its corner. Pin the document panel's own antialiased transition as well as its image.
func assertViewerPanelCorner(image: *const Image, panel: *Wnd)
{
    let rect    = panel.surfaceRect()
    let radius  = cast(s32, panel.themeRects().panel_Bk.radius)
    let outside = panel.parent!.themeColors().toolBar_Bk.argb
    let inside  = panel.themeColors().view_Bk.argb
    let left    = cast(s32, rect.x)
    let top     = cast(s32, rect.y)

    // A theme that grounds the panel and the bar around it alike leaves no corner to see.
    if outside == inside
    {
        return
    }

    Swag.require(image.pixelColor(left, top).argb == outside)
    Swag.require(image.pixelColor(left + radius, top + radius).argb == inside)

    var antialiasedCorner: bool
    for y in 0 until radius
    {
        for x in 0 until radius
        {
            let pixel = image.pixelColor(left + x, top + y).argb
            if pixel != outside and pixel != inside
            {
                antialiasedCorner = true
            }
        }
    }

    Swag.require(antialiasedCorner)
}

// The application About box presents supported content as one compact capability line instead of
// a scrolling extension inventory.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 700)
    shipFrame(ref host)

    let appIcon = expect Image.decode(".png", AppIcon)
    host.app.setAppIcon(appIcon)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    let dialog = window.createAboutDialog({year: 2026, month: 9, day: 1}, version: "1.2.3")
    dialog.applyLayout()

    let surface = unwrap dialog.surface
    var image   = host.renderSurface(surface)
    Pixel.Testing.assertImageGolden(ref image, "about")
    surface.destroy()
}

// The framework owns one centered, themed presentation for every viewer decoder reason: a critical
// dot before what happened, the reason in faint mono, and the ways on — the other viewers of the
// file and its own application — so a failure is never a dead end.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 420)
    host.theme.setDark()
    host.notify(.ThemeChanged)

    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(640, 420)
    window.currentFile = "broken.png"
    for key in ["image", "hex", "binary"]
    {
        for ref plugin, index in window.index.plugins where plugin.key == key
        {
            window.choices.add(ViewerPluginChoice{pluginIndex: cast(u32, index), key: key})
        }
    }

    window.instances.resize(window.choices.count)
    window.home.hide()
    let view = ViewerErrorView.create(window.documentPanel, "cannot open a graphics device: the shader is not precompiled and no compiler is available")
    view.dockStyle = .Center
    view.offer(window, 0)
    window.applyLayout()
    host.settleAnimations(window, 4)

    Swag.require(view.summaryLabel.text() == appStrings().ui_ViewerError)
    Swag.require(view.reasonLabel.text() == "cannot open a graphics device: the shader is not precompiled and no compiler is available")
    Swag.require(view.actions.isLocallyVisible() and view.actions.children.count == 3)
    let first = assume cast(*PushButton, view.actions.children[0])
    Swag.require(Format.toString(appStrings().ui_ViewAsChoice, window.index.plugins[window.choices[1].pluginIndex].displayName()) == first.text())
    Swag.require(Math.abs(view.summaryLabel.surfaceRect().center().x - view.surfaceRect().center().x) <= 1)
    Swag.require(Math.abs(view.actions.surfaceRect().center().x - view.surfaceRect().center().x) <= 1)
    Testing.assertContentFits(view)

    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "error")

    // A longer diagnostic wraps at the label width, even in a wide viewport.
    view.resize(1050, 340)
    view.setReason("Cannot render the scene: the bindless table DescriptorKind.Texture is full (16 entries, 0 free). The textures could not be uploaded to the graphics device.")
    let reason = view.reasonLabel
    Swag.require(reason.position.height >= reason.itf.measureContent({reason.position.width, 0}).y)
    Swag.require(reason.position.bottom() < view.actions.position.y)

    // A small pane keeps the full text and all the actions reachable by scrolling.
    view.resize(300, 120)
    Swag.require(reason.position.width < 300)
    Swag.require(reason.position.height >= reason.itf.measureContent({reason.position.width, 0}).y)
    Swag.require(view.scroll.scrollSize.y > view.scroll.clientRect().height)
    view.scroll.setScrollPos(0, view.scroll.scrollSize.y)
    Swag.require(view.actions.position.bottom() <= view.scroll.scrollPosition().y + view.scroll.view.clientRect().height)
    for child in view.actions.children
    {
        Swag.require(child.position.right() <= view.actions.position.width)
    }
}

// Progressive content keeps streaming without covering useful output. A viewer asks for the
// shared wait presentation separately when it has nothing useful to show yet.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    shipFrame(ref host)

    let fileName = goldenTempFile("scope-loading.html")
    defer discardIsolatedScopeFixture(fileName)
    expect File.writeAllText(fileName, "<p>ready</p>")

    var index = createViewerPluginRegistry()

    with let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    {
        .currentFile = fileName
        .choices.add(ViewerPluginChoice{pluginIndex: 0, key: "html"})
        .choices.add(ViewerPluginChoice{pluginIndex: 1, key: "code"})
        .instances.resize(2)
        .systemPlaces.clear()
        .home.refresh()
        .home.hide()
    }

    let loading = Wnd.create!{RetiringTestView}(window.documentPanel)
    window.instances[0].view      = loading
    window.instances[0].details   = "streamed"
    window.instances[0].isLoading = func()->bool
    {
        return true
    }

    window.instances[0].retire = func|loading|()->bool
    {
        loading.retired = true
        return true
    }

    window.currentView       = loading
    window.activeChoiceIndex = 0
    loading.setPosition({17, 83, 611, 391})

    reportViewerLoadingChanged(loading)
    Swag.require(not window.loadingOverlay.isLocallyVisible() and window.loadingTimer != null)

    // The mark waits before it appears: a wait that has just begun shows nothing, and the one
    // that has lasted the delay shows the mark, faded in over the preserved document.
    window.instances[0].needsLoadingOverlay = func()->bool
    {
        return true
    }

    window.instances[0].readLoadingProgress = func|loading|()->Viewer.LoadingProgress
    {
        if loading.retired
        {
            return {}
        }

        return {phase: .PreparingShaders}
    }

    reportViewerLoadingChanged(loading)
    Swag.require(not window.loadingOverlay.isLocallyVisible() and
                 window.loadingWantedSince != 0 and
                 window.loadingTimer != null)
    expireViewerLoadingDelay(window)
    Swag.require(window.loadingOverlay.isLocallyVisible() and window.loadingShownSince != 0)
    host.app.animator.finishAll()
    Swag.require(window.loadingOverlay.position == loading.position)
    Swag.require(window.loadingOverlay.backgroundStyle == .Transparent)
    Swag.require(window.loadingOverlay.wndFlags.has(.Disabled))
    Swag.require(window.documentPanel.children.back() == window.loadingOverlay)
    Swag.require(window.loadingOverlay.card.parent == window.loadingOverlay and
                 window.loadingOverlay.spinner.position.width == ViewerLoadingOverlay.SpinnerSize and
                 window.loadingOverlay.spinner.position.height == ViewerLoadingOverlay.SpinnerSize)
    Swag.require(window.loadingOverlay.card.isLocallyVisible())
    Swag.require(window.loadingOverlay.spinner.parent == window.loadingOverlay.card and
                 window.loadingOverlay.label.parent == window.loadingOverlay.card and
                 window.loadingOverlay.detail.parent == window.loadingOverlay.card)
    Swag.require(window.loadingOverlay.label.position.width > 0 and window.loadingOverlay.label.position.height > 0)
    let overlay = window.loadingOverlay
    Swag.require(overlay.label.text() == "Loading")
    Swag.require(overlay.detail.text() == "Compiling shaders and creating pipelines", overlay.detail.text())
    let title   = overlay.label.position
    let detail  = overlay.detail.position
    let metrics = overlay.themeMetrics()
    let centerY = (title.y + detail.bottom()) * 0.5
    Swag.require(title.x == detail.x and detail.y - title.bottom() == metrics.infoSheet_LineGap)
    Swag.require(title.y >= metrics.toast_Padding and overlay.card.clientRect().bottom() - detail.bottom() >= metrics.toast_Padding)
    Swag.require(overlay.card.clientRect().right() - detail.right() >= metrics.toast_Padding)
    Swag.require(Math.abs(overlay.spinner.position.vertCenter() - centerY) <= 0.5)
    Swag.require(overlay.detail.font().regular!.height < overlay.label.font().regular!.height)
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "loading")

    // A newly selected progressive viewer loads behind the preceding document. The activity
    // mark belongs over that preserved document until the replacement can publish its first frame.
    let outgoing = Wnd.create!{Wnd}(window)
    outgoing.setPosition({23, 71, 577, 363})
    window.outgoingView = outgoing
    window.currentView  = outgoing
    reportViewerLoadingChanged(loading)
    Swag.require(window.loadingOverlay.isLocallyVisible() and window.loadingOverlay.position == outgoing.position)
    window.outgoingView = null
    window.currentView  = loading
    outgoing.destroy()

    // A wait that ends right after the mark appeared does not take it away in the same frame:
    // the mark lingers for its minimum time, watched by the poll timer, then goes.
    // Start this short-wait scenario after the snapshot: rendering has no wall-clock bound.
    window.loadingShownSince = Time.monotonicMicroseconds()
    window.instances[0].needsLoadingOverlay = null
    reportViewerLoadingChanged(loading)
    Swag.require(window.loadingOverlay.isLocallyVisible() and
                 window.loadingWantedSince == 0 and
                 window.loadingTimer != null)
    expireViewerLoadingLinger(window)
    Swag.require(not window.loadingOverlay.isLocallyVisible() and window.loadingTimer != null)
    Swag.require(window.activateChoice(1))
    Swag.require(loading.retired and loading.isPendingDestroy)
    Swag.require(window.instances[0].view == null)
    Swag.require(window.currentView != null and window.currentView != loading)
    Swag.require(window.instances[1].view == window.currentView)
    Swag.require(not window.loadingOverlay.isLocallyVisible() and window.loadingTimer == null)
}

// Pins the shipped empty surface of a first launch: the mark, the invitation to drop a file or a
// folder, the two direct actions, the system's places to explore, centred together, and the faint
// hint teaching the door, with no history yet and no format-specific controls.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))

    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.resize(960, 680)
    let datas = scopeTestFixtureDirectory()
    window.systemPlaces.clear()
    window.systemPlaces.add(datas)
    window.systemPlaces.add(Path.directoryName(datas) orelse "")

    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)
    window.home.refresh()
    completeHomeFolders(ref host, window.home)
    window.applyLayout()

    let home = window.home
    Swag.require(home.rows.isEmpty() and home.places.count == 2 and not home.explored)
    Swag.require(home.openButton.isLocallyVisible() and home.exploreButton.isLocallyVisible())

    // The mark and its actions stand in the middle of the reading column, the places beside them.
    let place   = home.layout()
    let actions = home.exploreButton.position.right() - home.openButton.position.x
    Swag.require(Math.abs(home.openButton.position.x + actions * 0.5 - place.mark.horzCenter()) <= 1)
    Swag.require(Math.abs(place.mark.horzCenter() - place.column.horzCenter()) <= 1)
    Swag.require(home.placeRect(0).x + ViewerHome.PlaceInset == place.places.x and place.places.x > place.column.right())
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "surface")
}

// Pins the open-document composition in Encre: the document and its faint readings, nothing above
// it but the strip, and the find bar floating at its top while a query runs.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)

    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)

    var index = createViewerPluginRegistry()

    with let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    {
        .resize(960, 680)
        .openFile(viewerFixturePath())
    }

    completeQueuedViewerFile(ref host, window)
    completeViewerStatistics(ref host, window)
    isolateScopeFileSequence(window)
    window.applyLayout()
    host.settleAnimations(window, 4)

    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.OpenDefault).hidden)
    Swag.require(window.readingLine.isLocallyVisible() and not window.home.isLocallyVisible())
    Swag.require(window.currentView!.parent == window.documentPanel)
    Swag.require(window.currentCommands == null and not window.viewerBar.isLocallyVisible())
    Swag.require(window.searchBox.isEnabled() and not window.searchBar.isLocallyVisible())
    var image = host.render(window)
    assertViewerPanelCorner(ref image, window.documentPanel)
    Pixel.Testing.assertImageGolden(ref image, "viewer.dark")

    window.showSearch()
    window.searchBox.setText("verification marker")
    completeViewerSearch(ref host, window)
    discard host.render(window)
    host.fireTimers()
    var search = host.render(window)
    Pixel.Testing.assertImageGolden(ref search, "search.dark")
    window.searchBox.setText("")
    window.hideSearch()
}

// Opening the lens on a Markdown document keeps its basic actions and outline in the first viewport.
#[Swag.TestTag("golden")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {}

    let fileName = goldenTempFile("scope-lens-markdown.md")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllBytes(fileName, "# Guide\n\n## Getting started\n")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)
    host.theme.setDark()
    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.lens.open()
    host.finishAnimations()

    var fileSection: maybe *Lens.Section
    var viewSection: maybe *Lens.Section
    for section in window.lens.results.sections
    {
        if section
        {
            if section.label == appStrings().lens_File
            {
                fileSection = section
            }
            else if section.label == appStrings().lens_View
            {
                viewSection = section
            }
        }
    }

    let file    = unwrap fileSection
    let view    = unwrap viewSection
    let outline = window.currentSidePanelButton!.toolTip
    Swag.require(window.lens.query() == "")
    Swag.require(file.entries.count == 4)
    Swag.require(file.entries[0].title == appStrings().cmd_Open)
    Swag.require(file.entries[1].title == appStrings().cmd_Explore)
    Swag.require(file.entries[2].title == Gui.strings().print_Command)
    Swag.require(file.entries[3].title == appStrings().ui_CloseFile)
    Swag.require(view.entries[0].title == outline)
    Swag.require(lensEntryOnFirstPage(window, appStrings().cmd_Open))
    Swag.require(lensEntryOnFirstPage(window, appStrings().cmd_Explore))
    Swag.require(lensEntryOnFirstPage(window, Gui.strings().print_Command))
    Swag.require(lensEntryOnFirstPage(window, appStrings().ui_CloseFile))
    Swag.require(lensEntryOnFirstPage(window, outline))
    Swag.require(window.lens.results.sections[0]!.label == appStrings().lens_File)
    Swag.require(window.lens.results.sections[1]!.label == appStrings().lens_View)
    Swag.require(window.lens.chosenEntry()!.title == appStrings().cmd_Open)

    window.resize(800, 600)
    window.applyLayout()
    Swag.require(lensEntryOnFirstPage(window, appStrings().cmd_Open))
    Swag.require(lensEntryOnFirstPage(window, appStrings().cmd_Explore))
    Swag.require(lensEntryOnFirstPage(window, Gui.strings().print_Command))
    Swag.require(lensEntryOnFirstPage(window, appStrings().ui_CloseFile))
    Swag.require(lensEntryOnFirstPage(window, outline))
    window.resize(960, 680)
    window.applyLayout()

    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "viewer.lens.markdown.encre")
}

// Entering folder exploration puts its common actions in the lens without a command query.
#[Swag.TestTag("golden")]
#test
{
    // Rounded lens edges include the blurred explorer underneath: give it a stable corpus.
    let root = Testing.tempFilePath("scope-lens-explorer-", "")
    let fixtureFolder = Path.combine(root, "Library")
    expect Directory.create(fixtureFolder, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    let fileName = Path.combine(fixtureFolder, "Guide.md")
    discard expect File.writeAllBytes(fileName, "# Guide\n")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.exploreFolder()
    let explorer = unwrap window.explorer
    completeLensExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 1)
    var selected = Swag.U64.Max
    for ref entry, index in explorer.entries where entry.name == Path.fileName(fileName)
    {
        selected = index
    }

    Swag.require(selected != Swag.U64.Max)
    explorer.selected = selected
    window.lens.open()
    host.finishAnimations()

    var folderSection: maybe *Lens.Section
    var fileSection:   maybe *Lens.Section
    for section in window.lens.results.sections where section and section.label == appStrings().lens_Folder
    {
        folderSection = section
    }

    for section in window.lens.results.sections where section and section.label == appStrings().lens_File
    {
        fileSection = section
    }

    let folder = unwrap folderSection
    let file   = unwrap fileSection
    Swag.require(window.lens.query() == "")
    Swag.require(lensHasEntry(window, appStrings().explore_Up))
    Swag.require(lensHasEntry(window, appStrings().explore_Refresh))
    Swag.require(lensHasEntry(window, appStrings().cmd_EditLocation))
    Swag.require(lensHasEntry(window, appStrings().cmd_OpenChosen))
    Swag.require(lensEntryOnFirstPage(window, appStrings().explore_Up))
    Swag.require(lensEntryOnFirstPage(window, appStrings().explore_Refresh))
    Swag.require(lensEntryOnFirstPage(window, appStrings().cmd_EditLocation))
    Swag.require(lensEntryOnFirstPage(window, appStrings().cmd_OpenChosen))
    Swag.require(window.lens.results.sections[0]!.label == appStrings().lens_Folder)
    Swag.require(file.entries.count == 2 and file.entries[0].title == appStrings().cmd_Open)
    Swag.require(file.entries[1].title == appStrings().ui_CloseFile)
    Swag.require(folder.entries.count >= 4)

    var image = host.render(window)
    image.crop(window.lens.body())
    Pixel.Testing.assertImageGolden(ref image, "viewer.lens.explorer.paper")
}

// The console opens the help page of a command of the viewer: its arguments in columns, the values
// of the one being typed under it, in French on Papier.
#[Swag.TestTag("golden")]
#test
{
    let previous = MarkdownText.g_ViewerSettings
    defer MarkdownText.g_ViewerSettings = previous
    MarkdownText.g_ViewerSettings = {}

    let fileName = goldenTempFile("scope-lens-console.md")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllBytes(fileName, "# Guide\n\n## Getting started\n")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    registerAppStrings(ref host.app.resources)
    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    window.lens.open(">scope.markdown.configure zoom: 120 width: ")
    Swag.require(window.lens.chosenEntry()!.title == "Narrow")
    host.finishAnimations()

    var image = host.render(window)
    image.crop(window.lens.body())
    Pixel.Testing.assertImageGolden(ref image, "viewer.lens.console.paper")
}

// Part of its name finds the command that goes back, with no place to go back to yet, and brings
// no row the letters are only scattered in.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("scope-lens-back.md")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllBytes(fileName, "# Guide\n\n## Getting started\n")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    shipFrame(ref host)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.lens.open(">bac")
    host.finishAnimations()

    var image = host.render(window)
    image.crop(window.lens.body())
    Pixel.Testing.assertImageGolden(ref image, "viewer.lens.console.back.ink")
}
