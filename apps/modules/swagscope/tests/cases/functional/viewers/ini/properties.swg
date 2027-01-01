#global private

using Core, Gui, Viewers

const EscapedUrl = "https\\://services.gradle.org/distributions/gradle-8.14-bin.zip"
const DecodedUrl = "https://services.gradle.org/distributions/gradle-8.14-bin.zip"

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
