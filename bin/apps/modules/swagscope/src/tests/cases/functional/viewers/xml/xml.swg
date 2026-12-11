#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The normal Code outline tracks expanded names and source bytes even across prefix aliases.
#test
{
    const Source = "<?xml version='1.0'?>\r\n<!-- sample -->\r\n<project xmlns='urn:maven' xmlns:p='urn:maven' xmlns:q='urn:maven'>\r\n  <p:artifactId>first</p:artifactId>\r\n  <q:artifactId>second &amp; exact</q:artifactId>\r\n  <group xmlns=''><artifactId>unqualified</artifactId></group>\r\n  <tail/>\r\n</project>\r\n"
    let path = Testing.tempFilePath("scope-xml-tree-", ".xml")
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
    let tree = unwrap code.xmlStructure
    Swag.require(not tree.requested)
    let opened = window.runCommand(ViewerCommands.Outline)
    Swag.require(opened and tree.toggle.isChecked and tree.requested)
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind == .None and tree.rows.count == 6 and tree.list.lineCount() == 5)

    tree.list.expand(tree.rows[3])
    Swag.require(tree.list.lineCount() == 6)
    tree.list.collapse(tree.rows[3])
    Swag.require(tree.list.lineAt(4) == tree.rows[5])
    Swag.require(tree.document.path(4, qualified: true) == "/Q{urn:maven}project/Q{}group/Q{}artifactId")
    Swag.require(tree.document.namespaceName(4) == "" and tree.document.namespaceName(5) == "urn:maven")
    Swag.require(tree.document.path(1, qualified: true) == "/Q{urn:maven}project/Q{urn:maven}artifactId[1]")

    tree.list.selectLine(2)
    Swag.require(tree.selected == 2 and Utf8.contains(tree.path.text(), "/project/q:artifactId[2]"))
    Swag.require(code.editor.selectedText() == "q:artifactId" and code.editor.flags.has(.ShowFocusSel))

    window.lens.open(XmlTree.texts().ui_CopyElement)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.xml.copyElement")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "<q:artifactId>second &amp; exact</q:artifactId>")

    window.lens.open(XmlTree.texts().ui_CopyPath)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.xml.copyPath")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "/Q{urn:maven}project/Q{urn:maven}artifactId[2]")
}

// Document type declarations remain source-only, even for an otherwise ordinary project.
#test
{
    const Source = "<!DOCTYPE project SYSTEM 'project.dtd'>\n<project/>"
    let path = Testing.tempFilePath("scope-xml-doctype-", ".xml")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Source)

    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    let code   = assume cast(*Code.Panel, window.instances[window.activeChoiceIndex].view)
    let tree   = unwrap code.xmlStructure
    let opened = window.runCommand(ViewerCommands.Outline)
    Swag.require(opened)
    tree.load.task.wait()
    host.pump()
    Swag.require(tree.failure.kind == .Unsupported and tree.rows.isEmpty())
    Swag.require(tree.status.isLocallyVisible() and code.editor.text() == Source)
}

// A structural error leaves no incomplete namespace tree to browse.
#test
{
    let path = Testing.tempFilePath("scope-xml-invalid-", ".xml")
    defer discard catch File.delete(path)
    for sample in ["<project><child></project>", "<project><unknown:child/></project>", "<first/><second/>",
                   "<project xmlns:p='urn:one' xmlns:p='urn:two'/>"]
    {
        discard expect File.writeAllText(path, sample)
        var error: Swag.Error
        discard catch XmlTree.Document.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}
