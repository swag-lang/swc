#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The Code structure opens lazily, preserving UTF-8 byte locations and the spelling of values.
#test
{
    const Source = "title = \"Café\"\r\n[tool.sample]\r\nenabled = true # comment\r\nitems = [\r\n  \"a#b\", { name = 'nested', flags = [false] },\r\n]\r\ncount = -92_337\r\nratio = 0.25e+1\r\noptions = { features = ['one', 'two'] }\r\n[tool.sample.extras]\r\n\"flag.name\" = false\r\n"
    let path = Testing.tempFilePath("scope-toml-structure-", ".toml")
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
    let tree = unwrap code.tomlStructure
    Swag.require(not tree.requested and window.runCommand(ViewerCommands.Outline))
    Swag.require(tree.toggle.isChecked and tree.requested)
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind == .None and tree.rows.count == 9)
    let entries = ref tree.document.entries
    Swag.require(entries[0].kind == .Text and tree.document.value(0) == "\"Café\"")
    Swag.require(entries[2].path == "tool.sample.enabled" and
                 entries[2].kind == .Boolean and
                 entries[2].parent == 1)
    Swag.require(entries[2].valueStart == Utf8.indexOf(Source, "true") + 3 and tree.document.value(2) == "true")
    Swag.require(entries[3].kind == .Array and
                 entries[4].kind == .Integer and
                 entries[5].kind == .Float and
                 entries[6].kind == .InlineTable)
    Swag.require(entries[7].parent == 1 and
                 entries[8].parent == 7 and
                 entries[8].path == "tool.sample.extras.\"flag.name\"")

    tree.list.expand(tree.rows[1])
    tree.list.selectLine(2)
    Swag.require(tree.selected == 2 and Utf8.contains(tree.detail.text(), "tool.sample.enabled"))
    Swag.require(Utf8.contains(tree.detail.text(), TomlTree.texts().ui_Boolean))
    Swag.require(code.editor.selectedText() == "true" and code.editor.flags.has(.ShowFocusSel))

    window.lens.open(TomlTree.texts().ui_CopyPath)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.toml.copyPath")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "tool.sample.enabled")

    window.sendCommandEvent("scope.toml.goToEntry", ["--index=4"])
    Swag.require(tree.list.selectedLine() == tree.rows[3])
    window.lens.open(TomlTree.texts().ui_CopyValue)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.toml.copyValue")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "[\r\n  \"a#b\", { name = 'nested', flags = [false] },\r\n]")
}

// A document that exceeds the supported grammar keeps its normal Code source and supplies no
// partial table or value rows.
#test
{
    const Source = "name = 'report'\n[[source]]\nurl = 'https://example.test/report'"
    let path = Testing.tempFilePath("scope-toml-fallback-", ".toml")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Source)

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let code = assume cast(*Code.Panel, window.instances[window.activeChoiceIndex].view)
    let tree = unwrap code.tomlStructure
    Swag.require(window.runCommand(ViewerCommands.Outline))
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind != .None and tree.document.entries.isEmpty() and tree.rows.isEmpty())
    Swag.require(tree.status.isLocallyVisible() and tree.status.text() == TomlTree.texts().ui_Unsupported)
    Swag.require(code.editor.text() == Source)
}

// An empty document has no entries. Dotted paths distinguish bare and quoted separators and
// reject overlapping assignments.
#test
{
    let path = Testing.tempFilePath("scope-toml-keys-", ".toml")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "")
    Swag.require((expect TomlTree.Document.load(path)).entries.isEmpty())
    discard expect File.writeAllText(path, "a . 'b.c' = 5\na.b.c = -9223372036854775808\n[build.release]\nlabel = \"v\\u0031\"")
    let document = expect TomlTree.Document.load(path)
    Swag.require(document.entries.count == 4 and document.entries[0].path == "a.\"b.c\"")
    Swag.require(document.entries[1].path == "a.b.c" and document.value(1) == "-9223372036854775808")
    Swag.require(document.value(3) == "\"v\\u0031\"")

    for sample in ["a = true\n\"a\" = false", "a.b = 1\na = 2", "a = 1\n[a.b]\nx = true",
                   "time = 2026-12-11T12:00:00Z", "text = \"\"\"line\n\"\"\"", "value = -9223372036854775809",
                   "value = [1 2]", "value = { a = 1, }", "value = [1,", "value = \"\\uD800\""]
    {
        discard expect File.writeAllText(path, sample)
        var error: Swag.Error
        discard catch TomlTree.Document.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}
