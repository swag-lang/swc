#global private

using Core, Gui

#test
{
    var host: Testing.HeadlessHost
    let image   = expect Path.absolute(scopeTestFixturePath("png/title.png"))
    let second  = expect Path.absolute(scopeTestFixturePath("png/sample.png"))
    let window  = openFramedViewerWindow(ref host, image, false)
    let picture = String.from(window.recentViewerKey())
    Swag.require(picture.count and window.viewerRecent.count == 1)

    window.queueFile(second)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.viewerRecent.count == 2 and window.viewerRecent[0].path == second)
    Swag.require(window.runCommand(ViewerCommands.ChooseViewer, "hex"))
    Swag.require(window.recentViewerKey() == "hex" and window.viewerRecent.count == 3)
    Swag.require(not window.canOpenViewerRecent(image) and window.canOpenViewerRecent(second))

    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    let pane = unwrap window.recentPanel
    Swag.require(pane.panel.isLocallyVisible() and pane.paths.count == 1 and pane.paths[0] == second)
    pane.filter.setText("unmatched")
    Swag.require(pane.paths.isEmpty())
    pane.filter.setText("")
    Swag.require(pane.paths.count == 1)

    Swag.require(window.runWindowCommand(ViewerCommands.OpenViewerRecent, ["path:", second.toString()]))
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == second and window.recentViewerKey() == "hex")
    Swag.require(window.viewerRecent.count == 3 and window.recentPanel == null)

    host.clickModalButtonWhenShown(Dialog.BtnYes)
    Swag.require(window.runCommand(ViewerCommands.ClearViewerRecent))
    Swag.require(window.viewerRecent.count == 2 and window.viewerRecent[0].viewer == picture)
    window.clearRecent()
    Swag.require(window.viewerRecent.isEmpty() and window.recent.isEmpty())
}

#test
{
    let root = Testing.tempFilePath("scope-viewer-recents-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let path = Path.combine(root, "sensitive-title.txt")
    discard expect File.writeAllText(path, "Viewer history privacy")
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, false)

    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, path, true)
    window.recent.clear()
    window.recentOpened.clear()
    window.folderHistory.clear()
    Swag.require(window.viewerRecent.count == 1 and not window.keepViewerRecent)
    Swag.require(not Utf8.contains(saveViewerState(window), "sensitive-title.txt"))
    Swag.require(window.runWindowCommand(ViewerCommands.KeepViewerRecent, ["enabled:", "true"]))
    Swag.require(window.runWindowCommand(ViewerCommands.KeepViewerRecent, ["enabled:", "true"]))
    Swag.require(window.keepViewerRecent and Utf8.contains(saveViewerState(window), "sensitive-title.txt"))

    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    let pane = unwrap window.recentPanel
    Swag.require(pane.paths.count == 1)
    publisher.setPrivateMode(true)
    host.fireTimer(window.privacyTimer)
    Swag.require(window.viewerRecent.isEmpty())
    Swag.require(not Utf8.contains(saveViewerState(window), "sensitive-title.txt"))
    Swag.require(pane.paths.isEmpty() and not pane.filter.isLocallyVisible())

    var page: OptionSheet.Page
    let paths = window.viewerRecentMenuPaths()
    window.describeWindowMenu(ref page, paths.toSlice())
    for ref row in page.rows
    {
        Swag.require(row.label != appStrings().cmd_ViewerRecent and
                     not Utf8.contains(row.label.text, "sensitive-title"))
    }
}

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true)
    defer host.shutdown()

    let first  = expect Path.absolute(scopeTestFixturePath("png/title.png"))
    let second = expect Path.absolute(scopeTestFixturePath("png/sample.png"))
    workspace.openDocument(first)
    openViews(ref host, workspace)
    workspace.openDocument(second, newTab: true)
    openViews(ref host, workspace)

    let window = workspace.activeDocument()
    Swag.require(workspace.scenes.count == 2 and window.historyWindow().viewerRecent.count == 2)
    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    let pane = unwrap window.recentPanel
    Swag.require(pane.paths.count == 2 and pane.paths[0] == second and pane.paths[1] == first)
}

#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("png/title.png"), false)
    let button = window.windowMenuCaptionButton
    Swag.require(button.isLocallyVisible())

    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    let pane   = unwrap window.recentPanel
    let frame  = pane.panel.surfaceRect()
    let anchor = button.surfaceRect()
    Swag.require(pane.panel.anchor == .None)
    // Centred under the window menu, unless the edge of the window holds it back.
    let edge = window.surfaceRect().right()
    Swag.require(Math.abs(frame.horzCenter() - anchor.horzCenter()) < 1 or
                 frame.right() <= edge and frame.horzCenter() < anchor.horzCenter() and edge - frame.right() <= 16,
                 Format.toString("panel %, button %, window %", frame, anchor, edge))
    Swag.require(Math.abs(frame.y - anchor.bottom() - window.themeMetrics().menuPopup_AnchorGap) < 1)

    host.keyPress(.Escape)
    Swag.require(window.recentPanel == null)

    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    Swag.require(window.recentPanel != null)
    host.clickWnd(window.documentPanel)
    Swag.require(window.recentPanel == null)

    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    Swag.require(window.recentPanel != null)
    let list     = window.recentPanel.list
    let viewport = list.listView.surfaceRect()
    var row      = Math.Point{viewport.horzCenter(), viewport.y + list.lineHeight() * 0.5}
    host.surface.surfaceToScreen(ref row)
    let request = window.fileRequest
    host.click(row)
    Swag.require(window.recentPanel == null and window.fileRequest == request + 1)
    completeQueuedViewerFile(ref host, window)
}

// Opening the caption over empty history still allows theme and language changes in place.
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("png/title.png"), false)
    defer host.shutdown()
    discard catch window.appearanceButton.setAppearanceLanguage(ReferenceLanguage)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    let button = window.windowMenuCaptionButton
    window.viewerRecent.clear()
    Swag.require(window.runCommand(ViewerCommands.ViewerRecent))
    Swag.require(window.recentPanel and window.recentPanel.paths.isEmpty())

    var inspected: bool
    host.app.sigFrame += func|host = ref host, window, ref inspected|(_)
    {
        if let sheet = host.capturedOptionSheet() where not inspected
        {
            inspected = true
            Swag.require(not window.recentPanel and sheet.depth() == 1)
            var segments: u32
            for ref row in sheet.page.rows
            {
                if row.kind == .Segments
                {
                    segments += 1
                }

                Swag.require(row.label != appStrings().ui_RecentViewerEmpty and row.label != appStrings().cmd_ClearViewerRecent)
            }

            Swag.require(segments == 2)
            host.keyPress(.Home)
            host.keyPress(.Right)
            Swag.require(window.appearanceButton.appearanceTheme == .Light and host.capturedOptionSheet() == sheet)
            host.keyPress(.Down)
            host.keyPress(.Right)
            Swag.require(window.appearanceButton.language == "fr" and sheet.depth() == 1)
            sheet.close()
        }
    }

    host.clickWnd(button)
    host.app.sigFrame.clear()
    Swag.require(inspected)
    host.activateOptionRowWhenShown(appStrings().cmd_ViewerRecent)
    host.clickWnd(button)
    Swag.require(host.autoHandled and window.recentPanel and window.recentPanel.paths.isEmpty())

    let other = expect Path.absolute(scopeTestFixturePath("png/sample.png"))
    window.rememberViewerRecent(other, window.recentViewerKey())
    let request = window.fileRequest
    host.activateOptionRowWhenShown("sample.png")
    host.clickWnd(button)
    host.pumpPostedEvents()
    Swag.require(host.autoHandled and not window.recentPanel and window.fileRequest == request + 1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.equals(window.currentFile, other))
}

// View As offers the choices for a document opened without going through a folder.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("cpp/sample.cpp"), false)
    Swag.require(not window.explorer and window.choices.count > 1)
    host.clickPopupMenuItemWhenShown("scope.viewer.choice.1")
    Swag.require(window.runCommand(ViewerCommands.ViewAs))
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.activeChoiceIndex == 1)
}
