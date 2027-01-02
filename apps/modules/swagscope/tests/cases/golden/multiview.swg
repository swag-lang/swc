#global private

using Core, Gui, Pixel, Audio, Swagscope.Viewers

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"))
    openViews(ref host, workspace)
    isolateScopeFileSequence(workspace.activeDocument())
    host.paint(ref host.surfaceWnd)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    host.paint(ref host.surfaceWnd)
    workspace.cycleSwitcher(false)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.switcher.encre")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()

    let files = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")]
    workspace.openScene(files, .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    comparison.operation.task.wait()
    host.pump()
    Swag.require(workspace.comparisonVisible())
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.text.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
    openViews(ref host, workspace)
    let files = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")]
    workspace.openScene(files, .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    comparison.operation.task.wait()
    host.pump()
    workspace.selectView(1)
    host.keyPress(.F, .Control)
    let document = workspace.activeDocument()
    document.searchBox.setText("value")
    Swag.require(document.searchMatches.count > 0)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.tabs.find.encre")
}

// A new single tab shows the same recent files and places as the launch page.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let file = expect Path.absolute(scopeTestFixturePath("txt/sample.txt"))
    workspace.openDocument(file)
    openViews(ref host, workspace)
    let history = workspace.primary
    history.recentOpened[0] = HomeNow
    history.pinnedFolders.add(unwrap Path.directoryName(scopeTestFixtureDirectory()))

    workspace.newTab()
    let home = workspace.activeDocument().home
    home.now = HomeNow
    completeHomePreviews(ref host, home)
    Swag.require(workspace.scene()!.views.isEmpty() and not home.isVacant())
    Swag.require(home.rows.count == 1 and home.places.count == 1)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.tab.home.encre")
}

// A selected empty cell teaches its two local open commands and leaves the other readers in place.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 800, height: 540)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("png/sample.png"), scopeTestFixturePath("srt/sample.srt")], .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    var point = workspace.localToSurface(emptyCellPoint(workspace, 3))
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(workspace.vacancy and workspace.vacantCell == 3 and scene.views.count == 3)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.vacant.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 760, height: 480)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("png/sample.png")], .Grid2)
    openViews(ref host, workspace)
    let strip = host.surfaceWnd.captionContentRect()
    var point = host.surfaceWnd.localToSurface(strip.center())
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(workspace.focusOnGrid and not workspace.activeDocument().paneBar.choices.isEnabled())
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.unselected.encre")
}

func pictureComparisonGolden(mode: PictureComparisonMode, name: string, light: bool)
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: light)
    defer host.shutdown()

    let files = [scopeTestFixturePath("png/sample.png"), scopeTestFixturePath("jpg/progressive.jpg")]
    workspace.openScene(files, .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    comparison.setPictureMode(mode)
    comparison.pointer = {503, 288}
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, name)
}

#[Swag.TestTag("golden")]
#test { pictureComparisonGolden(.Curtain, "scene.curtain.paper", light: true) }

#[Swag.TestTag("golden")]
#test { pictureComparisonGolden(.SideBySide, "scene.pictures.encre", light: false) }

#[Swag.TestTag("golden")]
#test { pictureComparisonGolden(.OnionSkin, "scene.onionskin.encre", light: false) }

#[Swag.TestTag("golden")]
#test { pictureComparisonGolden(.Difference, "scene.difference.paper", light: true) }

#[Swag.TestTag("golden")]
#test { pictureComparisonGolden(.Flip, "scene.flip.encre", light: false) }

#[Swag.TestTag("golden")]
#test
{
    let moviePath = isolatedScopeFixture("mp4/glint-aac-mjpeg.mp4", asName: "sample.mp4")
    defer discardIsolatedScopeFixture(moviePath)
    let alternatePath = isolatedScopeFixture("mp4/ffmpeg-h264-baseline.mp4", asName: "viewer.h264.mp4")
    defer discardIsolatedScopeFixture(alternatePath)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    let files = [scopeTestFixturePath("avi/sample.avi"), moviePath,
                 alternatePath, scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4")]
    workspace.openScene(files, .Grid2)
    let scene = unwrap workspace.scene()
    scene.linked = false
    openViews(ref host, workspace)
    for ref view, index in scene.views
    {
        let film = assume cast(*Viewers.Film.Panel, view.document!.currentView)
        pinVideoFrame(film, 0)

        // Loading a view fires the timers of the others: a fast one would leave their floating commands there.
        if index + 1 < scene.views.count
        {
            view.document.concealViewerBar()
        }
    }

    scene.linked = true
    workspace.alignSceneHere()
    workspace.synchronizeMedia()
    workspace.updateMedia()
    let sheet = workspace.createMediaLinkSheet()
    var image:    Image
    var captured: bool
    host.app.sigFrame += func|host = ref host, sheet, image = ref image, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        deref captured = true
        deref image    = host.renderSettled(ref host.surfaceWnd)
        sheet.close()
    }

    sheet.doModal(ref workspace.mediaTransport.button, autoDestroy: true)
    host.app.sigFrame.clear()
    Swag.require(captured)
    assertScopeImageGolden(ref image, "scene.grid.encre")
}

#[Swag.TestTag("golden")]
#test
{
    let picturePath = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picturePath)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()
    let files = [picturePath, scopeTestFixturePath("wav/sample.wav"), scopeTestFixturePath("cpp/sample.cpp")]
    workspace.openScene(files, .Grid2)
    openViews(ref host, workspace)
    let scene   = unwrap workspace.scene()
    let picture = unwrap scene.views[0].document
    picture.revealViewerBar()
    Swag.require(picture.paneBar.isVisible())

    var image:    Image
    var captured: bool
    host.app.sigFrame += func|host = ref host, image = ref image, captured = ref captured|(_)
    {
        if deref captured or not host.capturedPopupMenu()
        {
            return
        }

        deref captured = true
        deref image    = host.renderSettled(ref host.surfaceWnd)
        Swag.require(host.dismissPopupMenu())
    }

    host.clickWnd(workspace.mediaTransport)
    host.app.sigFrame.clear()
    Swag.require(captured)
    assertScopeImageGolden(ref image, "scene.controls.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: ViewerWindow.MinWidth)
    defer host.shutdown()

    let files = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")]
    workspace.openScene(files, .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    isolateScopeFileSequence(unwrap scene.views[0].document)
    workspace.activeDocument().lens.open(">grid")
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.layouts.paper")
}

// Explorer's layout choices and the shared help column fit together in the lens.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth, height: 760, dpiScale: 1.25)
    defer host.shutdown()

    let document = workspace.primary
    let file     = scopeTestFixturePath("txt/comprehensive.txt")
    let folder   = unwrap Path.directoryName(file)
    document.openExplorer(folder)
    completeExplorerCapture(ref host, unwrap document.explorer)
    document.lens.open()

    var image  = host.renderSettled(ref host.surfaceWnd)
    let bounds = document.lens.body()
    let scale  = host.surface.dpiScale
    image.crop(Math.Rectangle{bounds.x * scale, bounds.y * scale, bounds.width * scale, bounds.height * scale})
    assertScopeImageGolden(ref image, "scene.explorer.lens.encre")
}

#[Swag.TestTag("golden")]
#test
{
    let picturePath = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picturePath)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let files = [scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt"),
                 picturePath, scopeTestFixturePath("srt/sample.srt")]
    workspace.openScene(files, .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    var point = workspace.localToSurface(workspace.viewRect(scene, 3).center())
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.dragFilesOver(point, [scopeTestFixturePath("md/comprehensive.md").toString()]) == .Copy)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.drop.encre")
}

#[Swag.TestTag("golden")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()

    let files = [scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"), scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4")]
    workspace.openScene(files, .SideBySide, compare: true)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    for ref view in scene.views
    {
        let film = unwrap ScenePlayer.from(view.document).film
        pinVideoFrame(film, 0)
        view.document?.revealViewerBar()
    }

    workspace.activeDocument().toggleInformation()
    Swag.require(workspace.comparisonSheet!.facts.count > 4)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.sheet.paper")
}

#[Swag.TestTag("golden")]
#test
{
    let moviePath = isolatedScopeFixture("mp4/glint-aac-mjpeg.mp4", asName: "sample.mp4")
    defer discardIsolatedScopeFixture(moviePath)
    let alternatePath = isolatedScopeFixture("mp4/ffmpeg-h264-baseline.mp4", asName: "viewer.h264.mp4")
    defer discardIsolatedScopeFixture(alternatePath)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let files = [scopeTestFixturePath("avi/sample.avi"), moviePath,
                 alternatePath, scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4")]
    workspace.openScene(files, .Grid2)
    let scene = unwrap workspace.scene()
    openViews(ref host, workspace)
    for ref view in scene.views
    {
        pinVideoFrame(unwrap ScenePlayer.from(view.document).film, 0)
    }

    workspace.playScene()
    Swag.require(workspace.anyMediaPlaying())

    // Loading a view fires the timers of the others, so a slow one alone decides whether their floating
    // commands are gone. Only the cell under the pointer shows them here.
    for ref view in scene.views
    {
        holdVideoClock(unwrap ScenePlayer.from(view.document).film)
        view.document?.concealViewerBar()
    }

    var pointer = workspace.localToSurface(workspace.viewRect(scene, 1).center())
    host.surface.surfaceToScreen(ref pointer)
    host.moveMouse(pointer)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.playing.encre")
}

#[Swag.TestTag("golden")]
#test
{
    let moviePath = isolatedScopeFixture("mp4/glint-aac-mjpeg.mp4", asName: "sample.mp4")
    defer discardIsolatedScopeFixture(moviePath)
    let picturePath = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picturePath)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()
    host.setReducedMotion(false)
    let files = [moviePath, picturePath]
    workspace.openScene(files, .Stacked)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    let film     = unwrap ScenePlayer.from(document).film
    pinVideoFrame(film, 0)
    document.revealViewerBar()
    host.finishAnimations()
    document.concealViewerBar()
    host.advanceAnimations(document.themeMetrics().motion_PanelSeconds * 0.4)
    Swag.require(not document.viewerBar.isVisible() and document.viewerBar.presentationOpacity > 0)
    let image = host.render(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.chrome.fading.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()

    let files = [scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("srt/sample.srt")]
    workspace.openScene(files, .Grid3)
    openViews(ref host, workspace)
    workspace.selectView(1)
    isolateScopeFileSequence(workspace.activeDocument())
    workspace.toggleMaximized()
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.maximized.paper")
}

#[Swag.TestTag("golden")]
#test
{
    let moviePath = isolatedScopeFixture("mp4/glint-aac-mjpeg.mp4", asName: "sample.mp4")
    defer discardIsolatedScopeFixture(moviePath)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth, height: 480)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("wav/pacman-beginning.wav"), scopeTestFixturePath("png/sample.png"),
                         scopeTestFixturePath("cpp/sample.cpp"), moviePath],
                        .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let audio = unwrap scene.views[0].document
    finishWaveform(unwrap ScenePlayer.from(audio).sound)
    isolateScopeFileSequence(audio)
    pinVideoFrame(unwrap ScenePlayer.from(scene.views[3].document).film, 0)
    audio.concealViewerBar()
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.mixed.compact.encre")
    audio.revealViewerBar()
    let controls = host.renderSettled(ref host.surfaceWnd)
    let sound    = unwrap ScenePlayer.from(audio).sound
    Swag.require(sound.waveform.surfaceRect().bottom() <= audio.viewerBar.surfaceRect().y + 1)
    Swag.require(sound.timeLabel.isLocallyVisible())
    Swag.require(sound.timeLabel.surfaceRect().right() <= sound.timeline.surfaceRect().x)
    Swag.require(sound.timeline.position.width >= 80)
    assertScopeImageGolden(ref controls, "scene.sound.controls.encre")
}

#[Swag.TestTag("golden")]
#test
{
    let picturePath = isolatedScopeFixture("png/sample.png")
    defer discardIsolatedScopeFixture(picturePath)
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: ViewerWindow.MinWidth, height: 480)
    defer host.shutdown()
    let root   = Testing.tempFilePath("scope-folder-pane-", "")
    let folder = Path.combine(root, "Notes")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), picturePath], .SideBySide)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    document.openExplorer(folder)
    let explorer = unwrap document.explorer
    completeExplorerCapture(ref host, explorer)
    explorer.entries.add({name: "Brief.txt", attempted: true})
    explorer.entries.add({name: "Draft.md", attempted: true})
    showBoard(ref host, document, "Projects", "Notes")
    explorer.listing.path = "/Projects/Notes"
    explorer.updateBreadcrumb()
    explorer.columns.set(.Modified, false)     // The dates change with each run.
    explorer.setMode(.Details)
    workspace.scene()!.split = 0.22
    workspace.layoutScene()
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.folder.narrow.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 760, height: 520)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    workspace.newTab(.Grid2)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.tabs.empty.grid.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 980, height: 500, dpiScale: 1.25)
    defer host.shutdown()
    let root   = Testing.tempFilePath("scope-pane-focus-", "")
    let folder = Path.combine(root, "Design")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(folder, "Notes.txt"), "Design notes")
    workspace.openScene([folder, scopeTestFixturePath("exe/console.exe")], .SideBySide, manual: true)
    openViews(ref host, workspace)
    let explorer = unwrap workspace.activeDocument().explorer
    completeExplorerCapture(ref host, explorer)
    explorer.listing.path = "/Projects/Design"
    explorer.updateBreadcrumb()
    explorer.columns.set(.Modified, false)     // The dates change with each run.
    explorer.setMode(.Details)

    workspace.selectView(1)
    let view = assume cast(*Viewers.Binary.Panel, workspace.activeDocument().currentView)
    view.showPage(false)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.tabs.pane.focus.encre")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 1180, height: 520)
    defer host.shutdown()
    let files = [scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("srt/sample.srt")]
    workspace.openScene(files, .SideBySide)
    openViews(ref host, workspace)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.columns.paper")
}

// Three columns hold their grid with two readers, and the selected third cell offers its open commands.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1180, height: 520)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("srt/sample.srt")], .SideBySide)
    openViews(ref host, workspace)
    workspace.setLayout(.Columns3)
    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .Columns3 and scene.dimensions() == {3, 1})
    var point = workspace.localToSurface(emptyCellPoint(workspace, 2))
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(workspace.vacancy and workspace.vacantCell == 2 and scene.views.count == 2)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.columns3.vacant.encre")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 960, height: 520)
    defer host.shutdown()
    let first  = scopeTestFixturePath("txt/comprehensive.txt")
    let second = scopeTestFixturePath("cpp/sample.cpp")
    let third  = scopeTestFixturePath("txt/sample.txt")
    workspace.openScene([first, second], .SideBySide, remember: false)
    openViews(ref host, workspace)
    workspace.openScene([first, second, third], .Columns3, remember: false)
    openViews(ref host, workspace)
    workspace.openScene([first, second], .Stacked, remember: false)
    openViews(ref host, workspace)
    workspace.openScene([first, second, third], .Grid2, remember: false)
    openViews(ref host, workspace)
    workspace.newTab(.Auto)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "scene.tabs.layouts.paper")
}

// An edge takes a new pane once the pointer rests on it, and until then the pane takes the file
// whole. The lower edge is available on a single pane only.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 460, height: 440)
    registerAppStrings(ref host.app.resources)
    defer host.shutdown()
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp")], .Single)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let area  = workspace.dropRect(scene, 0)
    let file  = scopeTestFixturePath("md/comprehensive.md")
    for zone in [PaneDropZone.Left, .Centre, .Below, .Right]
    {
        var point = area.center()
        switch zone
        {
        case .Left:  point.x = area.x + Explorer.PageMargin
        case .Right: point.x = area.right() - Explorer.PageMargin
        case .Below: point.y = area.bottom() - Explorer.PageMargin
        default:     break
        }

        point = workspace.localToSurface(point)
        host.surface.surfaceToScreen(ref point)
        Swag.require(host.dragFilesOver(point, [file.toString()]) == .Copy)
        let zones = unwrap workspace.dropZones
        Swag.require(zones.hot == .Centre and zones.target == area and zones.isLocallyVisible())
        host.fireTimer(workspace.dropEdge.timer)
        Swag.require(zones.hot == zone)
        Swag.require(area.contains(zones.target) and (zone == .Centre or zones.target != area))
    }

    let image = host.renderSettled(ref host.surfaceWnd)
    host.cancelDrag()
    Swag.require(not (unwrap workspace.dropZones).isLocallyVisible())
    assertScopeImageGolden(ref image, "scene.drop.side.paper.fr")
}
