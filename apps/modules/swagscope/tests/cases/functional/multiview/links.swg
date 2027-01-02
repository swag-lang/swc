#global private

using Core, Gui, Pixel, Audio, Swagscope.Viewers

#test
{
    let first  = Testing.tempFilePath("scope-scroll-wrapped-", ".txt")
    let second = Testing.tempFilePath("scope-scroll-unwrapped-", ".txt")
    defer catch File.delete(first)
    defer catch File.delete(second)
    var source: String
    for index in 80
    {
        source.append(Format.toString("Line % ", index + 1))
        for _ in 6
        {
            source.append("The left side wraps its paragraph into a number of rows. ")
        }

        source.append("\n")
    }

    discard expect File.writeAllText(first, source)
    discard expect File.writeAllText(second, source)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let left  = assume cast(*Viewers.PlainText.Panel, scene.views[0].document!.currentView)
    let right = assume cast(*Viewers.PlainText.Panel, scene.views[1].document!.currentView)
    if not left.wrapping
    {
        left.toggleWrap()
    }

    if right.wrapping
    {
        right.toggleWrap()
    }

    left.setZoom(145, remember: false)
    host.paint(ref host.surfaceWnd)
    Swag.require(left.editor.scrollToLogicalLine(15))
    Swag.require(left.editor.topLogicalLineNumber() == 15 and right.editor.topLogicalLineNumber() == 1)

    workspace.setSceneLink(MediaCommands.Scroll, true)
    host.keyPress(.L)
    Swag.require(scene.linked)
    Swag.require(left.editor.scrollToLogicalLine(22))
    Swag.require(left.editor.topLogicalLineNumber() == 22 and right.editor.topLogicalLineNumber() == 22)
    Swag.require(left.editor.scrollPosition().y > right.editor.scrollPosition().y)
    workspace.selectView(1)
    Swag.require(right.editor.scrollToLogicalLine(10))
    Swag.require(left.editor.topLogicalLineNumber() == 10)
    Swag.require(not right.editor.scrollToLogicalLine(0) and not right.editor.scrollToLogicalLine(900))
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let files = [scopeTestFixturePath("svg/sample.svg"), scopeTestFixturePath("png/sample.png")]
    workspace.openScene(files, .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let left  = assume cast(*Viewers.Picture.Panel, scene.views[0].document!.currentView)
    let right = assume cast(*Viewers.Picture.Panel, scene.views[1].document!.currentView)
    host.paint(ref host.surfaceWnd)
    left.imageView.setZoom(left.imageView.fittedZoom() * 2)
    left.imageView.setPanOffset({20, -15})
    Swag.require(right.imageView.isFitted and right.imageView.panOffset == {})
    host.keyPress(.L)
    Swag.require(scene.linked)
    left.imageView.setPanOffset({40, -30})
    Swag.require(Math.abs(right.imageView.zoom / right.imageView.fittedZoom() - 2) < 0.001)
    let leftArea  = left.imageView.clientRect()
    let rightArea = right.imageView.clientRect()

    // The wide picture has almost no room up and down, so its offset holds there and the
    // linked view follows the offset it holds, not the one asked for.
    let held = left.imageView.panOffset
    Swag.require(held.x == 40 and held.y > -30)
    Swag.require(Math.abs(right.imageView.panOffset.x / rightArea.width - held.x / leftArea.width) < 0.001)
    Swag.require(Math.abs(right.imageView.panOffset.y / rightArea.height - held.y / leftArea.height) < 0.001)

    host.keyPress(.D, .Control)
    let comparison = unwrap workspace.comparison
    Swag.require(workspace.comparisonVisible() and comparison.mode == .SideBySide)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.ZoomIn))
    Swag.require(comparison.pictureZoom(0) == 1.25 and comparison.pictureZoom(1) == 1.25)
    workspace.setSceneLink(MediaCommands.Framing, false)
    workspace.selectView(1)
    Swag.require(workspace.activeDocument().runCommand(ComparisonCommands.ZoomIn))
    Swag.require(comparison.pictureZoom(0) == 1.25 and comparison.pictureZoom(1) == 1.5625)
    host.keyPress(.Left, .Control | .Alt)
    Swag.require(workspace.activeDocument().currentFile == (expect Path.absolute(files[1])))
    Swag.require(comparison.pictureZoom(0) == 1.5625 and comparison.pictureZoom(1) == 1.25)
    workspace.setSceneLink(MediaCommands.Framing, true)
    Swag.require(comparison.pictureZoom(0) == 1.5625 and comparison.pictureZoom(1) == 1.5625)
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
    let first  = ScenePlayer.from(scene.views[0].document)
    let second = ScenePlayer.from(scene.views[1].document)
    let step   = Math.min(first.duration(), second.duration()) / 8
    Swag.require(step > 0)

    host.keyPress(.L)
    workspace.seekScene(step)
    second.seek(step * 2)
    Swag.require(Math.abs(first.seconds() - step) < 0.002 and Math.abs(second.seconds() - step * 2) < 0.002)
    host.keyPress(.A)
    Swag.require(scene.linked and scene.links.mode == .Relative)
    Swag.require(Math.abs(scene.views[1].offset - step) < 0.002)
    workspace.seekScene(step * 3)
    Swag.require(Math.abs(first.seconds() - step * 3) < 0.002 and Math.abs(second.seconds() - step * 4) < 0.002)
    workspace.synchronizeMedia()
    let waveA = first.sound!.waveform
    let waveB = second.sound!.waveform
    Swag.require(waveA.sceneSpan == waveB.sceneSpan and waveA.sceneSpan > 0)
    Swag.require(Math.abs(waveB.sceneStart - waveA.sceneStart - cast(f32, step)) < 0.002)

    workspace.selectView(1)
    Swag.require(workspace.activeDocument().runCommand(MediaCommands.Solo))
    Swag.require(workspace.activeDocument().runCommand(MediaCommands.Times[2]))
    workspace.selectView(0)
    Swag.require(workspace.mediaLeader(scene) == 1 and workspace.audibleIndex(scene) == 1)
    Swag.require(first.sound.sceneSilent and not second.sound.sceneSilent)
    host.keyPress(.Down, .Control | .Alt)
    Swag.require(workspace.mediaLeader(scene) == 0 and workspace.audibleIndex(scene) == 0)
    Swag.require(workspace.activeDocument().currentFile == (expect Path.absolute(files[0])))

    Swag.require(workspace.activeDocument().runCommand(MediaCommands.Playback))
    Swag.require(not scene.links.playback)
    host.keyPress(.Space)
    Swag.require(first.isPlaying() and not second.isPlaying())
    host.keyPress(.Space)
    Swag.require(not first.isPlaying() and not second.isPlaying())
    Swag.require(workspace.activeDocument().runCommand(MediaCommands.Playback))
    host.keyPress(.Space)
    Swag.require(first.isPlaying() and not second.isPlaying())
    workspace.stopScene()
    host.keyPress(.Space, .Shift)
    Swag.require(first.isPlaying() and second.isPlaying())
}

func scopedAlignmentWave(path: string, delay: u32)
{
    const Rate = 8000_u32
    let frames = Rate * 3 + delay
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "RIFF"))
    writer.writeLittleEndian(36 + frames * 2)
    writer.writeBytes(cast([..] const u8, "WAVEfmt "))
    writer.writeLittleEndian(16_u32)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(Rate)
    writer.writeLittleEndian(Rate * 2)
    writer.writeLittleEndian(2_u16)
    writer.writeLittleEndian(16_u16)
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(frames * 2)
    for _ in delay
    {
        writer.writeLittleEndian(0_s16)
    }

    for index in Rate * 3
    {
        let t         = cast(f64, index) / 8
        let amplitude = 3000 + 1500 * Math.sin(t * 0.0321) + 1400 * Math.cos(t * 0.0779) * Math.sin(t * 0.012)
        writer.writeLittleEndian(cast(s16, amplitude * Math.sin(t * 1.94)))
    }

    expect File.writeAllBytes(path, bytes.toSlice())
}

#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let first  = Testing.tempFilePath("scope-audio-reference-", ".wav")
    let second = Testing.tempFilePath("scope-audio-delayed-", ".wav")
    defer catch File.delete(first)
    defer catch File.delete(second)
    scopedAlignmentWave(first, 0)
    scopedAlignmentWave(second, 1_384)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([first, second], .Stacked)
    openViews(ref host, workspace)
    let scene  = unwrap workspace.scene()
    let leader = ScenePlayer.from(scene.views[0].document)
    let other  = ScenePlayer.from(scene.views[1].document)
    Swag.require(workspace.activeDocument().runCommand(MediaCommands.AlignSound))
    workspace.alignSound.task.wait()
    host.pump()
    Swag.require(scene.linked and scene.links.mode == .Relative)
    Swag.require(Math.abs(scene.views[1].offset - 0.173) < 0.003)
    workspace.seekScene(0.5)
    Swag.require(Math.abs(other.seconds() - 0.673) < 0.003)

    workspace.setSceneLink(MediaCommands.Playback, false)
    workspace.setSceneLink(MediaCommands.Linked, false)
    Swag.require(workspace.activeDocument().runCommand(MediaCommands.Ends[2]))
    Swag.require(workspace.usesLinkedTransport(scene))
    workspace.setSceneLink(MediaCommands.Linked, false)
    Swag.require(workspace.activeDocument().sendComputeCommandStateEvent(MediaCommands.Ends[1]).checked)
    Swag.require(not workspace.activeDocument().sendComputeCommandStateEvent(MediaCommands.Ends[2]).checked)
    Swag.require(workspace.activeDocument().runCommand(MediaCommands.Ends[2]))
    workspace.seekScene(leader.duration())
    workspace.synchronizeMedia()
    Swag.require(not leader.isPlaying() and not other.isPlaying())
    Swag.require(Math.abs(leader.seconds() - leader.duration()) < 0.003)
    Swag.require(not leader.sound!.backHistory.isEmpty() and Math.abs(leader.sound.backHistory.back() - 0.5) < 0.003)

    workspace.openDocument(scopeTestFixturePath("cpp/sample.cpp"))
    openViews(ref host, workspace)
    workspace.selectScene(0)
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    Threading.waitUntil("the sound reading state to settle", func|host = ref host, document|()->bool
    {
        if not document.readingState.restoring
        {
            return true
        }

        Swag.drainWork()
        host.pump()
        host.fireTimers()
        return not document.readingState.restoring
    })

    let restored = unwrap ScenePlayer.from(document).sound
    Swag.require(not document.readingState.restoring, "sound reading state did not settle")
    Swag.require(not restored.backHistory.isEmpty())
    restored.navigateBack()
    Swag.require(Math.abs(restored.playbackPosition() - 0.5) < 0.003)
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let path = scopeTestFixturePath("pdf/document-outline.pdf")
    workspace.openScene([path, path], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let first = assume cast(*Viewers.PdfDocument.Panel, scene.views[0].document!.currentView)
    let other = assume cast(*Viewers.PdfDocument.Panel, scene.views[1].document!.currentView)
    workspace.setSceneLink(MediaCommands.Scroll, true)
    first.pdfView.showPage(1)
    Swag.require(first.pdfView.pageIndex == 1 and other.pdfView.pageIndex == 0)
    host.keyPress(.L)
    Swag.require(other.pdfView.pageIndex == 1)
    first.pdfView.setPageLayout(.Single)
    other.pdfView.setPageLayout(.Single)
    workspace.selectView(1)
    other.pdfView.showPage(2)
    Swag.require(first.pdfView.pageIndex == 2)
}

// The waveform and transport seek the same linked clock in either orientation.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: ViewerWindow.MinWidth, height: 480)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("wav/pacman-beginning.wav"), scopeTestFixturePath("wav/sample.wav")], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let first = unwrap ScenePlayer.from(scene.views[0].document).sound
    let other = unwrap ScenePlayer.from(scene.views[1].document).sound
    workspace.setSceneLink(MediaCommands.Linked, true)
    Swag.require(not first.canGoToSampleFrame() and not first.goToSampleFrame(0))
    first.timeline.setValueWithoutGesture(0.25)
    first.timeline.sigEndChange.call(first.timeline)
    Swag.require(Math.abs(other.playbackPosition() - 0.25) < 0.02)
    first.jumpTo(0)
    host.clickWnd(first.waveform)
    Swag.require(other.playbackPosition() > 0.1)

    workspace.setLayout(.Grid4)
    let layout = first.pageLayout()
    Swag.require(layout.cover.y >= 0 and layout.cover.bottom() <= layout.titleTop)
    Swag.require(first.waveform.position.bottom() <= first.clientRect().bottom())
    Swag.require(first.compactTransport and first.optionsButton.isLocallyVisible())
    Swag.require(first.playButton.position.right() <= first.timeline.position.x and first.timeline.position.width > 0)
    Swag.require(first.timeline.position.right() <= first.optionsButton.position.x)
    host.activateOptionRowWhenShown(appStrings().ui_PlayMode)
    host.thenActivateOptionRow(Viewer.playModeText(.Repeat))
    first.optionsButton.sigPressed.call(first.optionsButton)
    Swag.require(scene.views[0].document!.playMode == .Repeat)
    workspace.closeView(1)
    Swag.require(first.canGoToSampleFrame())
    Swag.require(not first.compactTransport and first.playModeButton.isLocallyVisible())
    Swag.require(first.timeline.position.bottom() <= first.playButton.position.y)
}

// One grid action keeps a solo file open and links its folder to that same pane.
#test
{
    let folder = Testing.tempFilePath("scope-explorer-left-", "")
    let first  = Path.combine(folder, "Alpha.txt")
    let second = Path.combine(folder, "Beta.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(first, "Alpha")
    discard expect File.writeAllText(second, "Beta")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)

    let action = SceneCommands.ExplorerFile
    Swag.require(workspace.primary.sendComputeCommandStateEvent(action).hidden)
    workspace.openDocument(first)
    openViews(ref host, workspace)
    let scene   = unwrap workspace.scene()
    let reader  = workspace.activeDocument()
    let content = unwrap reader.currentView
    Swag.require(workspace.tabs.label(0) == "Alpha.txt")

    host.clickPopupMenuItemWhenShown(SceneCommands.ExplorerFile)
    host.clickWnd(workspace.mediaTransport)
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and workspace.scenes.count == 1 and workspace.scene() == scene)
    Swag.require(scene.layout == .SideBySide and scene.views.count == 2)
    Swag.require(scene.views[scene.viewInCell(1)].document == reader and reader.currentView == content)
    Swag.require(Path.equals(reader.currentFile, first) and reader.pendingFile.isEmpty())
    Swag.require(scene.linked and scene.links.explorer)
    let folderName = unwrap Path.fileName(folder)
    Swag.require(workspace.tabs.label(workspace.active) == folderName and host.surfaceWnd.name == folderName)

    let left     = unwrap scene.views[scene.viewInCell(0)].document
    let explorer = unwrap left.explorer
    completeExplorer(ref host, explorer)
    Swag.require(left.isExploring() and Path.equals(explorer.listing.path, folder))
    let explorerSetupState = left.sendComputeCommandStateEvent(action)
    Swag.require(not explorerSetupState.hidden and explorerSetupState.disabled)
    explorer.setMode(.Details)
    var point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * 1.5})
    host.surface.surfaceToScreen(ref point)
    host.doubleClick(point)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, second) and workspace.activeDocument() == left)
    Swag.require(scene.views[scene.viewInCell(1)].document == reader and workspace.scenes.count == 1)
    Swag.require(workspace.tabs.label(workspace.active) == folderName and host.surfaceWnd.name == folderName)

    host.keyPress(.Right, .CtrlAlt)
    Swag.require(scene.views[scene.viewInCell(0)].document == reader and scene.views[scene.viewInCell(1)].document == left)
    Swag.require(workspace.tabs.label(workspace.active) == folderName and host.surfaceWnd.name == folderName)

    // The first close empties the view, which stays linked; the second one closes it.
    host.clickWnd(reader.paneBar.close)
    Swag.require(scene.cellCount() == 2 and
                 scene.views.count == 2 and
                 scene.sourceOf(scene.viewIndex(reader)) == scene.viewIndex(left))
    host.finishAnimations()
    host.clickWnd(reader.home.empty!.closePane)
    Swag.require(scene.cellCount() == 1 and scene.views.count == 1 and workspace.activeDocument() == left)
    let explorerSetup = left.sendComputeCommandStateEvent(action)
    Swag.require(not explorerSetup.hidden and not explorerSetup.disabled)
}

// Switching away keeps the linked reader alive. A restarted Scope restores only its Explorer.
#test
{
    let folder = Testing.tempFilePath("scope-explorer-resume-", "")
    let first  = Path.combine(folder, "Alpha.txt")
    let second = Path.combine(folder, "Beta.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(first, "Alpha")
    discard expect File.writeAllText(second, "Beta")
    for index in 52
    {
        let name = Format.toString("Other %.txt", index)
        discard expect File.writeAllText(Path.combine(folder, name), "Other")
    }

    let settings = Testing.tempFilePath("scope-explorer-resume-", ".scc")
    defer catch File.delete(settings)
    var scroll: Math.Point
    scope
    {
        var host: Testing.HeadlessHost
        let workspace = testWorkspace(ref host)
        defer host.shutdown()
        host.app.setStatePath(settings)
        workspace.openDocument(first)
        openViews(ref host, workspace)
        let reader = workspace.activeDocument()
        let opened = unwrap reader.currentView
        Swag.require(reader.runCommand(SceneCommands.ExplorerFile))
        let scene      = unwrap workspace.scene()
        let folderView = unwrap scene.views[scene.viewInCell(0)].document
        let explorer   = unwrap folderView.explorer
        completeExplorer(ref host, explorer)
        explorer.setMode(.Details)
        explorer.grid.select(1)
        explorer.list.scrollWnd.setScrollPos(0, 100)
        scroll = explorer.list.scrollWnd.scrollPosition()
        Swag.require(Path.equals(explorer.entries[explorer.selected].path, second))
        Swag.require(Path.equals(reader.currentFile, first) and scroll.y > 0)

        workspace.newTab()
        Swag.require(not reader.isVisible() and not folderView.isVisible())
        Swag.require(not workspace.isRetiring(reader) and reader.currentView == opened)
        workspace.selectScene(0)
        Swag.require(reader.isVisible() and reader.currentView == opened and not reader.hasFileRequest())
        Swag.require(folderView.isVisible() and folderView.explorer == explorer)
        Swag.require(Path.equals(explorer.entries[explorer.selected].path, second))

        workspace.selectView(scene.viewInCell(1))
        workspace.toggleMaximized()
        workspace.newTab()
        Swag.require(not workspace.isRetiring(reader) and not workspace.isRetiring(folderView))
        Swag.require(explorer.list.scrollWnd.scrollPosition() == scroll)
        workspace.destroy()
        host.pump()
    }

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    host.app.setStatePath(settings)
    expect host.app.loadState()
    Swag.require(workspace.restored.count == 3 and workspace.restoredTab == 2)
    let restoredFolder = ref workspace.restored[0].views[1].explorer
    Swag.require(restoredFolder.scroll == scroll, Format.toString("Expected saved scroll %, found %", scroll, restoredFolder.scroll))
    workspace.scanSavedScenes()
    workspace.finishSceneRestore()
    Swag.require(workspace.active != 0)
    workspace.selectScene(0)
    let scene      = unwrap workspace.scene()
    let folderView = unwrap scene.views[scene.viewInCell(0)].document
    let explorer   = unwrap folderView.explorer
    let reader     = unwrap scene.views[scene.viewInCell(1)].document
    completeExplorer(ref host, explorer)
    Swag.require(explorer.selected < explorer.entries.count and Path.equals(explorer.entries[explorer.selected].path, second))
    let restoredScroll = explorer.list.scrollWnd.scrollPosition()
    Swag.require(restoredScroll == scroll, Format.toString("Expected restored scroll %, found %", scroll, restoredScroll))
    Swag.require(workspace.activeDocument() == folderView and reader.isVisible())
    Swag.require(reader.currentFile.isEmpty() and not reader.hasFileRequest() and not reader.currentView)
    Swag.require(workspace.tabs.label(0) == Path.fileName(folder))

    explorer.activate(explorer.selected)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, second))

    workspace.selectScene(2)
    workspace.closeScene(0)
    Swag.require(workspace.isRetiring(reader) and workspace.isRetiring(folderView))
}

// A pre-existing Explorer tab can have a reader path and a folder state saved separately.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let first  = expect Path.absolute(scopeTestFixturePath("txt/sample.txt"))
    let folder = unwrap Path.directoryName(first)
    with var record: SavedScene
    {
        .layout         = .SideBySide
        .linked         = true
        .links.explorer = true
        .views.add({path: first, cellPlusOne: 1})
        .views.add({path: folder, cellPlusOne: 2})
    }

    workspace.restored.add(#move record)
    workspace.primary.folderViews.add({path: folder, selected: first})

    workspace.scanSavedScenes()
    workspace.finishSceneRestore()
    let scene      = unwrap workspace.scene()
    let folderView = unwrap scene.views[scene.viewInCell(1)].document
    let reader     = unwrap scene.views[scene.viewInCell(0)].document
    let explorer   = unwrap folderView.explorer
    completeExplorer(ref host, explorer)
    Swag.require(explorer.selected < explorer.entries.count and Path.equals(explorer.entries[explorer.selected].path, first))
    Swag.require(workspace.activeDocument() == folderView and
                 reader.currentFile.isEmpty() and
                 not reader.hasFileRequest())
}

// A solo Explorer can become a grid whose content cell follows file activation.
#test
{
    let folder = Testing.tempFilePath("scope-linked-explorer-", "")
    let first  = Path.combine(folder, "Alpha.txt")
    let second = Path.combine(folder, "Beta.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(first, "Alpha")
    discard expect File.writeAllText(second, "Beta")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    let explorer = unwrap workspace.primary.explorer
    completeExplorer(ref host, explorer)
    let explorerSetup = workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerFile)
    Swag.require(workspace.scene() and workspace.tabs.isLocallyVisible() and workspace.tabs.items.count == 1)
    Swag.require(not explorerSetup.hidden and not explorerSetup.disabled)
    var rows: Lens.Results
    workspace.primary.describeScenes(ref rows, atRest: true)
    Swag.require(rows.sections.count == 2 and
                 rows.sections[0]!.label == appStrings().scene_Layout and
                 rows.sections[1]!.label == appStrings().scene_ExplorerSetups)
    let grid   = SceneCommands.Layouts[4]
    var layout = CommandStateEvent{id: grid}
    Swag.require(workspace.primary.computeSceneCommand(ref layout) and not layout.hidden and not layout.disabled)
    Swag.require(workspace.primary.runCommand(grid))
    let scene = unwrap workspace.scene()
    Swag.require(workspace.isTiled() and scene.cellCount() == 4 and scene.views.count == 1)
    Swag.require(workspace.viewRect(scene, 0).width < workspace.clientRect().width)

    Swag.require(workspace.primary.runCommand(MediaCommands.Explorer))
    Swag.require(scene.linked and scene.links.explorer)
    explorer.setMode(.Details)
    var point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * 0.5})
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(scene.views.count == 1)
    host.doubleClick(point)
    let content = unwrap scene.views[1].document
    completeQueuedViewerFile(ref host, content)
    Swag.require(content.currentFile == first and workspace.activeDocument() == workspace.primary)
    Swag.require(workspace.scenes.count == 1 and workspace.primary.isExploring())

    point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * 1.5})
    host.surface.surfaceToScreen(ref point)
    host.doubleClick(point)
    completeQueuedViewerFile(ref host, content)
    Swag.require(content.currentFile == second)

    explorer.setMode(.Medium)
    point = explorer.grid.localToSurface(explorer.grid.tileRect(0).center())
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(content.currentFile == second and content.pendingFile.isEmpty())
    host.doubleClick(point)
    completeQueuedViewerFile(ref host, content)
    Swag.require(content.currentFile == first and scene.views[1].document == content)
    Swag.require(scene.views.count == 2 and
                 workspace.scenes.count == 1 and
                 workspace.activeDocument() == workspace.primary)
}

// Three cells in one row chain Explorers: a folder moves the next Explorer, a file reaches the content cell.
#test
{
    let folder = Testing.tempFilePath("scope-explorer-chain-", "")
    let nested = Path.combine(folder, "Nested")
    let first  = Path.combine(folder, "Alpha.txt")
    let inner  = Path.combine(nested, "Inner.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    expect Directory.create(nested)
    discard expect File.writeAllText(first, "Alpha")
    discard expect File.writeAllText(inner, "Inner")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    let left = workspace.primary
    completeExplorer(ref host, unwrap left.explorer)
    workspace.setLayout(.SideBySide)
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 1 and scene.dimensions() == {2, 1})

    // An Explorer beside an Explorer is already a link target, before any content opens.
    workspace.focusVacancy(1)
    let middle = unwrap workspace.vacancy
    middle.openExplorer(folder)
    Swag.require(scene.views.count == 2 and scene.viewInCell(1) != Swag.U64.Max)
    completeExplorer(ref host, unwrap middle.explorer)
    Swag.require(workspace.canLinkExplorer())

    workspace.openBeside(first)
    let content = unwrap scene.views[scene.viewInCell(2)].document
    completeQueuedViewerFile(ref host, content)
    Swag.require(scene.layout == .SideBySide and scene.dimensions() == {3, 1} and scene.views.count == 3)
    Swag.require(scene.views[scene.viewInCell(0)].document == left and scene.views[scene.viewInCell(1)].document == middle)
    workspace.setSceneLink(MediaCommands.Explorer, true)
    Swag.require(scene.linked and
                 scene.links.explorer and
                 workspace.canLinkExplorer())

    let leftExplorer   = left.explorer
    let middleExplorer = middle.explorer
    leftExplorer.setMode(.Details)
    middleExplorer.setMode(.Details)

    func entryPoint(host: *Testing.HeadlessHost, explorer: *Explorer, path: string)->Math.Point
    {
        var row = Swag.U64.Max
        for slot, index in explorer.shown where Path.equals(explorer.entries[slot].path, path)
        {
            row = index
        }

        Swag.require(row != Swag.U64.Max)
        var point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * (cast(f32, row) + 0.5)})
        host.surface.surfaceToScreen(ref point)
        return point
    }

    // Selecting a folder leaves both views in place. Opening it takes the middle Explorer there.
    Swag.require(Path.equals(middleExplorer.listing.path, folder))
    let nestedPoint = entryPoint(ref host, leftExplorer, nested)
    host.click(nestedPoint)
    Swag.require(not middleExplorer.load.started and Path.equals(middleExplorer.listing.path, folder))
    host.doubleClick(nestedPoint)
    completeExplorer(ref host, middleExplorer)
    Swag.require(Path.equals(middleExplorer.listing.path, nested) and Path.equals(leftExplorer.listing.path, folder))
    Swag.require(Path.equals(content.currentFile, first) and
                 scene.views.count == 3 and
                 workspace.activeDocument() == left)

    // Activating a file in the middle Explorer opens it in the third cell.
    host.doubleClick(entryPoint(ref host, middleExplorer, inner))
    completeQueuedViewerFile(ref host, content)
    Swag.require(Path.equals(content.currentFile, inner) and scene.views.count == 3)
    Swag.require(Path.equals(middleExplorer.listing.path, nested) and workspace.activeDocument() == middle)

    // Activating a file in the first Explorer skips the middle one and reaches the same content.
    host.doubleClick(entryPoint(ref host, leftExplorer, first))
    completeQueuedViewerFile(ref host, content)
    Swag.require(Path.equals(content.currentFile, first) and Path.equals(middleExplorer.listing.path, nested))

    // The last Explorer has no Explorer after it, so a folder there stays in its own cell.
    middleExplorer.navigate(folder)
    completeExplorer(ref host, middleExplorer)
    host.doubleClick(entryPoint(ref host, middleExplorer, nested))
    completeExplorer(ref host, middleExplorer)
    Swag.require(Path.equals(middleExplorer.listing.path, nested) and Path.equals(content.currentFile, first))
    middleExplorer.navigate(folder)
    completeExplorer(ref host, middleExplorer)

    // The scene keeps its links on disk.
    let saved = saveViewerState(workspace.primary)
    loadViewerState(workspace.primary, saved.toSlice())
    let state = ref workspace.restored[0]
    Swag.require(state.layout == .SideBySide and state.views.count == 3)
    Swag.require(state.linked and state.links.explorer)

    // Unlinking stops the Explorer that follows.
    workspace.setSceneLink(MediaCommands.Explorer, false)
    Swag.require(not scene.links.explorer)
    host.doubleClick(entryPoint(ref host, leftExplorer, nested))
    completeExplorer(ref host, leftExplorer)
    Swag.require(Path.equals(leftExplorer.listing.path, nested) and Path.equals(middleExplorer.listing.path, folder))
}

// Three columns keep their grid whatever the number of views, and refuse a fourth view.
#test
{
    var scene: ViewerScene
    scene.layout = .Columns3
    for count in 1_u64 until 4
    {
        while scene.views.count < count
        {
            scene.views.add({path: String.from("view")})
        }

        Swag.require(scene.dimensions() == {3, 1} and scene.cellCount() == 3 and scene.supportsLayout(.Columns3))
    }

    scene.views.add({path: String.from("view")})
    Swag.require(not scene.supportsLayout(.Columns3))
    scene.maximized = true
    Swag.require(scene.dimensions() == {1, 1})

    var side: ViewerScene
    side.layout = .SideBySide
    side.views.add({path: String.from("view")})
    Swag.require(side.dimensions() == {2, 1})
    side.layout = .Columns3
    Swag.require(side.dimensions() == {3, 1} and side.viewInCell(1) == Swag.U64.Max)
}

// The 3 Columns layout of a lone file leaves two vacant cells and keeps the file in the first one.
#test
{
    let folder = Testing.tempFilePath("scope-columns3-", "")
    let first  = Path.combine(folder, "Alpha.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(first, "Alpha")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(first)
    openViews(ref host, workspace)
    let columns = SceneCommands.Layouts[2]
    var state   = CommandStateEvent{id: columns}
    Swag.require(workspace.primary.computeSceneCommand(ref state) and
                 not state.hidden and
                 not state.disabled and
                 not state.checked)
    Swag.require(workspace.primary.runCommand(columns))
    let scene = unwrap workspace.scene()
    Swag.require(scene.layout == .Columns3 and scene.dimensions() == {3, 1} and scene.views.count == 1)
    Swag.require(scene.viewInCell(0) == 0 and
                 scene.viewInCell(1) == Swag.U64.Max and
                 scene.viewInCell(2) == Swag.U64.Max)
    state = CommandStateEvent{id: columns}
    Swag.require(workspace.primary.computeSceneCommand(ref state) and state.checked)
    Swag.require(workspace.viewRect(scene, 0).width < workspace.clientRect().width / 2)
}

// Folder / Folder / File is a 3 Columns scene whose second Explorer follows the first.
#test
{
    let folder = Testing.tempFilePath("scope-explorer-explorer-file-", "")
    let nested = Path.combine(folder, "Nested")
    let first  = Path.combine(folder, "Alpha.txt")
    let second = Path.combine(folder, "Beta.txt")
    let inner  = Path.combine(nested, "Gamma.txt")
    expect Directory.create(folder)
    expect Directory.create(nested)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(first, "Alpha")
    discard expect File.writeAllText(second, "Beta")
    discard expect File.writeAllText(inner, "Gamma")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let action = SceneCommands.ExplorerExplorerFile
    Swag.require(workspace.primary.sendComputeCommandStateEvent(action).hidden)
    workspace.openDocument(first)
    openViews(ref host, workspace)
    let scene  = unwrap workspace.scene()
    let reader = workspace.activeDocument()
    Swag.require(not workspace.primary.sendComputeCommandStateEvent(action).hidden)
    Swag.require(workspace.primary.runCommand(action))
    Swag.require(scene.layout == .Columns3 and scene.views.count == 3 and scene.dimensions() == {3, 1})
    Swag.require(scene.linked and scene.links.explorer)
    Swag.require(scene.views[scene.viewInCell(2)].document == reader)
    let left   = unwrap scene.views[scene.viewInCell(0)].document
    let middle = unwrap scene.views[scene.viewInCell(1)].document
    Swag.require(left.isExploring() and middle.isExploring() and workspace.activeDocument() == left)
    let leftExplorer   = unwrap left.explorer
    let middleExplorer = unwrap middle.explorer
    completeExplorer(ref host, leftExplorer)
    completeExplorer(ref host, middleExplorer)
    Swag.require(Path.equals(leftExplorer.listing.path, folder) and Path.equals(middleExplorer.listing.path, folder))
    let explorerSetup = left.sendComputeCommandStateEvent(action)
    Swag.require(not explorerSetup.hidden and explorerSetup.disabled)

    // A folder chosen in the first Explorer is shown by the second one, and no file opens.
    Swag.require(workspace.openLinkedExplorerFolder(left, nested))
    completeExplorer(ref host, middleExplorer)
    Swag.require(Path.equals(middleExplorer.listing.path, nested) and Path.equals(leftExplorer.listing.path, folder))
    Swag.require(not workspace.openLinkedExplorerFolder(middle, folder))
    Swag.require(Path.equals(workspace.linkedFollowingFolder(left), nested))

    // A file chosen in either Explorer opens in the third cell, skipping the second Explorer.
    Swag.require(workspace.openLinkedExplorerFile(left, second))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, second) and scene.views.count == 3)
    Swag.require(workspace.openLinkedExplorerFile(middle, inner))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, inner) and scene.views[scene.viewInCell(2)].document == reader)
    Swag.require(workspace.scenes.count == 1)
}

// A lone Explorer opens its linked pane from its header, and the same button gives the tab back.
#test
{
    let folder = Testing.tempFilePath("scope-explorer-pane-", "")
    let first  = Path.combine(folder, "Alpha.txt")
    expect Directory.create(folder)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(first, "Alpha")
    discard expect File.writeAllText(Path.combine(folder, "Beta.txt"), "Beta")
    discard expect File.writeAllText(Path.combine(folder, "Gamma.txt"), "Gamma")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    let explorer = unwrap workspace.primary.explorer
    completeExplorer(ref host, explorer)
    explorer.layoutTools()

    let closed = workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerPane)
    Swag.require(not closed.hidden and not closed.checked)
    Swag.require(explorer.moreButton.isLocallyVisible())

    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerPane))
    let scene = unwrap workspace.scene()
    Swag.require(scene.cellCount() == 2 and scene.linked and scene.links.explorer)
    Swag.require(workspace.explorerPaneOpen(workspace.primary))
    Swag.require(workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerPane).checked)
    let content = unwrap scene.views[1].document
    Swag.require(content.home.isVisible() and content.home.isVacant())
    Swag.require(content.home.empty!.openButton.isVisible() and content.home.empty.exploreButton.isVisible())

    // A file chosen in the Explorer reaches the pane.
    explorer.setMode(.Details)
    var point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * 0.5})
    host.surface.surfaceToScreen(ref point)
    host.doubleClick(point)
    completeQueuedViewerFile(ref host, content)
    Swag.require(content.currentFile == first)

    // The Explorer marks the file the pane shows, and the pane's link returns focus to it.
    Swag.require(Path.equals(workspace.linkedContentFile(workspace.primary), first))
    for ref entry in explorer.entries
    {
        Swag.require(explorer.isLinkedEntry(entry) == Path.equals(entry.path, first))
    }

    content.refreshPaneBar()
    let link = unwrap content.readingLine.link
    Swag.require(link.isLocallyVisible())
    Swag.require(Utf8.contains(link.toolTip, appStrings().scene_SourceLeft))
    workspace.selectView(1)
    Swag.require(workspace.focusLinkedExplorer(content))
    Swag.require(workspace.activeDocument() == workspace.primary and explorer.isAncestorOf(workspace.primary.focusedWindow()))

    // The pane follows the descending Explorer order and stops at both ends.
    explorer.sortBy(0, true)
    workspace.selectView(1)
    Swag.require(content.sendComputeCommandStateEvent(ViewerCommands.NextFile).disabled)
    content.sendCommandEvent(ViewerCommands.NextFile)
    Swag.require(content.currentFile == first and not content.hasFileRequest())
    for name in ["Beta.txt", "Gamma.txt"]
    {
        content.sendCommandEvent(ViewerCommands.PreviousFile)
        completeQueuedViewerFile(ref host, content)
        Swag.require(Path.fileName(content.currentFile) == name)
        Swag.require(Path.fileName(explorer.entries[explorer.selected].path) == name)
        Swag.require(workspace.activeDocument() == content)
    }

    Swag.require(content.sendComputeCommandStateEvent(ViewerCommands.PreviousFile).disabled)
    host.shortcut(.W, .Control)
    completeViewerClosing(ref host, content)
    Swag.require(scene.views[1].document == content and workspace.explorerPaneOpen(workspace.primary))
    Swag.require(content.currentFile.isEmpty() and content.home.isVisible() and content.home.isVacant())
    Swag.require(content.home.empty.openButton.isVisible() and content.home.empty.exploreButton.isVisible())
    Swag.require(workspace.linkedContentFile(workspace.primary).count == 0)
    workspace.selectView(0)
    point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * 0.5})
    host.surface.surfaceToScreen(ref point)
    host.doubleClick(point)
    completeQueuedViewerFile(ref host, content)
    Swag.require(Path.fileName(content.currentFile) == "Gamma.txt")
    Swag.require(workspace.focusLinkedExplorer(content))
    let open = workspace.primary.sendComputeCommandStateEvent(SceneCommands.ExplorerPane)
    Swag.require(not open.hidden and open.checked)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerPane))
    let alone = unwrap workspace.scene()
    Swag.require(alone.cellCount() == 1 and alone.views.count == 1 and not alone.linked)
    Swag.require(workspace.primary.isExploring() and not workspace.explorerPaneOpen(workspace.primary))
}

// The viewer keeps its file while the same action opens and closes an Explorer on its left.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()

    let first  = expect Path.absolute(scopeTestFixturePath("txt/sample.txt"))
    let folder = unwrap Path.directoryName(first)
    workspace.openDocument(first)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let viewer   = workspace.activeDocument()
    let instance = viewer.currentView
    Swag.require(viewer.paneBar.more.isLocallyVisible())

    Swag.require(viewer.runCommand(SceneCommands.ExplorerPane))
    host.pump()
    Swag.require(workspace.scene() == scene and scene.layout == .SideBySide and scene.views.count == 2)
    Swag.require(scene.linked and scene.links.explorer and workspace.activeDocument() == viewer)
    Swag.require(scene.views[scene.viewInCell(1)].document == viewer and viewer.currentView == instance)
    let explorerDocument = unwrap scene.views[scene.viewInCell(0)].document
    let explorer         = unwrap explorerDocument.explorer
    completeExplorer(ref host, explorer)
    Swag.require(Path.equals(explorer.listing.path, folder))
    let viewerIcon   = viewer.sendComputeCommandStateEvent(SceneCommands.ExplorerPane).icon
    let explorerIcon = explorerDocument.sendComputeCommandStateEvent(SceneCommands.ExplorerPane).icon
    Swag.require(viewerIcon.isValid() and viewerIcon.index == cast(s32, ViewerIcons.LinkedExplorer))
    Swag.require(explorerIcon.isValid() and explorerIcon.index == cast(s32, ViewerIcons.LinkedViewer))
    Swag.require(viewer.sendComputeCommandStateEvent(SceneCommands.ExplorerPane).icon.index == viewerIcon.index)
    Swag.require(explorerDocument.sendComputeCommandStateEvent(SceneCommands.ExplorerPane).icon.index == explorerIcon.index)
    Swag.require(Path.equals(workspace.linkedContentFile(explorerDocument), first))

    explorer.setMode(.Details)
    let second = Path.combine(folder, "comprehensive.txt")
    var row    = Swag.U64.Max
    for slot, index in explorer.shown where Path.equals(explorer.entries[slot].path, second)
    {
        row = index
        break
    }

    Swag.require(row < explorer.shown.count)
    var point = explorer.list.listView.localToSurface(Math.Point{30, explorer.list.lineHeight() * (cast(f32, row) + 0.5)})
    host.surface.surfaceToScreen(ref point)
    host.doubleClick(point)
    completeQueuedViewerFile(ref host, viewer)
    Swag.require(Path.equals(viewer.currentFile, second))

    workspace.selectView(scene.viewInCell(1))
    Swag.require(viewer.runCommand(SceneCommands.ExplorerPane))
    host.pump()
    Swag.require(workspace.scene() == scene and scene.layout == .Single and scene.views.count == 1)
    Swag.require(not scene.linked and not scene.links.explorer and workspace.activeDocument() == viewer)
    Swag.require(Path.equals(viewer.currentFile, second) and not viewer.sendComputeCommandStateEvent(SceneCommands.ExplorerPane).checked)
}

// A link names the pane it follows: swapping the panes keeps it, and closing a pane in the middle
// of a chain hands its followers to what it was following.
#test
{
    let folder = Testing.tempFilePath("scope-link-identity-", "")
    let nested = Path.combine(folder, "Nested")
    let inner  = Path.combine(nested, "Inner.txt")
    expect Directory.create(nested, recurse: true)
    defer catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(inner, "Inner")

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.primary.openExplorer(folder)
    completeExplorer(ref host, unwrap workspace.primary.explorer)
    Swag.require(workspace.openExplorerSetup(explorers: 2))
    let scene  = unwrap workspace.scene()
    let left   = unwrap scene.views[scene.viewInCell(0)].document
    let middle = unwrap scene.views[scene.viewInCell(1)].document
    let reader = unwrap scene.views[scene.viewInCell(2)].document
    completeExplorer(ref host, unwrap middle.explorer)

    func followed(scene: *const ViewerScene, document: *ViewerWindow)->maybe *ViewerWindow
    {
        let source = scene.sourceOf(scene.viewIndex(document))
        return source == Swag.U64.Max ? null : scene.views[source].document
    }

    Swag.require(followed(scene, left) == null and
                 followed(scene, middle) == left and
                 followed(scene, reader) == middle)

    // Swapping the cells of the two Explorers changes no link.
    workspace.selectView(scene.viewIndex(left))
    Swag.require(workspace.moveView(.Right, swap: true))
    Swag.require(scene.cellOf(scene.viewIndex(left)) == 1)
    Swag.require(followed(scene, middle) == left and followed(scene, reader) == middle)

    // The reader takes the place of the Explorer that leaves the chain.
    workspace.closeView(scene.viewIndex(middle))
    Swag.require(followed(scene, reader) == left)
    Swag.require(workspace.openLinkedExplorerFile(left, inner))
    completeQueuedViewerFile(ref host, reader)
    Swag.require(Path.equals(reader.currentFile, inner))
}
