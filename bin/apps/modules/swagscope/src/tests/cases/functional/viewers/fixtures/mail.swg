#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Message bodies and attachments remain selectable source in the Text fallback.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    for fileName in ["viewer.eml", "viewer.truncated.eml"]
    {
        let path = scopeTestDataPath(fileName)
        window.openFile(path, remember: false)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices.count != 0, fileName)
        Swag.require(window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey, fileName)

        let view = assume cast(*PlainText.Panel, window.currentView)
        completeTextReads(ref host, view)
        let source = view.editor.text()
        Swag.require(Utf8.contains(source, "Subject: North Basin"), fileName)
        Swag.require(Utf8.contains(source, "=?UTF-8?Q?R=C3=A9ception?="), fileName)
        Swag.require(Utf8.contains(source, "Relev=E9 du matin au bassin nord."), fileName)
        Swag.require(Utf8.contains(source, "<a href=\"https://example.invalid/field-notes\">"), fileName)
        Swag.require(Utf8.contains(source, "<img src=\"https://example.invalid/north-basin.png\""), fileName)
        Swag.require(Utf8.contains(source, "c2l0ZSxyZWFkaW5nD"), fileName)
        Swag.require(not Utf8.contains(source, "North Basin,12.5"), fileName)
        Swag.require(Utf8.contains(source, "--scope-mixed--") == (fileName == "viewer.eml"), fileName)

        let attachmentName = "filename*=UTF-8''relev%C3%A9.csv"
        let message        = expect File.readAllText(path)
        let offset         = message.indexOf(attachmentName)
        Swag.require(offset != Swag.U64.Max, fileName)
        Swag.require(view.revealOffset(offset, attachmentName), fileName)
        Swag.require(view.editor.selectedText() == attachmentName, fileName)
    }
}
