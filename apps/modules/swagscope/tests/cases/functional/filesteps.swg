#global private

using Core, Gui, Pixel

func assertSteps(window: *ViewerWindow, previous, next: bool)
{
    let steps = window.readingLine.fileSteps
    Swag.require(steps.previous.isEnabled() == previous and steps.next.isEnabled() == next)
    let before = window.sendComputeCommandStateEvent(ViewerCommands.PreviousFile)
    let after  = window.sendComputeCommandStateEvent(ViewerCommands.NextFile)
    Swag.require(before.disabled != previous and after.disabled != next)
}

func selectedPath(explorer: *Explorer)->string
{
    Swag.require(explorer.selected < explorer.entries.count)
    return explorer.entries[explorer.selected].path
}

// Reaching a second digit keeps both hit targets in place, even when the file kind changes.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first = fileStepText(folder, "00-Notes.txt", "Notes")
    for index in 9
    {
        discard fileStepText(folder, Format.toString("10-%.txt", index), "Notes")
    }

    let last   = fileStepText(folder, "20-Table.csv", "Item,Count\nPaper,2\n")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    defer host.shutdown()
    let steps = window.readingLine.fileSteps
    let left  = steps.previous.surfaceRect()
    let right = steps.next.surfaceRect()
    Swag.require(steps.ordinal.text() == "1/11")

    window.queueFile(last)
    completeQueuedViewerFile(ref host, window)
    host.settleAnimations(window, 8)
    Swag.require(steps.ordinal.text() == "11/11")
    Swag.require(steps.previous.surfaceRect() == left and steps.next.surfaceRect() == right)
    Swag.require(steps.previous.flags.has(.IconOnly) and steps.next.flags.has(.IconOnly))
}

// Endpoints, pointer, actual key dispatch, lens catalog and the MCP adapter use the same order.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = fileStepText(folder, "01-Notes.txt", "The first document.\n")
    let middle = fileStepText(folder, "02-Table.csv", "Item,Count\nPaper,2\n")
    let last   = fileStepText(folder, "03-Index.md", "# Index\n")
    expect Directory.create(Path.combine(folder, "04-Folder"))

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    defer host.shutdown()
    assertSteps(window, false, true)
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "1/3")
    Swag.require(window.keyShortcut(.Shift, .F8) == ViewerCommands.PreviousFile)
    Swag.require(window.keyShortcut(.None, .F8) == ViewerCommands.NextFile)

    let disabled = expect window.lens.runMcpCommand(#raw """{"name":"scope.previousFile"}""")
    Swag.require(not Utf8.contains(disabled, "queued"))
    host.pumpPostedEvents()
    Swag.require(not window.hasFileRequest())

    let steps = window.readingLine.fileSteps
    Swag.require(steps.isVisible(), "File-step group should be visible")
    let source = Accessibility.source(steps)
    Swag.require(source != null, "File-step group should be an accessible source")
    let nodes = source.snapshot()
    Swag.require(nodes.count == 3 and nodes[0].name == "File 1 of 3")
    Swag.require(nodes[1].name == "Previous File" and nodes[1].state.has(.Unavailable))
    Swag.require(nodes[2].name == "Next File" and nodes[2].actions.has(.Invoke))
    Swag.require(steps.previous.flags.has(.IconOnly) and steps.next.flags.has(.IconOnly))
    Swag.require(steps.next.toolTipShortcut == "F8")

    host.keyPress(.Tab)
    Swag.require(window.focusedWindow() != steps.previous)
    host.click(steps.next.surfaceRect().center())
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == middle)
    assertSteps(window, true, true)

    window.lens.open(">scope.nextFile")
    Swag.require(window.lens.chosenEntry() != null, "Next File should be offered in the lens")
    let row = unwrap window.lens.chosenEntry()
    Swag.require(row.commandId() == ViewerCommands.NextFile and not row.disabled)
    host.keyPress(.Return)
    host.pumpPostedEvents()
    Swag.require(window.desiredFile() == last, "The lens should queue the same next file")
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == last)
    assertSteps(window, true, false)

    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.F8, .Shift)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == middle)

    let queued = expect window.lens.runMcpCommand(#raw """{"name":"scope.previousFile"}""")
    Swag.require(Utf8.contains(queued, "queued"))
    host.pumpPostedEvents()
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == first)
}

// The active field keeps F8, and a singleton or active comparison has no file neighbors.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first     = fileStepText(folder, "A.txt", "First")
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(first)
    let window = workspace.activeDocument()
    completeQueuedViewerFile(ref host, window)
    assertSteps(window, false, false)
    Swag.require(not window.readingLine.fileSteps.isLocallyVisible(),
                 "A single file has no previous or next file controls")

    let second = fileStepText(folder, "B.txt", "Second")
    window.queueFile(first)
    completeQueuedViewerFile(ref host, window)
    assertSteps(window, false, true)
    window.showSearch()
    window.searchBox.setFocus()
    host.keyPress(.F8)
    Swag.require(not window.hasFileRequest() and window.currentFile == first)

    workspace.openScene([first, second], .SideBySide, compare: true)
    openViews(ref host, workspace)
    let compared = workspace.activeDocument()
    assertSteps(compared, false, false)
    Swag.require(not compared.readingLine.fileSteps.isLocallyVisible())
}

// Repeat during classification and during a staged view. Only the winning file is published.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = fileStepText(folder, "01.txt", "First document")
    let second = fileStepFixture(folder, "02.pdf", "pdf/sample.pdf")
    let third  = fileStepText(folder, "03.txt", "Third document")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    defer host.shutdown()
    let shown = window.currentView
    let info  = String.from(window.readingLine.details.text())
    window.navigate(1)
    window.continueStartup()
    Swag.require(window.choiceLoad.started and window.desiredFile() == second)
    window.navigate(1)
    Swag.require(window.desiredFile() == third)
    window.navigate(-1)
    Swag.require(window.desiredFile() == second and window.currentFile == first and window.currentView == shown)
    expireViewerLoadingDelay(window)
    Swag.require(Utf8.contains(window.loadingOverlay.label.text(), "02.pdf"))
    Swag.require(window.readingLine.details.text() == info and window.readingLine.fileSteps.ordinal.text() == "1/3")

    completeViewerWindowClassification(ref host, window)
    if window.openingRequest
    {
        Swag.require(window.currentFile == first and window.currentView == shown)
        Swag.require(window.recent.count == 1)
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == second and window.recent.count == 2 and not window.recent.contains(third))
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "2/3")
    window.navigate(1)
    let revision = window.fileRequest
    window.closeFile()
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.fileRequest != revision and
                 window.currentView == null and
                 not window.recent.contains(third))
}

// A disappeared target is still a position in the cached order. A fresh browse re-enumerates.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = fileStepText(folder, "A.txt", "A")
    let absent = fileStepText(folder, "B.txt", "B")
    let last   = fileStepText(folder, "C.txt", "C")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, true)
    defer host.shutdown()
    expect File.delete(absent)
    window.navigate(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == absent and window.currentView is ViewerErrorView)
    Swag.require(window.instances[window.activeChoiceIndex].failureReason == appStrings().ui_FailureNotFound)
    Swag.require(not window.recent.contains(absent))
    assertSteps(window, true, true)
    window.navigate(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == last and window.readingLine.fileSteps.ordinal.text() == "3/3")
    window.openFile(first)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "1/2")
}

// A linked filter is authoritative. The next accepted request keeps its identity across a sort.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first     = fileStepText(folder, "01-Notes.txt", "Notes")
    let other     = fileStepText(folder, "02-Paper.md", "# Paper")
    let last      = fileStepText(folder, "03-More.txt", "More")
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([folder, first], .SideBySide)
    openViews(ref host, workspace)
    let scene    = unwrap workspace.scene()
    let source   = unwrap scene.views[0].document
    let reader   = unwrap scene.views[1].document
    let explorer = unwrap source.explorer
    completeExplorer(ref host, explorer)
    workspace.setSceneLink(MediaCommands.Explorer, true)
    workspace.selectView(1)
    assertSteps(reader, false, true)

    reader.navigate(1)
    Swag.require(reader.desiredFile() == other)
    explorer.sortBy(0, true)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.currentFile == other and selectedPath(explorer) == other)
    Swag.require(workspace.activeDocument() == reader)

    explorer.filter.setText("txt")
    explorer.fill()
    assertSteps(reader, false, false)
    Swag.require(reader.fileSequence().cursor == Swag.U64.Max)
    explorer.filter.setText("")
    explorer.fill()
    reader.navigate(-1)
    workspace.selectView(0)
    completeQueuedViewerFile(ref host, reader)
    Swag.require(reader.currentFile == last and selectedPath(explorer) == last)
    Swag.require(workspace.activeDocument() == source)
    assertSteps(reader, false, false)
}

// The in-place listing retains its projection, even for paths under different child directories.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let sub = Path.combine(folder, "Nested")
    expect Directory.create(sub)
    let first = fileStepText(folder, "01.txt", "First")
    let skip  = fileStepText(folder, "02.md", "Filtered")
    let last  = fileStepText(sub, "03.txt", "Last")
    var host: Testing.HeadlessHost
    host.setup(920, 590)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)

    // The listing also accepts a published result whose parent is below the listing root.
    explorer.entries.add({path: last, name: "03.txt"})
    explorer.filter.setText("txt")
    explorer.fill()
    explorer.revealReader(first)
    explorer.activate(explorer.selected)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == first and not window.isExploring())
    Swag.require(window.fileSequence().files.count == 2)
    window.navigate(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == last and not window.recent.contains(skip))
    window.closeFile()
    completeViewerRetirement(ref host, window)
    Swag.require(window.isExploring() and selectedPath(explorer) == last and explorer.filter.text() == "txt")
}

// Archived members are stepped by their names in the archive and extracted by Explorer.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let archive = Path.combine(folder, "Documents.zip")
    var members: [3] ZipFixtureEntry
    for name, index in ["A.txt", "B.md", "C.txt"]
    {
        members[index].name = name
        members[index].plain.add("Notes from the archive.")
        members[index].packed = members[index].plain
    }

    expect File.writeAllBytes(archive, buildZipEntries(members).toSlice())
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, archive, false)
    defer host.shutdown()
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    openArchiveMember(ref host, explorer, 0)
    completeQueuedViewerFile(ref host, window)
    let original = String.from(window.currentFile)
    Swag.require(Utf8.endsWith(window.logicalFile(), "/A.txt"))
    window.navigate(1)
    Swag.require(Utf8.endsWith(window.desiredFile(), "/B.md"))
    window.navigate(1)
    Swag.require(Utf8.endsWith(window.desiredFile(), "/C.txt"))
    for _ in 24 where window.hasFileRequest()
    {
        Swag.drainWork()
        host.pump()
        completeQueuedViewerFile(ref host, window)
    }

    Swag.require(window.currentFile != original and Utf8.endsWith(window.logicalFile(), "/C.txt"))
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "3/3")
    Swag.require(window.recent.count == 1 and window.recent[0] == archive)
    window.closeFile()
    completeViewerRetirement(ref host, window)
    Swag.require(window.isExploring() and selectedPath(explorer) == "C.txt")
}

// Stepping among identically named entries uses their record positions.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let archive = Path.combine(folder, "Duplicates.zip")
    var members: [2] ZipFixtureEntry
    for data, index in ["One", "Two"]
    {
        members[index].name = "Note.txt"
        members[index].plain.add(data)
        members[index].packed = members[index].plain
    }

    expect File.writeAllBytes(archive, buildZipEntries(members).toSlice())
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, archive, false)
    defer host.shutdown()
    let listing = unwrap window.explorer
    completeExplorer(ref host, listing)
    openArchiveMember(ref host, listing, listing.shown[0])
    completeQueuedViewerFile(ref host, window)
    let original = expect File.readAllText(window.currentFile)
    Swag.require(window.fileSequence().displayed == 0)
    window.navigate(1)
    completeArchiveMemberOpen(ref host, listing)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.fileSequence().displayed == 1 and not window.fileSequence().canStep(1))
    Swag.require((expect File.readAllText(window.currentFile)) != original)
}

// Archive listings use the same linked cell as native Explorer, including drops and file steps.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let neighbor = fileStepText(folder, "Neighbor.txt", "Neighbor")
    let archive  = Path.combine(folder, "Documents.zip")
    var members: [2] ZipFixtureEntry
    for name, index in ["A.txt", "B.txt"]
    {
        members[index].name = name
        members[index].plain.add(name)
        members[index].packed = members[index].plain
    }

    expect File.writeAllBytes(archive, buildZipEntries(members).toSlice())
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let left = workspace.primary
    left.openExplorer(folder)
    completeExplorer(ref host, unwrap left.explorer)
    Swag.require(workspace.toggleExplorerPane(left))
    let scene   = unwrap workspace.scene()
    let right   = unwrap scene.views[scene.viewInCell(1)].document
    let listing = left.explorer
    listing.revealReader(archive)
    listing.activate(listing.selected)
    completeQueuedViewerFile(ref host, right)
    let rightExplorer = unwrap right.explorer
    completeExplorer(ref host, rightExplorer)
    Swag.require(left.isExploring() and
                 right.isExploring() and
                 rightExplorer.listing.isArchive and
                 right.linkedFileSource == left)
    workspace.selectView(scene.viewInCell(1))
    rightExplorer.activate(rightExplorer.shown[0])
    completeArchiveMemberOpen(ref host, rightExplorer)
    completeQueuedViewerFile(ref host, right)
    Swag.require(right.fileSequence().canStep(1))
    right.navigate(1)
    completeArchiveMemberOpen(ref host, rightExplorer)
    completeQueuedViewerFile(ref host, right)
    Swag.require(Utf8.endsWith(right.logicalFile(), "/B.txt") and left.isExploring())
    Swag.require(host.dropFilesOnWnd(right, [neighbor.toString()]) == .Copy)
    completeQueuedViewerFile(ref host, right)
    Swag.require(right.linkedFileSource == left and right.currentFile == neighbor)

    Swag.require(workspace.toggleExplorerPane(left))
    left.openExplorer(archive)
    completeExplorer(ref host, listing)
    Swag.require(workspace.toggleExplorerPane(left))
    let destination = unwrap scene.views[scene.viewInCell(1)].document
    listing.activate(listing.shown[0])
    let replay = unwrap destination.explorer
    completeExplorer(ref host, replay)
    completeArchiveMemberOpen(ref host, replay)
    completeQueuedViewerFile(ref host, destination)
    Swag.require(left.isExploring() and not destination.isExploring() and destination.linkedFileSource == left)
    workspace.selectView(scene.viewInCell(1))
    destination.navigate(1)
    completeArchiveMemberOpen(ref host, replay)
    completeQueuedViewerFile(ref host, destination)
    Swag.require(Utf8.endsWith(destination.logicalFile(), "/B.txt"))

    var data: DragData
    data.addContent(String.from("A.txt"), "A.txt")
    listing.draggingFile = true
    listing.dragEntry    = listing.shown[0]
    listing.dragListing  = listing.listingRevision
    var drop = DragDropEvent{kind: .Drop, data: ref data, surfacePos: destination.surfaceRect().center(), allowed: .Copy}
    Swag.require(workspace.dropFiles(ref drop) and drop.effect == .Copy)
    listing.draggingFile = false
    listing.dragEntry    = Swag.U64.Max
    completeArchiveMemberOpen(ref host, replay)
    completeQueuedViewerFile(ref host, destination)
    Swag.require(destination.linkedFileSource == left and Utf8.endsWith(destination.logicalFile(), "/A.txt"))
}

struct DelayedFileView
{
    using wnd: Wnd
    retired:   bool
}

func createDelayedFile(host: Viewer.Host)
{
    let view = Wnd.create!{DelayedFileView}(host.contentParent())
    host.attachView(view)
    host.setDetails("Waiting on the first frame")
    host.setLifecycle({
        isLoading: func()->bool
        {
            return true
        },
        needsLoadingOverlay: func()->bool
        {
            return true
        },
        retire: func|view|()->bool
        {
            view.retired = true
            return true
        }})
}

// A cell can be closed while its viewer still waits for the first frame.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let slow      = fileStepText(folder, "A.slow", "Wait for a simulated renderer")
    let other     = fileStepText(folder, "B.txt", "Keep this cell")
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    var delayed = Viewer.Plugin{key: "delayed", staticName: "Delayed", iconAtlas: viewerIcons(),
                                create: ref createDelayedFile, smokeFixture: "txt/comprehensive.txt"}
    delayed.addSelectors(".slow")
    expect workspace.primary.index.register(#move delayed)

    workspace.openScene([slow, other], .SideBySide)
    let document = workspace.primary
    let cross    = document.paneBar.close
    Swag.require(document.pendingFile == slow and document.currentFile.isEmpty())
    Swag.require(cross.isVisible() and document.paneBar.address.breadcrumb.items.back().name == "A.slow")

    completeViewerWindowClassification(ref host, document)
    expireViewerLoadingDelay(document)
    Swag.require(document.currentFile.isEmpty() and document.openingFile.absoluteFileName == slow)
    Swag.require(document.loadingOverlay.isLocallyVisible())
    Swag.require(cross.isVisible() and document.paneBar.address.breadcrumb.items.back().name == "A.slow")

    host.clickWnd(cross)
    let scene = unwrap workspace.scene()
    Swag.require(scene.views.count == 2 and scene.views[0].path.isEmpty() and scene.views[1].path == other)
    Swag.require(not document.hasFileRequest() and not document.recent.contains(slow))
}

// A stale renderer may still report completion or failure after another request is queued.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first   = fileStepText(folder, "A.txt", "Visible document")
    let slow    = fileStepText(folder, "B.slow", "Wait for a simulated renderer")
    let final   = fileStepText(folder, "C.txt", "Winning document")
    var index   = createViewerPluginRegistry()
    var delayed = Viewer.Plugin{key: "delayed", staticName: "Delayed", iconAtlas: viewerIcons(),
                                create: ref createDelayedFile, smokeFixture: "txt/comprehensive.txt"}
    delayed.addSelectors(".slow")
    expect index.register(#move delayed)
    var host: Testing.HeadlessHost
    host.setup(820, 520)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.openFile(first)
    completeQueuedViewerFile(ref host, window)
    let outgoing = window.currentView

    window.navigate(1)
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.currentFile == first and window.desiredFile() == slow and window.currentView == outgoing)
    let staged = assume cast(*DelayedFileView, window.instances[window.activeChoiceIndex].view)
    window.navigate(1)
    reportViewerDetails(staged, "Late readings")
    reportViewerFailure(staged, "Late failure")
    reportViewerLoadingChanged(staged)
    Swag.require(window.currentFile == first and window.currentView == outgoing and window.desiredFile() == final)
    Swag.require(not Utf8.contains(window.readingLine.details.text(), "Late"))
    window.continueStartup()
    Swag.require(staged.retired, "Superseding a staged view must retire it")
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == final and not window.recent.contains(slow))
}

// The ordinal yields in a very narrow reading line. Both buttons keep their hit area and name.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first = fileStepText(folder, "A.txt", "A")
    discard fileStepText(folder, "B.txt", "B")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, true)
    defer host.shutdown()
    let line  = window.readingLine
    let steps = line.fileSteps
    let gap   = line.themeMetrics().action_Gap
    line.resize(Viewer.ReadingCellSize * 2 + gap, ViewerReadingLine.Height)
    line.computeLayout()
    Swag.require(not steps.ordinal.isLocallyVisible())
    Swag.require(steps.next.position.x - steps.previous.position.right() == gap)

    line.resize(Viewer.ReadingCellSize * 2, ViewerReadingLine.Height)
    line.computeLayout()
    Swag.require(not steps.ordinal.isLocallyVisible())
    Swag.require(steps.next.position.width == Viewer.ReadingCellSize and steps.next.position.x == Viewer.ReadingCellSize)
    Swag.require(steps.previous.position.width == Viewer.ReadingCellSize and steps.previous.position.x == 0)
    Swag.require(steps.ordinal.toolTip == "File 1 of 2")
}

// Switching cells leaves each active request and its cursor with the cell that started it.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let otherFolder = Path.combine(folder, "Other")
    expect Directory.create(otherFolder)
    let leftFirst   = fileStepText(folder, "01-Left.txt", "Left one")
    let leftSecond  = fileStepText(folder, "02-Left.txt", "Left two")
    let rightFirst  = fileStepText(otherFolder, "01-Right.txt", "Right one")
    let rightSecond = fileStepText(otherFolder, "02-Right.txt", "Right two")
    let rightThird  = fileStepText(otherFolder, "03-Right.txt", "Right three")
    var host: Testing.HeadlessHost
    let workspace   = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([leftFirst, rightFirst], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let left  = unwrap scene.views[0].document
    let right = unwrap scene.views[1].document

    left.navigate(1)
    workspace.selectView(1)
    right.navigate(1)
    right.navigate(1)
    Swag.require(left.desiredFile() == leftSecond and right.desiredFile() == rightThird)
    completeQueuedViewerFile(ref host, left)
    completeQueuedViewerFile(ref host, right)
    Swag.require(left.currentFile == leftSecond and right.currentFile == rightThird)
    Swag.require(not right.recent.contains(rightSecond) and workspace.activeDocument() == right)
}

// Returning to a committed member restores its page, separately from its file ordinal.
#test
{
    let folder = fileStepTestFolder()
    defer discard catch Directory.delete(folder, recurse: true)
    let first  = fileStepFixture(folder, "A-Reference.pdf", "pdf/openmp-reference.pdf")
    let second = fileStepText(folder, "B-Notes.txt", "Notes")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, first, false)
    defer host.shutdown()
    let pdf = assume cast(*Viewers.PdfDocument.Panel, window.currentView)
    pdf.pdfView.showPage(2)

    window.navigate(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentFile == second and window.resumePoint(first) != null)
    window.navigate(-1)
    completeQueuedViewerFile(ref host, window)
    let resumed = assume cast(*Viewers.PdfDocument.Panel, window.currentView)
    Swag.require(window.currentFile == first and resumed.pdfView.pageIndex == 2)
    Swag.require(window.readingLine.fileSteps.ordinal.text() == "1/2")
}

// Opening an archive member is one wait: the card that names the file keeps its words until it
// leaves, after the document has already arrived.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(scopeTestFixturePath("zip/archive.zip"))
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.navigate(explorer.listing.path, "docs/")
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 1 and explorer.entries[0].name == "readme.txt")

    window.queueArchiveMember(explorer.entries[0].path, explorer.entries[0].archiveIndex, false)
    expireViewerLoadingDelay(window)
    let overlay = window.loadingOverlay
    Swag.require(overlay.isLocallyVisible() and overlay.label.text() == "Opening readme.txt", overlay.label.text())

    let member = goldenTempFile("readme.txt")
    defer discardIsolatedScopeFixture(member)
    discard expect File.writeAllText(member, "Read me\n")
    window.finishArchiveMember(member)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.pendingMember.isEmpty() and window.currentView != null)

    // Opening has no wall-clock bound: restart the shortest showing time before looking at it.
    window.loadingShownSince = Time.monotonicMicroseconds()
    window.updateLoadingIndicator()
    Swag.require(overlay.label.text() == "Opening readme.txt", overlay.label.text())
    expireViewerLoadingLinger(window)
    Swag.require(not overlay.isLocallyVisible())
}

// The arrows of a picture read from an archive walk the pictures of the archive, past its other
// files, and come round like those of a folder.
#test
{
    let title  = expect File.readAllBytes(scopeTestFixturePath("png/title.png"))
    let sample = expect File.readAllBytes(scopeTestFixturePath("png/sample.png"))
    let path   = Testing.tempFilePath("scope-archive-pictures-", ".zip")
    defer discard catch File.delete(path)
    let bytes = storedZipBytes([StoredZipFile{"a.png", title.toSlice()},
                                StoredZipFile{"b.txt", "Not a picture"},
                                StoredZipFile{"c.png", sample.toSlice()},
                                StoredZipFile{"d.png", title.toSlice()}])
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: Testing.HeadlessHost
    host.setup(900, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(path)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)

    func member(window: *ViewerWindow)->string => unwrap Path.fileName(window.committedMember)

    func finish(host: *Testing.HeadlessHost, window: *ViewerWindow)
    {
        host.pumpPostedEvents()
        completeArchiveMemberOpen(host, unwrap window.explorer)
        completeQueuedViewerFile(host, window)
    }

    openArchiveMember(ref host, explorer, 0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(member(window) == "a.png" and window.currentView is Viewers.Picture.Panel)

    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Right)
    finish(ref host, window)
    Swag.require(member(window) == "c.png", window.committedMember)
    window.navigateImage(1)
    finish(ref host, window)
    Swag.require(member(window) == "d.png", window.committedMember)
    window.navigateImage(1)
    finish(ref host, window)
    Swag.require(member(window) == "a.png", window.committedMember)
    window.navigateImage(-1)
    finish(ref host, window)
    Swag.require(member(window) == "d.png", window.committedMember)

    // A folder play mode reads on through the same pictures.
    window.setPlayMode(.Folder)
    Swag.require(window.slideTimer != null)
    Swag.require(reportViewerFinished(unwrap window.currentView) == .Next)
    finish(ref host, window)
    Swag.require(member(window) == "a.png", window.committedMember)
    host.fireTimer(window.slideTimer)
    finish(ref host, window)
    Swag.require(member(window) == "c.png", window.committedMember)

    // The shuffle gives every other picture its turn, then starts a round with another one.
    window.setPlayMode(.Shuffle)
    var seen: Array!{String}
    seen.add(member(window))
    for _ in 2
    {
        Swag.require(window.continueFile(.Shuffle))
        finish(ref host, window)
        Swag.require(not seen.contains(String.from(member(window))) and member(window) != "b.txt")
        seen.add(member(window))
    }

    let last = String.from(member(window))
    Swag.require(window.continueFile(.Shuffle))
    finish(ref host, window)
    Swag.require(member(window) != last.toString())
}
