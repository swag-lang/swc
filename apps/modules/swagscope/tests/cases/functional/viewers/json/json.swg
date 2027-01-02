#global private

using Core, Gui, Viewers

// Code opens the JSON outline through its normal command. Folding hides just the branch's
// descendants, and selecting it reveals the key and keeps its original bytes available.
#test
{
    const Source = "{\r\n  \"a/b~\": {\r\n    \"support\": [1.20e-3,\"\\u0041\",false]\r\n  },\r\n  \"next\": null\r\n}\r\n"
    let path = Testing.tempFilePath("scope-json-tree-", ".json")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Source, .Utf8, includeBom: true)

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "code")
    let code = assume cast(*Code.Panel, window.instances[window.activeChoiceIndex].view)
    let tree = unwrap code.jsonStructure
    Swag.require(not tree.requested)

    let opened = window.runCommand(ViewerCommands.Outline)
    Swag.require(opened and tree.toggle.isChecked and tree.requested)
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind == .None and tree.rows.count == 7)
    Swag.require(tree.document.bom == 3 and tree.list.lineCount() == 3)

    let support = unwrap tree.rows[2]
    tree.list.expand(unwrap tree.rows[1])
    tree.list.expand(support)
    Swag.require(support.expanded and tree.list.lineCount() == 7)
    tree.list.collapse(support)
    Swag.require(not support.expanded and tree.list.lineCount() == 4)
    Swag.require(tree.list.lineAt(3) == unwrap tree.rows[6])

    window.sendCommandEvent("scope.json.goToNode", ["index:", "3"])
    Swag.require(tree.list.selectedLine() == support)
    Swag.require(tree.selected == 2 and Utf8.contains(tree.path.text(), "/a~1b~0/support"))
    Swag.require(code.editor.selectedText() == "\"support\"")
    Swag.require(code.editor.flags.has(.ShowFocusSel))
    Swag.require(Utf8.contains(code.editor.text(), "1.20e-3"))

    window.lens.open(JsonTree.texts().ui_CopyValue)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.json.copyValue")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "[1.20e-3,\"\\u0041\",false]")

    window.lens.open(JsonTree.texts().ui_CopyPointer)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.json.copyPointer")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "/a~1b~0/support")
}

// The tree filter keeps the containers above a match, and a pointer reveals a row or says why
// it cannot.
#test
{
    const Source = "{\"items\": [{\"name\": \"alpha\"}, {\"name\": \"beta\"}], \"a\": 1, \"a\": 2, \"x/y\": true}"
    let path = Testing.tempFilePath("scope-json-filter-", ".json")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Source)

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let code   = assume cast(*Code.Panel, window.instances[window.activeChoiceIndex].view)
    let tree   = unwrap code.jsonStructure
    let opened = window.runCommand(ViewerCommands.Outline)
    Swag.require(opened)
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind == .None and tree.search.isLocallyVisible())

    window.sendCommandEvent("scope.json.filterTree", ["text:", "BETA"])
    host.pump()
    Swag.require(tree.search.text() == "BETA" and tree.list.lineCount() == 4)
    Swag.require(tree.list.lineAt(3) == unwrap tree.rows[5])

    window.sendCommandEvent("scope.json.filterTree", ["text:", "nothing"])
    host.pump()
    Swag.require(tree.list.lineCount() == 0 and tree.status.text() == JsonTree.texts().ui_NoMatch)

    // Revealing a row the filter hides clears the filter.
    window.sendCommandEvent("scope.json.revealPointer", ["pointer:", "/items/0/name"])
    host.pump()
    Swag.require(tree.search.text().count == 0 and tree.selected == 3)
    Swag.require(tree.list.selectedLine() == unwrap tree.rows[3] and code.editor.selectedText() == "\"name\"")

    window.sendCommandEvent("scope.json.revealPointer", ["pointer:", "/x~1y"])
    host.pump()
    Swag.require(tree.selected == 8 and not tree.status.isLocallyVisible())

    window.sendCommandEvent("scope.json.revealPointer", ["pointer:", "/a"])
    host.pump()
    Swag.require(tree.selected == 6 and Utf8.contains(tree.status.text(), "2"))

    window.sendCommandEvent("scope.json.revealPointer", ["pointer:", "/items/9"])
    host.pump()
    Swag.require(tree.selected == 6 and tree.status.text() == JsonTree.texts().ui_PointerMissing)

    window.sendCommandEvent("scope.json.revealPointer", ["pointer:", "items"])
    host.pump()
    Swag.require(tree.status.text() == JsonTree.texts().ui_PointerInvalid)
}

// A malformed JSON outline leaves the source visible and its Code viewer active.
#test
{
    const Source = "{\"value\": [1,]}"
    let path = Testing.tempFilePath("scope-json-invalid-", ".json")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Source)

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let code   = assume cast(*Code.Panel, window.instances[window.activeChoiceIndex].view)
    let tree   = unwrap code.jsonStructure
    let opened = window.runCommand(ViewerCommands.Outline)
    Swag.require(opened)
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind != .None and tree.rows.isEmpty())
    Swag.require(tree.status.isLocallyVisible() and code.editor.text() == Source)
}

// A file beyond the byte budget has no structure to materialize.
#test
{
    let path = Testing.tempFilePath("scope-json-large-", ".json")
    defer discard catch File.delete(path)
    var source: Array!{u8}
    source.resize(1024 * 1024 + 1)
    Memory.set(unwrap source.buffer, ' '_u8, source.count)
    source[0] = '['
    source[source.count - 1] = ']'
    discard expect File.writeAllBytes(path, source.toSlice())

    var error: Swag.Error
    discard catch JsonTree.Document.load(path) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}
