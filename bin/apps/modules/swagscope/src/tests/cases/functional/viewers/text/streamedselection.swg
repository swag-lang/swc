#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

func writeStreamedSelectionFixture(fileName: string)
{
    var source: StrConv.StringBuilder
    for 20_000
    {
        source.appendString("A line in a streamed document.\n")
    }

    let text = source.moveToString()
    Swag.require(text.count > Viewer.ResidentWindowSize)
    discard expect File.writeAllText(fileName, text)
}

func checkStreamedSelection(host: *HeadlessHost, editor: *RichEditCtrl, start, end: u64)
{
    Swag.require(start > 0 and end > start and end - start <= Viewer.ResidentWindowSize)
    Swag.require(editor.selectionCommandLabel(.SelectAllFile) == "Select Loaded Text")
    let span = Format.toString("Bytes 0x%{X} – 0x%{X}", start, end - 1)

    let line   = editor.cursorLogicalLineIndex() - 1
    let anchor = editor.cursorFromLogicalPosition(line, 0)
    let caret  = editor.cursorFromLogicalPosition(line, 1)
    editor.setSelection(anchor, caret)
    let manual = editor.selectedText()
    Swag.require(manual.count == 1 and editor.selectionCommandLabel(.ClipboardCopy) == "Copy")
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == manual and not editor.childById("RichEdit.SelectionScopeNotice"))

    let viewport = editor.scrollPosition()
    host.keyPress(.A, .Control)
    host.pump()
    Swag.require(editor.scrollPosition() == viewport)
    let notice = assume cast(*Toast, unwrap editor.childById("RichEdit.SelectionScopeNotice"))
    Swag.require(notice.isLocallyVisible() and notice.message == "Only the loaded text is selected.")
    Swag.require(notice.detail == span and editor.selectionCommandLabel(.ClipboardCopy) == "Copy Loaded Text")
    let loaded = editor.text()
    Swag.require(loaded.count == end - start and editor.selectedText() == loaded)

    host.keyPress(.C, .Control)
    Swag.require(notice.message == "Copying only the loaded text." and notice.detail == span)
    Swag.require(Clipboard.getString() == loaded)

    editor.clearSelection()
    host.clickPopupMenuItemWhenShown("RichEdit.CtxSelectAll")
    editor.showContextMenu({60, 60})
    Swag.require(editor.selectedText() == loaded and editor.selectionCommandLabel(.ClipboardCopy) == "Copy Loaded Text")
    Clipboard.addString("before menu copy")
    host.clickPopupMenuItemWhenShown("RichEdit.CtxCopy")
    editor.showContextMenu({60, 60})
    Swag.require(Clipboard.getString() == loaded and notice.detail == span)

    editor.setSelection(anchor, caret)
    editor.setFocus()
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == manual and not notice.isLocallyVisible())
}

// A deep resident window in Basic Text has its own selection and clipboard scope.
#[Swag.TestTag("stress")]
#test
{
    let fileName = tempFilePath("scope-loaded-text-", ".txt")
    defer discard catch File.delete(fileName)
    writeStreamedSelectionFixture(fileName)

    var host: HeadlessHost
    let window = createFramedViewerWindow(ref host, light: false, width: ViewerWindow.MinWidth, height: 420)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PlainText.Panel, window.currentView)
    view.editor.setFocus()
    host.keyPress(.End, .Control)
    completeTextReads(ref host, view)
    Swag.require(view.residentEnd == view.fileSize)
    checkStreamedSelection(ref host, view.editor, view.residentStart, view.residentEnd)
}

// Code shares the selection command and the bounded clipboard behavior with Basic Text.
#[Swag.TestTag("stress")]
#test
{
    let fileName = tempFilePath("scope-loaded-code-", ".swg")
    defer discard catch File.delete(fileName)
    writeStreamedSelectionFixture(fileName)

    var host: HeadlessHost
    let window = createFramedViewerWindow(ref host, light: true, width: ViewerWindow.MinWidth, height: 420)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Code.Panel, window.currentView)
    view.editor.setFocus()
    host.keyPress(.End, .Control)
    Swag.require(view.residentEnd == view.fileSize)
    checkStreamedSelection(ref host, view.editor, view.residentStart, view.residentEnd)

    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    Swag.require(view.editor.selectionCommandLabel(.SelectAllFile) == "Sélectionner le texte chargé")
    host.keyPress(.A, .Control)
    Swag.require(view.editor.selectionCommandLabel(.ClipboardCopy) == "Copier le texte chargé")
    let notice = assume cast(*Toast, unwrap view.editor.childById("RichEdit.SelectionScopeNotice"))
    Swag.require(notice.message == "Seul le texte chargé est sélectionné.")
}

// A fully loaded file keeps the editor's ordinary selection labels and clipboard behavior.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/sample.txt"), false)
    let view   = assume cast(*PlainText.Panel, window.currentView)
    let editor = view.editor
    editor.setFocus()
    host.keyPress(.A, .Control)
    Swag.require(editor.selectionCommandLabel(.SelectAllFile) == "Select All")
    Swag.require(editor.selectionCommandLabel(.ClipboardCopy) == "Copy")
    host.keyPress(.C, .Control)
    Swag.require(Clipboard.getString() == editor.text())
    Swag.require(not editor.childById("RichEdit.SelectionScopeNotice"))
}
