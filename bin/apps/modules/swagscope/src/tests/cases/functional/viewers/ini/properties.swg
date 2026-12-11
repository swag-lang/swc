#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

const EscapedUrl = "https\\://services.gradle.org/distributions/gradle-8.14-bin.zip"
const DecodedUrl = "https://services.gradle.org/distributions/gradle-8.14-bin.zip"

// Java separators and escapes decode names and values without losing their source ranges.
#test
{
    let content = Format.toString(" ! comment\r\nkey\\ with\\=x: hello\\u00e9 \\uD83D\\uDE00\\t\r\ndistributionUrl=%\rempty\nvariable  ${HOME}  ", EscapedUrl)
    let file    = Testing.tempFilePath("scope-props-document-", ".properties")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, content)
    let doc = expect IniTree.Document.load(file, viewerFileIdentity(file), .Properties)
    Swag.require(doc.entries.count == 4 and doc.name(0) == "key with=x")
    Swag.require(doc.value(0) == "helloé 😀\t")
    Swag.require(doc.name(1) == "distributionUrl" and doc.value(1) == DecodedUrl)
    Swag.require(doc.entries[1].valueStart == Utf8.indexOf(content, EscapedUrl) and doc.sourceValue(1) == EscapedUrl)
    Swag.require(doc.name(2) == "empty" and doc.value(2) == "")
    Swag.require(doc.value(3) == "${HOME}  ")

    for unsupported in ["same=1\ns\\u0061me=2", "long=first\\\n  second", "bad=\\u00xz", "bad=\\uD83D", "\uFEFFfirst=1"]
    {
        discard expect File.writeAllText(file, unsupported)
        var error: Swag.Error
        discard catch IniTree.Document.load(file, viewerFileIdentity(file), .Properties) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}

// A normal Code view filters a Java key, reveals the original escape and copies either spelling.
#test
{
    let file = Testing.tempFilePath("scope-props-outline-", ".properties")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Format.toString("networkTimeout=10000\ndistributionUrl=%\n", EscapedUrl))
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(file, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "code")
    let code = assume cast(*Code.Panel, window.currentView)
    let view = unwrap code.iniStructure
    Swag.require(view.dialect == .Properties and window.runCommand(ViewerCommands.Outline))
    view.load.task.wait()
    host.pump()
    Swag.require(view.outline.rows.count == 2 and view.outline.failure.isEmpty())

    view.outline.setFilter("distribution")
    Swag.require(view.outline.rows.count == 1)
    view.outline.list.selectLine(0)
    Swag.require(code.editor.selectedText() == EscapedUrl)
    Swag.require(Utf8.contains(view.detail.text(), DecodedUrl) and Utf8.contains(view.detail.text(), EscapedUrl))
    Swag.require(view.detail.textHorizontalAlignment == .Left and view.detail.flags.has(.Ellipsis))

    window.lens.open(IniTree.texts().ui_PropCopyKey)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.properties.copyKey")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "distributionUrl")

    window.lens.open(IniTree.texts().ui_PropCopyValue)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.properties.copyValue")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == DecodedUrl)

    window.lens.open(IniTree.texts().ui_PropCopySource)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.properties.copySourceValue")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == EscapedUrl)
}
