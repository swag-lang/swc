#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

const WrapSource = "Short notes about the calibration run.\nSecond line of plain words.\n"

// Height of the laid out text after the surface was painted.
func laidOutHeight(host: *Testing.HeadlessHost, editor: *RichEditCtrl)->f32
{
    host.runFrames(2)
    host.paint(ref host.surfaceWnd)
    host.paint(ref host.surfaceWnd)
    return editor.loadedDocumentHeight()
}

// A short text file moved from a wide window into the narrow file cell next to an Explorer keeps
// reading as words: the column is centred on the width the editor really has, not on the width it
// had before the cell was laid out, and the text never collapses to a letter per line.
#test
{
    let fileName = Testing.tempFilePath("scope-wrap-cell-", ".txt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, WrapSource)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1700, height: 400)
    defer host.shutdown()
    workspace.openDocument(fileName)
    openViews(ref host, workspace)
    let alone = assume cast(*PlainText.Panel, workspace.activeDocument().currentView)
    Swag.require(alone.wrapping and laidOutHeight(ref host, alone.editor) > 0)

    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerFile))
    let scene = unwrap workspace.scene()
    openViews(ref host, workspace)
    let view = assume cast(*PlainText.Panel, scene.views[scene.viewInCell(1)].document!.currentView)
    let cell = workspace.gridCellRect(scene, 1)
    Swag.require(cell.width < 1000)
    let wrapped = laidOutHeight(ref host, view.editor)

    // Unwrapped, the text is the height of its logical lines. Wrapped in a cell this wide it holds
    // a few display lines per logical line, never one per letter.
    view.toggleWrap()
    let logical = laidOutHeight(ref host, view.editor)
    Swag.require(logical > 0)
    Swag.require(wrapped <= logical * 3, Format.toString("wrapped % logical % cell %", wrapped, logical, cell.width))
    Swag.require(view.editor.marginLeft <= cell.width * 0.25)
}

// A cell narrower than the column keeps a readable run of text: its insets give way before the
// words are cut into a few letters a line, and the lines follow the width again when it grows.
#test
{
    let fileName = Testing.tempFilePath("scope-wrap-narrow-", ".txt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, WrapSource)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 330, height: 400)
    defer host.shutdown()
    workspace.openScene([fileName, fileName], .SideBySide)
    openViews(ref host, workspace)
    workspace.setLayout(.Columns3)
    let scene = unwrap workspace.scene()
    let view  = assume cast(*PlainText.Panel, scene.views[0].document!.currentView)
    let cell  = workspace.gridCellRect(scene, 0)
    let tight = laidOutHeight(ref host, view.editor)

    // The text keeps at least the minimum run, or the whole cell when the cell is narrower.
    Swag.require(cell.width - view.editor.marginLeft - view.editor.marginRight >= Math.min(Viewer.ColumnMinimum, cell.width))
    view.toggleWrap()
    let logical = laidOutHeight(ref host, view.editor)
    Swag.require(tight <= logical * 6, Format.toString("tight % logical % cell %", tight, logical, cell.width))

    workspace.setLayout(.Stacked)
    view.toggleWrap()
    let roomy = laidOutHeight(ref host, view.editor)
    Swag.require(roomy < tight, Format.toString("roomy % tight %", roomy, tight))
}

// Source text follows the same rule: moved from a wide window into a file cell, it is centred on
// the width the editor has now.
#test
{
    let fileName = Testing.tempFilePath("scope-wrap-code-", ".cpp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "// Short notes about the calibration run.\nint answer() { return 42; }\n")
    let oldWrapping = Code.g_Wrapping
    defer Code.g_Wrapping = oldWrapping

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 1700, height: 400)
    defer host.shutdown()
    workspace.openDocument(fileName)
    openViews(ref host, workspace)
    Swag.require(workspace.primary.runCommand(SceneCommands.ExplorerFile))
    let scene = unwrap workspace.scene()
    openViews(ref host, workspace)
    let view = assume cast(*Code.Panel, scene.views[scene.viewInCell(1)].document!.currentView)
    if not view.wrapping
    {
        view.toggleWrap()
    }

    let cell    = workspace.gridCellRect(scene, 1)
    let wrapped = laidOutHeight(ref host, view.editor)
    view.toggleWrap()
    let logical = laidOutHeight(ref host, view.editor)
    Swag.require(logical > 0)
    Swag.require(wrapped <= logical * 3, Format.toString("wrapped % logical % cell %", wrapped, logical, cell.width))
    Swag.require(view.editor.marginLeft <= cell.width * 0.25)
}

// A reading option aligns equal source columns across rows containing different-width letters.
#test
{
    const Column = 32_u64
    const Source = "    Release         Derived     Year        Owner\n    0.9.0 thru 1.2              1991-1995   CWI\n"
    let fileName = Testing.tempFilePath("scope-fixed-columns-", ".txt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source)

    let previous = PlainText.defaultMonospace()
    defer PlainText.setDefaultMonospace(previous)
    PlainText.setDefaultMonospace(false)
    var host: Testing.HeadlessHost
    host.setup(1000, 520)
    defer host.shutdown()
    let session = openTestViewer(PlainText.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*PlainText.Panel, session.view)
    view.resize(1000, 520)
    view.applyLayout()
    completeTextReads(ref host, view)

    let editor = view.editor
    let first  = editor.cursorFromLogicalPosition(0, Column)
    let second = editor.cursorFromLogicalPosition(1, Column)
    Swag.require(not view.monospace and view.wrapping)
    Swag.require(Math.abs(editor.cursorDisplayPosition(first).x - editor.cursorDisplayPosition(second).x) > 1)
    editor.setSelection(first, editor.cursorFromLogicalPosition(0, Column + 4))
    Swag.require(editor.selectedText() == "Year")

    host.activateOptionRowWhenShown(PlainText.texts().ui_Monospace)
    view.showOptions()
    Swag.require(host.autoHandled and view.monospace and view.wrapping)
    discard host.render(view)
    let heading = editor.cursorDisplayPosition(editor.cursorFromLogicalPosition(0, Column))
    let year    = editor.cursorDisplayPosition(editor.cursorFromLogicalPosition(1, Column))
    Swag.require(Math.abs(heading.x - year.x) < 0.1 and heading.y < year.y)
    Swag.require(editor.selectedText() == "Year")

    var results = Testing.lensResults("monospace")
    var entries = Viewer.LensEntries.create(ref results, "Text", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == PlainText.texts().ui_Monospace
    {
        Swag.require(entry.checked)
        entry.run!()
    }

    Swag.require(not view.monospace and view.wrapping and not PlainText.defaultMonospace())
    Swag.require(editor.selectedText() == "Year")
}
