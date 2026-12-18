#global private

using Core, Gui

// Filter a linked listing while reading, then resume at an eligible row through native input.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let workspace = unwrap journey.window.workspace
    let notes     = journey.copyData("md/sample.md", "Library/01-Notes.md")
    let report    = journey.copyData("txt/comprehensive.txt", "Library/02-Report.txt")
    let appendix  = journey.copyData("txt/sample.txt", "Library/03-Appendix.txt")
    discard journey.copyData("png/appicon.png", "Library/04-Picture.png")
    workspace.openScene([unwrap Path.directoryName(notes), notes], .SideBySide, manual: true)
    let scene  = unwrap workspace.scene()
    let source = unwrap scene.views[0].document
    let reader = unwrap scene.views[1].document
    journey.waitForFile(notes, reader)
    journey.waitFor("linked folder ready", func|source|()->bool => source.isExploring() and not source.explorer!.load.started and source.explorer!.shown.count == 4)
    let explorer = unwrap source.explorer
    explorer.setMode(.Details)
    workspace.setSceneLink(MediaCommands.Explorer, true)
    workspace.selectView(1)
    let steps = reader.readingLine.fileSteps
    Swag.require(steps.ordinal.text() == "1 / 4" and not steps.previous.isEnabled() and steps.next.isEnabled())

    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)
    workspace.selectView(0)
    input.click(explorer.searchButton)
    input.shortcut(.T, .None)
    input.shortcut(.X, .None)
    input.shortcut(.T, .None)
    journey.waitFor("only the two text files remain", func|explorer|()->bool => explorer.filter.text() == "txt" and explorer.shown.count == 2)

    workspace.selectView(1)
    reader.viewerFocusTarget()?.setFocus()
    Swag.require(not steps.previous.isEnabled() and not steps.next.isEnabled())
    input.shortcut(.F8, .None)
    input.shortcut(.F8, .Shift)
    Swag.require(reader.currentFile == notes and not reader.hasFileRequest())

    workspace.selectView(0)
    let list  = explorer.list.listView
    var point = list.localToSurface(explorer.list.cellTextRect(0, 0).center())
    input.moveTo(list, point)
    journey.surface.surfaceToScreen(ref point)
    input.clickDesktopPoint(point)
    input.shortcut(.Return, .None)
    journey.waitForFile(report, reader)
    Swag.require(workspace.activeDocument() == source)

    workspace.selectView(1)
    Swag.require(steps.ordinal.text() == "1 / 2" and steps.next.isEnabled())
    input.shortcut(.F, .Control)
    journey.waitFor("focus in the reader search field", func|reader|()->bool => reader.searchBox.hasFocus())
    input.shortcut(.F8, .None)
    Swag.require(reader.searchBox.hasFocus() and reader.currentFile == report and not reader.hasFileRequest())
    reader.hideSearch()

    reader.lens.open(">scope.nextFile")
    input.shortcut(.F8, .None)
    Swag.require(reader.lens.isOpen() and reader.currentFile == report and not reader.hasFileRequest())
    input.shortcut(.Return, .None)
    journey.waitForFile(appendix, reader)
    Swag.require(workspace.activeDocument() == reader and not reader.lens.isOpen())
    Swag.require(explorer.selected < explorer.entries.count and Path.equals(explorer.entries[explorer.selected].path, appendix))
    Swag.require(steps.ordinal.text() == "2 / 2" and steps.previous.isEnabled() and not steps.next.isEnabled())
    input.click(steps.previous)
    journey.waitForFile(report, reader)
    let focus = reader.focusedWindow()
    Swag.require(focus and (focus == reader or reader.isAncestorOf(focus)))
    Swag.require(workspace.activeDocument() == reader and Path.equals(explorer.entries[explorer.selected].path, report))
}
