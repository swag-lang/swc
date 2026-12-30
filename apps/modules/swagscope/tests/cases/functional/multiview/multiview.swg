#global private

using Core, Gui, Pixel, Audio, Swagscope.Viewers

#test
{
    let files = viewerStartupFiles(["swagscope", "swag.test", "--grid", "one.swg", "two.txt"])
    Swag.require(files.count == 2)
    Swag.require(files[0] == "one.swg" and files[1] == "two.txt")

    var comparison: TextComparison
    comparison.compare("start\r\nold\r\nkeep\r\nend", "start\r\nnew\r\nextra\r\nkeep\r\nend", {})
    Swag.require(comparison.rows.count == 5)
    Swag.require(comparison.changes.count == 1 and comparison.changes[0] == 1)
    Swag.require(comparison.rows[2].left == Swag.U32.Max and comparison.rows[2].right == 2)
    Swag.require(comparison.rows[3].left == 2 and comparison.rows[3].right == 3)

    comparison.compare(" Alpha \r\n", "alpha\n", {ignoreWhitespace: true, ignoreCase: true, ignoreEndings: true})
    Swag.require(comparison.changes.isEmpty())
    comparison.compare("alpha\r\n", "alpha\n", {})
    Swag.require(comparison.changes.count == 1)
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let firstPath  = scopeTestFixturePath("txt/comprehensive.txt")
    let secondPath = scopeTestFixturePath("cpp/sample.cpp")
    workspace.openDocument(firstPath)
    openViews(ref host, workspace)
    let first = workspace.activeDocument()
    let text  = assume cast(*Viewers.PlainText.Panel, first.currentView)
    text.setZoom(145, remember: false)
    Swag.require(workspace.tabs.isLocallyVisible() and workspace.tabs.items.count == 1)

    workspace.openBeside(secondPath)
    openViews(ref host, workspace)
    let second = workspace.activeDocument()
    Swag.require(second != first)
    Swag.require(workspace.scene()!.views.count == 2)
    Swag.require(first.currentView == text and text.zoomPercent == 145)

    workspace.selectView(0)
    Swag.require(first.runCommand(SceneCommands.Layouts[0]))
    Swag.require(first.isLocallyVisible() and not second.isLocallyVisible())
    Swag.require(workspace.scene()!.layout == .SideBySide and workspace.scene()!.visibleLayout() == .Single)
    first.toggleInformation()
    Swag.require(first.informationDocked())
    host.keyPress(.Escape)
    Swag.require(first.informationOpen() and not workspace.scene()!.maximized)
    first.toggleInformation()
    Swag.require(second.isLocallyVisible() and workspace.scene()!.visibleLayout() == .SideBySide)
    Swag.require(workspace.moveView(.Right, swap: true))
    Swag.require(workspace.activeDocument() == first and workspace.scene()!.active == 1)

    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 2 and workspace.tabs.isLocallyVisible())
    Swag.require(workspace.scenes[0]!.views[1].document == null)

    // The tabs sit in the strip itself; the scenes keep the whole window under it.
    let strip = host.surfaceWnd.stripInset()
    Swag.require(workspace.tabs.surfaceRect().y >= 0 and workspace.tabs.surfaceRect().bottom() <= strip)
    Swag.require(host.surfaceWnd.titleHidden and workspace.sceneArea() == workspace.clientRect())
    workspace.selectScene(0)
    openViews(ref host, workspace)
    host.fireTimer(workspace.activeDocument().fileWatchTimer)
    Swag.require(workspace.tabs.surfaceRect().bottom() <= strip)
    Swag.require(workspace.activeDocument().surfaceRect().y < strip + workspace.themeMetrics().floating_Inset)
    let resumed = assume cast(*Viewers.PlainText.Panel, workspace.activeDocument().currentView)
    Swag.require(resumed.zoomPercent == 145)

    workspace.closeView()
    Swag.require(workspace.scene()!.views.count == 1)
    Swag.require(workspace.activeDocument().currentFile == (expect Path.absolute(secondPath)))
    workspace.closeView()
    Swag.require(workspace.scenes.count == 1 and workspace.tabs.items.count == 1)
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let paths = [scopeTestFixturePath("txt/comprehensive.txt"), scopeTestFixturePath("cpp/sample.cpp")]
    workspace.openScene(paths, .SideBySide, compare: true)
    openViews(ref host, workspace)
    Swag.require(workspace.comparisonVisible())
    let compare = unwrap workspace.comparison
    compare.operation.task.wait()
    host.pump()
    Swag.require(not compare.text.changes.isEmpty())
    compare.jump(0)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.Next))
    Swag.require(compare.selectedChange == 1 % compare.text.changes.count)
    workspace.activeDocument().toggleInformation()
    Swag.require(workspace.comparisonSheet!.panel.isLocallyVisible())
    Swag.require(workspace.comparisonSheet.facts.count > 2)
    let sheet = workspace.comparisonSheet
    let lane  = workspace.comparisonLane()
    let room  = workspace.clientRect()
    Swag.require(lane == ComparisonSheet.LaneWidth and workspace.sceneArea().width == room.width - lane)
    Swag.require(sheet.panel.position == Math.Rectangle{room.width - lane, workspace.stripInset(), lane, room.height - workspace.stripInset()})
    Swag.require(workspace.scene()!.views[1].document!.surfaceRect().right() <= sheet.panel.surfaceRect().x)
    host.surfaceWnd.resize(800, room.height)
    host.surfaceWnd.applyLayout()
    let inset = workspace.themeMetrics().floating_Inset
    Swag.require(workspace.comparisonLane() == 0 and sheet.panel.position.y == workspace.stripInset() + inset)
    Swag.require(sheet.panel.position.bottom() < workspace.clientRect().bottom() - inset)
    workspace.setLayout(.Grid3)
    Swag.require(not workspace.comparisonVisible() and workspace.documentCount() == 2)
    Swag.require(not sheet.panel.isLocallyVisible() and workspace.scene()!.layout == .Grid3)
}

#test
{
    var reference: Array!{f32}
    reference.resize(3000)
    for index in reference.count
    {
        let phase = cast(f64, index)
        reference[index] = cast(f32, Math.sin(phase * 0.0321) + Math.cos(phase * 0.0779) * Math.sin(phase * 0.012))
    }

    var recording: Array!{f32}
    recording.resize(173)
    recording.add(reference.toSlice())
    let result = estimateSoundOffset(reference.toSlice(), recording.toSlice(), 400)
    Swag.require(result.reliable and result.samples == 173)
}

#test
{
    let left  = scopeTestFixturePath("txt/comprehensive.txt")
    let right = scopeTestFixturePath("cpp/sample.cpp")
    var saved: String
    scope
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        let files = [left, right]
        workspace.openScene(files, .Stacked)
        openViews(ref host, workspace)
        workspace.setSceneLink(MediaCommands.Linked, true)
        workspace.setSceneLink(MediaCommands.Scroll, true)
        workspace.openDocument(scopeTestFixturePath("srt/sample.srt"))
        openViews(ref host, workspace)
        saved = saveViewerState(workspace.primary)
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    loadViewerState(workspace.primary, saved.toSlice())
    workspace.restoreScenes()
    openViews(ref host, workspace)
    Swag.require(workspace.scenes.count == 2 and workspace.active == 1)
    Swag.require(workspace.scenes[0]!.layout == .Stacked)
    Swag.require(workspace.scenes[0]!.linked and workspace.scenes[0]!.links.scroll)
    host.shortcut(.Tab, .Control)
    Swag.require(workspace.switcher != null)
    host.keyPress(.W, .Control)
    Swag.require(workspace.switcher != null and workspace.scenes.count == 2)
    var release = KeyEvent{kind: .Released, key: .Control}
    workspace.activeDocument().sendEvent(ref release)
    openViews(ref host, workspace)
    Swag.require(workspace.active == 0 and workspace.documentCount() == 2)
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let first  = expect Path.absolute(scopeTestFixturePath("txt/comprehensive.txt"))
    let second = expect Path.absolute(scopeTestFixturePath("cpp/sample.cpp"))
    workspace.openScene([first, second], .Stacked)
    openViews(ref host, workspace)
    let original = workspace.activeDocument()
    host.keyPress(.Down, .Alt)
    Swag.require(workspace.activeDocument().currentFile == second)
    host.keyPress(.Up, .Alt)
    Swag.require(workspace.activeDocument() == original)

    // The key empties the view, then closes it.
    host.keyPress(.W, .Control)
    Swag.require(workspace.documentCount() == 2 and workspace.isEmptyView(original))
    host.keyPress(.W, .Control)
    Swag.require(workspace.documentCount() == 1 and workspace.activeDocument().currentFile == second)
}

// A single scene keeps the standalone reader's document layout between the title and reading line.
#test
{
    let path = scopeTestFixturePath("cpp/sample.cpp")
    var expected: Image
    scope
    {
        var host: Testing.HeadlessHost
        let original = createFramedViewerWindow(ref host, true, 1080, 640)
        defer host.shutdown()
        original.openFile(path)
        completeQueuedViewerFile(ref host, original)
        host.surface.clearFocus()
        expected = host.renderSettled(ref host.surfaceWnd)
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()
    workspace.openDocument(path)
    openViews(ref host, workspace)
    host.surface.clearFocus()
    var actual = host.renderSettled(ref host.surfaceWnd)

    // The pane bar offers a second pane only where a scene can hold one, so the page is compared
    // below it.
    let top    = cast(s32, workspace.stripInset() + Explorer.HeaderHeight)
    let height = cast(s32, workspace.primary.readingLine.surfaceRect().y) - top
    expected.crop(0, top, expected.width, height)
    actual.crop(0, top, actual.width, height)
    Pixel.Testing.assertImagesNear(ref expected, ref actual, "scene.single")
}

#test
{
    var left, right: Viewers.Binary.Report
    left.beginGroup("Header")
    left.field(0, 4, "Revision", "1")
    left.field(4, 4, "Attributes", "Ready")
    left.endGroup()
    right.beginGroup("Header")
    right.field(0, 4, "Revision", "2")
    right.field(4, 4, "Extra", "Present")
    right.field(8, 4, "Attributes", "Ready")
    right.endGroup()

    var compare: TextComparison
    compare.compareReports(ref left, ref right)
    Swag.require(compare.rows.count == 4)
    Swag.require(compare.rows[1].changed and compare.rows[1].left == 1 and compare.rows[1].right == 1)
    Swag.require(compare.rows[2].changed and compare.rows[2].left == Swag.U32.Max)
    Swag.require(not compare.rows[3].changed and compare.rows[3].left == 2 and compare.rows[3].right == 3)
    Swag.require(compare.changes.count == 1)
}

#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let folder = Testing.tempFilePath("scope-multiview-rates-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = expect videoPreviewFileAt(Path.combine(folder, "scope-multiview-rate-4.avi"), 8, 4)
    let second = expect videoPreviewFileAt(Path.combine(folder, "scope-multiview-rate-10.avi"), 20, 10)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let a     = unwrap ScenePlayer.from(scene.views[0].document).film
    let b     = unwrap ScenePlayer.from(scene.views[1].document).film
    Swag.require(scene.linked and a.playing and b.playing)
    workspace.setScenePlaying(false)
    Swag.require(not a.playing and not b.playing)
    Swag.require(not a.sceneSilent and b.sceneSilent)
    host.keyPress(.Right, .Control)
    Threading.waitUntil("both films to step to their frames", func|host = ref host, workspace, a, b|()->bool
    {
        host.tickTimer(workspace.mediaTimer)
        return a.frameIndex == 1 and b.frameIndex == 2
    })

    Swag.require(a.frameIndex == 1 and b.frameIndex == 2)
    workspace.selectView(1)
    workspace.synchronizeMedia()
    Swag.require(a.sceneSilent and not b.sceneSilent)
}

// The shortest film can stop or advance without interrupting the other cell.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let folder = Testing.tempFilePath("scope-scene-playback-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let first = expect videoPreviewFileAt(Path.combine(folder, "01.avi"), 4, 8)
    let next  = expect videoPreviewFileAt(Path.combine(folder, "02.avi"), 32, 8)
    let peer  = expect videoPreviewFileAt(Path.combine(folder, "03.avi"), 64, 8)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth)
    defer host.shutdown()
    workspace.openScene([first, peer], .Grid2)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let document = unwrap scene.views[0].document
    let short    = unwrap ScenePlayer.from(document).film
    let long     = unwrap ScenePlayer.from(scene.views[1].document).film
    Swag.require(scene.linked and scene.links.end == .Independent)
    host.setReducedMotion(false)
    for view in scene.views
    {
        let pane    = unwrap view.document
        let film    = unwrap ScenePlayer.from(pane).film
        let picture = film.imageView.surfaceRect()
        pane.concealViewerBar()
        host.finishAnimations()
        pane.revealViewerBar()
        Swag.require(pane.viewerBar.isVisible() and pane.paneBar.isVisible())
        host.advanceAnimations(0.06)
        let opacity = pane.viewerBar.presentationOpacity
        Swag.require(opacity > 0 and opacity < 1)
        Swag.require(pane.viewerBar.isAncestorOf(film.bottomVeil))
        Swag.require(film.surfaceRect().contains(pane.viewerBar.surfaceRect().center()))
        Swag.require(film.playButton.position.right() <= film.optionsButton.position.x)
        host.fireTimer(pane.viewerBarTimer)
        Swag.require(not pane.viewerBar.isVisible() and pane.paneBar.close.isVisible())
        host.advanceAnimations(0.03)
        let fading = pane.viewerBar.presentationOpacity
        Swag.require(fading > 0 and fading < opacity)
        pane.revealViewerBar()
        Swag.require(pane.viewerBar.presentationOpacity == fading)
        host.finishAnimations()
        pane.concealViewerBar()
        host.finishAnimations()
        Swag.require(not pane.viewerBar.isVisible() and film.imageView.surfaceRect() == picture)
    }

    var peerPoint = long.imageView.surfaceRect().center()
    host.surface.surfaceToScreen(ref peerPoint)
    host.moveMouse(peerPoint)
    let peerDocument = unwrap scene.views[1].document
    Swag.require(peerDocument.viewerBar.isVisible() and not document.viewerBar.isVisible())
    var control = long.playButton.surfaceRect().center()
    host.surface.surfaceToScreen(ref control)
    host.moveMouse(control)
    host.fireTimer(peerDocument.viewerBarTimer)
    Swag.require(not peerDocument.viewerBar.isVisible())
    host.moveMouse(peerPoint)
    Swag.require(peerDocument.viewerBar.isVisible())

    // The grid menu leaves pane activity running while it owns pointer input.
    var checked: bool
    host.app.sigFrame += func|host = ref host, peerDocument, checked = ref checked|(_)
    {
        if deref checked or not host.capturedPopupMenu()
        {
            return
        }

        deref checked = true
        host.fireTimer(peerDocument.viewerBarTimer)
        Swag.require(not peerDocument.viewerBar.isVisible() and not peerDocument.viewerBarTimer)
        Swag.require(host.clickPopupMenuItem(SceneCommands.Layouts[4]))
    }

    host.clickWnd(workspace.mediaTransport)
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    Swag.require(checked and scene.layout == .Grid2 and not host.capturedPopupMenu())

    workspace.setScenePlaying(false)
    document.revealViewerBar()
    var point = short.playButton.surfaceRect().center()
    Swag.require(host.surfaceWnd.windowAt(point.x, point.y) == short.playButton)
    host.surface.surfaceToScreen(ref point)
    host.sendMouseEvent(short.playButton, .Pressed, point, .Left, .None)
    host.sendMouseEvent(short.playButton, .Released, point, .Left, .None)
    Swag.require(short.playing and not long.playing)
    Swag.require(not document.sendComputeCommandStateEvent(MediaCommands.Play).disabled)
    Swag.require(not document.sendComputeCommandStateEvent(MediaCommands.Pause).disabled)
    var framePoint = short.imageView.surfaceRect().center()
    host.surface.surfaceToScreen(ref framePoint)
    let fitted = short.imageView.isFitted
    host.doubleClick(framePoint)
    Swag.require(scene.maximized and short.imageView.isFitted == fitted)
    document.revealViewerBar()
    host.finishAnimations()
    var titlePoint = document.paneBar.localToSurface(Math.Point{document.paneBar.address.position.right() + 4, Explorer.HeaderHeight * 0.5})
    host.surface.surfaceToScreen(ref titlePoint)
    host.doubleClick(titlePoint)
    Swag.require(not scene.maximized and short.imageView.isFitted == fitted)
    Swag.require(document.runCommand(MediaCommands.Play))
    Swag.require(short.playing and long.playing)
    Swag.require(document.sendComputeCommandStateEvent(MediaCommands.Play).disabled)
    short.requestPlaybackStop()
    Swag.require(not short.playing and long.playing)
    short.requestPlaybackToggle()
    Swag.require(short.playing and long.playing)
    host.sendMouseEvent(short.playButton, .DoubleClick, point, .Left, .None)
    Swag.require(not scene.maximized)

    // The double click presses the button. Released outside of it, the press plays nothing.
    host.sendMouseEvent(short.playButton, .Move, {-100, -100}, .Left, .None)
    host.sendMouseEvent(short.playButton, .Released, {-100, -100}, .Left, .None)
    Swag.require(short.playing and long.playing)
    short.elapsed = short.video.durationInSeconds()

    // The other film must not reach its end while the wait lasts, however long that is.
    long.clock.stop()
    Threading.waitUntil("the short film to stop", func|workspace, short|()->bool
    {
        workspace.synchronizeMedia()
        return not short.playing
    })

    Swag.require(not short.playing and long.playing and document.pendingFile.isEmpty())
    host.openPopupSubMenuWhenShown(appStrings().scene_Transport)
    host.thenClickPopupMenuItem(MediaCommands.Pause)
    host.clickWnd(workspace.mediaTransport)
    host.pumpPostedEvents()
    Swag.require(not long.playing)
    Swag.require(document.sendComputeCommandStateEvent(MediaCommands.Pause).disabled)
    Swag.require(not document.sendComputeCommandStateEvent(MediaCommands.Stop).disabled)

    Swag.require(document.runCommand(MediaCommands.PlayModes[2]) and workspace.scenePlayModeIs(.Folder))
    workspace.playScene()
    short.elapsed = short.video.durationInSeconds()
    long.clock.stop()
    Threading.waitUntil("the short film to be replaced by the next one", func|workspace, short|()->bool
    {
        workspace.synchronizeMedia()
        return not short.playing
    })

    Swag.require(document.pendingFile == next and long.playing)
    completeQueuedViewerFile(ref host, document)
    workspace.synchronizeMedia()
    Swag.require(document.currentFile == next and scene.views[0].path == next)
    Swag.require(ScenePlayer.from(document).isPlaying() and long.playing)

    workspace.setLayout(.Grid4)
    let film = unwrap ScenePlayer.from(document).film
    document.revealViewerBar()
    Swag.require(film.bottomVeil.compact and document.viewerBar.isVisible())
    Swag.require(document.paneBar.isVisible() and document.readingLine.isVisible())
    Swag.require(film.surfaceRect().bottom() <= document.readingLine.surfaceRect().y)

    workspace.closeView(1)
    Swag.require(scene.layout == .Single and workspace.activeDocument() == document)
    Swag.require(not film.bottomVeil.compact and not film.sceneManaged and film.sceneViewport == {})
    // A single film keeps its transport. With no file steps, rate change or loop
    // there is no separate row of technical readings below the picture.
    Swag.require(document.viewerBar.isVisible() and film.bottomVeil.timeButton.isLocallyVisible())
    Swag.require(not document.readingLine.hasContent() and not document.readingLine.isLocallyVisible())
    Swag.require(not workspace.isMediaScene())
    Swag.require(workspace.tabs.isLocallyVisible() and workspace.tabs.showsClose(0))
}

// Switching tabs keeps the last complete caption until the incoming document can publish its own.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let primary = workspace.primary
    let info    = primary.windowMenuCaptionButton
    let viewer  = primary.commandsCaptionButton
    workspace.openDocument(scopeTestFixturePath("md/sample.md"))
    openViews(ref host, workspace)

    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"))
    openViews(ref host, workspace)
    let infoBounds   = info.surfaceRect()
    let viewerBounds = viewer.surfaceRect()
    let before       = workspace.tabs.surfaceRect().right()
    var expected     = host.render(ref host.surfaceWnd)

    // The tabs move to the chosen scene at once; the actions after them keep their place.
    workspace.selectScene(0)
    let incoming = workspace.activeDocument()
    Swag.require(not incoming.pendingFile.isEmpty())
    var actual = host.render(ref host.surfaceWnd)
    let cut    = Math.ceil(Math.max(before, workspace.tabs.surfaceRect().right()))
    let strip  = Math.Rectangle{cut, 0, host.surfaceWnd.clientRect().width - cut, host.surfaceWnd.stripInset()}
    expected.crop(strip)
    actual.crop(strip)
    Pixel.Testing.assertImagesNear(ref expected, ref actual, "scene.caption.during.switch")
    Swag.require(info.isLocallyVisible() and info.surfaceRect() == infoBounds)
    Swag.require(viewer.isLocallyVisible() and viewer.surfaceRect() == viewerBounds)
    openViews(ref host, workspace)
    Swag.require(info.surfaceRect() == infoBounds and viewer.surfaceRect() == viewerBounds)

    workspace.selectScene(1)
    Swag.require(info.isLocallyVisible() and viewer.isLocallyVisible())
    openViews(ref host, workspace)
    Swag.require(info.isLocallyVisible() and viewer.isLocallyVisible())
}

// The viewer registry also governs group playback for formats without a media glyph.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let file = expect videoPreviewFileAt(Testing.tempFilePath("scope-mixed-chrome-", ".y4m"), 32)
    defer catch File.delete(file)
    let text = scopeTestFixturePath("txt/comprehensive.txt")
    workspace.openScene([file, text], .SideBySide)
    openViews(ref host, workspace)

    let document = workspace.activeDocument()
    let film     = unwrap ScenePlayer.from(document).film
    Swag.require(film.hasFrame and film.playing and not film.autoPlayPending)
    workspace.setScenePlaying(false)
    Swag.require(workspace.canPlayScene() and not workspace.isMediaScene())
    let edit = EditBox.create(document, "Find", {16, 16, 120, 28})
    edit.setFocus()
    let muted = film.muted
    Swag.require(edit.hasFocus())
    host.keyPress(.Space)
    Swag.require(not film.playing)
    host.keyPress(.M)
    Swag.require(film.muted == muted)
    host.keyPress(.F6)
    Swag.require(not workspace.scene()!.maximized and edit.hasFocus())
    host.keyPress(.MediaPlayPause)
    Swag.require(film.playing and edit.hasFocus())
    host.keyPress(.MediaStop)
    Swag.require(not film.playing and edit.hasFocus())
    edit.hide()
    document.setFocus()
    Swag.require(document.runCommand(MediaCommands.Play) and film.playing)
    Swag.require(document.runCommand(MediaCommands.Stop) and not film.playing)
    pinVideoFrame(film, 0)

    let bounds = film.imageView.surfaceRect()
    let sample = Math.Point{bounds.horzCenter(), bounds.y + bounds.height * 0.32}
    document.concealViewerBar()
    let rest = host.renderSettled(ref host.surfaceWnd).pixelColor(cast(s32, sample.x), cast(s32, sample.y))
    document.revealViewerBar()
    let shown = host.renderSettled(ref host.surfaceWnd).pixelColor(cast(s32, sample.x), cast(s32, sample.y))
    Swag.require(shown == rest and film.imageView.surfaceRect() == bounds)

    Swag.require(document.runCommand(SceneCommands.Layouts[0]))
    Swag.require(workspace.activeDocument() == document and film.imageView.surfaceRect().width > bounds.width)
    host.keyPress(.Escape)
    Swag.require(film.imageView.surfaceRect() == bounds)
    workspace.closeView(1)
    Swag.require(workspace.activeDocument() == document and document.currentView == film)
    Swag.require(not workspace.canPlayScene() and film.frameIndex == 0 and not film.playing)
}

// Group commands work in a mixed grid and leave the per-view modes editable.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("gif/imageset-animation.gif"), scopeTestFixturePath("png/sample.png"), scopeTestFixturePath("wav/sample.wav")]
    workspace.openScene(files, .Grid2)
    openViews(ref host, workspace)
    let scene     = unwrap workspace.scene()
    let animation = unwrap scene.views[0].document
    let still     = unwrap scene.views[1].document
    let audio     = unwrap scene.views[2].document
    let picture   = assume cast(*Viewers.Picture.Panel, animation.currentView)
    let sound     = unwrap ScenePlayer.from(audio).sound
    Swag.require(picture.imageView.movie.isAnimated() and
                 workspace.mediaTransport.isVisible() and
                 workspace.canPlayScene())

    Swag.require(animation.runCommand(MediaCommands.PlayModes[3]))
    Swag.require(workspace.scenePlayModeIs(.Shuffle))
    Swag.require(still.slideTimer and audio.playMode == .Shuffle)
    animation.setPlayMode(.Repeat)
    Swag.require(not workspace.scenePlayModeIs(.Shuffle) and not workspace.scenePlayModeIs(.Repeat))

    Swag.require(animation.runCommand(MediaCommands.Play))
    Swag.require(sound.playing and not picture.imageView.movie.isPaused and still.slideTimer)
    Swag.require(animation.runCommand(MediaCommands.Pause))
    Swag.require(not sound.playing and picture.imageView.movie.isPaused and not still.slideTimer)
    host.keyPress(.Space, .Shift)
    Swag.require(sound.playing and not picture.imageView.movie.isPaused and still.slideTimer)
    Swag.require(animation.runCommand(MediaCommands.Stop))
    Swag.require(not sound.playing and sound.playbackPosition() == 0 and not still.slideTimer)
    Swag.require(picture.imageView.movie.isPaused and picture.imageView.movie.frameIndex == 0)
}

#test
{
    for compare in [false, true]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()

        let sample = scopeTestFixturePath("cpp/sample.cpp")
        let folder = Path.directoryName(sample) orelse ""
        workspace.primary.openExplorer(folder)
        let explorer = unwrap workspace.primary.explorer
        completeExplorer(ref host, explorer)
        explorer.setMode(.Small)
        var first, second = Swag.U64.Max
        for entry, row in explorer.shown
        {
            let name: string = explorer.entries[entry].name
            switch name
            {
            case "code-example.cpp": first = row
            case "sample.cpp":       second = row
            }
        }

        Swag.require(first < explorer.shown.count and second < explorer.shown.count)
        explorer.grid.select(first)
        explorer.grid.select(second, .Control)
        Swag.require(explorer.selectionPaths().count == 2)
        explorer.grid.select(second, .Control)
        Swag.require(explorer.selectionPaths().count == 1)
        explorer.grid.select(second, .Control)
        if compare
        {
            Swag.require(workspace.primary.runCommand(SceneCommands.CompareSelection))
        }
        else
        {
            explorer.grid.setFocus()
            host.keyPress(.Return)
        }

        openViews(ref host, workspace)
        let scene = unwrap workspace.scene()
        Swag.require(scene.views.count == 2 and scene.compared == compare and scene.linked == compare)
        Swag.require(scene.layout == (compare ? .SideBySide : .Auto))
    }
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("svg/sample.svg"), scopeTestFixturePath("png/sample.png")]
    workspace.openScene(files, .SideBySide, compare: true)
    openViews(ref host, workspace)
    let comparison = unwrap workspace.comparison
    comparison.setPictureMode(.Curtain)
    host.paint(ref host.surfaceWnd)
    Swag.require(comparison.vectors[0].image.isValid())
    Swag.require(comparison.vectors[0].texture.isValid())
    comparison.separator = 0.25
    workspace.openDocument(scopeTestFixturePath("md/sample.md"))
    openViews(ref host, workspace)
    workspace.selectScene(0)
    openViews(ref host, workspace)
    Swag.require(comparison.mode == .Curtain and comparison.separator == 0.25)
}

#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("wav/sample.wav"), scopeTestFixturePath("wav/pacman-beginning.wav")]
    workspace.openScene(files, .Stacked)
    openViews(ref host, workspace)
    let scene  = unwrap workspace.scene()
    let first  = unwrap ScenePlayer.from(scene.views[0].document).sound
    let second = unwrap ScenePlayer.from(scene.views[1].document).sound
    workspace.synchronizeMedia()
    Swag.require(first.waveform.sceneSpan == second.waveform.sceneSpan and first.waveform.sceneSpan >= first.duration)
    Swag.require(first.waveform.sceneStart == second.waveform.sceneStart)
    workspace.playScene()
    Swag.require(first.playing and first.voice != null and not first.sceneSilent)
    Swag.require(second.playing and second.sceneSilent and second.voice == null)
    Swag.require(second.stopButton.isEnabled())
    second.stopButton.sigPressed.call(second.stopButton)
    Swag.require(first.playing and not second.playing and second.playbackPosition() == 0)
    Swag.require(not second.stopButton.isEnabled())
    second.seekSeconds(0.25)
    Swag.require(second.stopButton.isEnabled())
}

// A narrow picture keeps its frame or item and its local commands through resizing and closing its peer.
#test
{
    for name in ["gif/imageset-animation.gif", "ico/imageset-icons.ico"]
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth)
        defer host.shutdown()
        workspace.openScene([scopeTestFixturePath(name), scopeTestFixturePath("png/sample.png")], .SideBySide)
        openViews(ref host, workspace)
        let scene    = unwrap workspace.scene()
        let document = workspace.activeDocument()
        let view     = assume cast(*Viewers.Picture.Panel, document.currentView)
        view.imageView.setPaused(true)
        view.imageView.setFrameIndex(0)
        scene.split = 0.18
        workspace.layoutScene()
        document.revealViewerBar()
        Swag.require(view.optionsButton.isLocallyVisible() and not view.transformButton.isLocallyVisible())
        for child in view.actions.children where child.isLocallyVisible() and child != view.optionsButton
        {
            Swag.require(child.position.x >= 0 and child.position.right() <= view.optionsButton.position.x)
        }

        let strings = Viewers.Picture.texts()
        host.activateOptionRowWhenShown(view.imageView.movie.isAnimated() ? strings.ui_Frame : strings.ui_Image, 1)
        view.optionsButton.sigPressed.call(view.optionsButton)
        Swag.require(view.imageView.movie.frameIndex == 1)
        workspace.closeView(1)
        Swag.require(document.currentView == view and view.imageView.movie.frameIndex == 1)
        Swag.require(view.transformButton.isLocallyVisible() and view.playModeButton.isLocallyVisible())
        Swag.require(not view.optionsButton.isLocallyVisible())
    }
}

// Moving between maximized cells changes which track is audible even while its peers are hidden.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("wav/sample.wav"), scopeTestFixturePath("wav/pacman-beginning.wav"),
                         scopeTestFixturePath("png/sample.png")],
                        .Grid2)
    openViews(ref host, workspace)
    let scene  = unwrap workspace.scene()
    let first  = unwrap ScenePlayer.from(scene.views[0].document).sound
    let second = unwrap ScenePlayer.from(scene.views[1].document).sound
    workspace.setScenePlaying(true)
    host.keyPress(.F6)
    host.keyPress(.Right, .Alt)
    Swag.require(scene.maximized and scene.active == 1)
    Swag.require(first.playing and first.sceneSilent and not (first.voice?.isPlaying() orelse false))
    Swag.require(second.playing and not second.sceneSilent and second.voice != null)
    let document = workspace.activeDocument()
    Swag.require(workspace.maxHint!.surfaceRect().bottom() <= document.viewerBar.surfaceRect().y)
    host.keyPress(.Escape)
    Swag.require(not scene.maximized and first.playing and second.playing)
}

// Still pictures offer a folder play mode at rest and gain transport as soon as it can run.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("png/sample.png"), scopeTestFixturePath("png/title.png")], .SideBySide)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    Swag.require(workspace.hasViewLinks() and workspace.canLinkFraming() and not workspace.canLinkScroll())
    Swag.require(workspace.hasSceneTransport() and not workspace.canPlayScene())
    Swag.require(not workspace.mediaTimer)
    Swag.require(document.runCommand(MediaCommands.PlayModes[2]))
    Swag.require(workspace.canPlayScene() and workspace.mediaTimer)
    Swag.require(document.runCommand(MediaCommands.PlayModes[0]))
    Swag.require(not workspace.canPlayScene() and not workspace.mediaTimer)
}

// The title follows the actual viewer and keeps its meaning when the scene is suspended.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let file = scopeTestFixturePath("y4m/sample.y4m")
    workspace.openScene([file, scopeTestFixturePath("avi/sample.avi"), scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4")], .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let title = Format.toString(appStrings().scene_Videos, 3)
    Swag.require(workspace.sceneName(scene) == title and host.surfaceWnd.name == title)
    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    Swag.require(not scene.views[0].document and workspace.sceneName(scene) == title)
}

// The outline, reading line and document fit the same cell throughout resizing and restore.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("html/field-guide.html"), scopeTestFixturePath("png/sample.png")], .SideBySide)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    let scene    = unwrap workspace.scene()
    document.sendCommandEvent(ViewerCommands.Outline)
    let panel = unwrap document.currentSidePanelHost
    for split in [0.18_f32, 0.65_f32]
    {
        scene.split = split
        workspace.layoutScene()
        let body    = document.surfaceRect()
        let content = document.documentPanel.surfaceRect()
        Swag.require(panel.isVisible() and
                     panel.surfaceRect().x >= body.x and
                     panel.surfaceRect().right() <= content.x)
        Swag.require(content.width > 0 and content.right() <= body.right())
        let footer = document.readingLine.surfaceRect()
        let inset  = footer.x - body.x
        Swag.require(inset >= document.themeMetrics().miniBar_Padding and inset <= document.themeMetrics().floating_Inset)
        document.sendCommandEvent(ViewerCommands.Outline)
        Swag.require(not panel.isVisible() and document.readingLine.surfaceRect() == footer)
        document.sendCommandEvent(ViewerCommands.Outline)
        Swag.require(panel.isVisible() and document.readingLine.surfaceRect() == footer)
    }

    workspace.closeView(1)
    Swag.require(panel.isVisible() and document.documentPanel.surfaceRect().right() == document.surfaceRect().right())
}

// The information left open follows the reader to the next document, and closed it stays closed.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    workspace.openDocument(scopeTestFixturePath("txt/comprehensive.txt"))
    openViews(ref host, workspace)
    let first = workspace.activeDocument()
    first.toggleInformation()
    Swag.require(first.informationDocked())

    workspace.openDocument(scopeTestFixturePath("srt/sample.srt"), newTab: true)
    openViews(ref host, workspace)
    let second = workspace.activeDocument()
    Swag.require(second != first and second.informationDocked() and not first.informationDocked())

    workspace.selectScene(0)
    openViews(ref host, workspace)
    let returned = workspace.activeDocument()
    Swag.require(returned != second and returned.informationDocked())
    returned.toggleInformation()
    workspace.selectScene(1)
    openViews(ref host, workspace)
    Swag.require(workspace.activeDocument() != returned and not workspace.activeDocument().informationDocked())
}
