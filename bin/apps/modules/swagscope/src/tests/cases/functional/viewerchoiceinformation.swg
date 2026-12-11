#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing

// Information explains the current viewer's selection even for a renamed file, and updates when
// the reader chooses a generic viewer for the same document.
#test
{
    let fileName = tempFilePath("scope-detection-", ".unknown")
    defer discard catch File.delete(fileName)
    expect File.duplicate(fileName, scopeTestFixturePath("pdf/sample.pdf"))

    var host: HeadlessHost
    let window = createFramedViewerWindow(ref host, light: false, width: ViewerWindow.MinWidth, height: 420)
    registerAppStrings(ref host.app.resources)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)

    window.toggleInformation()
    let detected = window.infoSheet.text()
    Swag.require(Utf8.contains(detected, "Viewer\nPDF") and
                 Utf8.contains(detected, "Detection\nFile contents"),
                 detected)

    for choice, index in window.choices where choice.key == "hex"
    {
        window.selectViewer(cast(u32, index))
        break
    }

    completeQueuedViewerFile(ref host, window)
    window.applyLayout()
    Swag.require(window.infoSheet.isLocallyVisible())
    assertContentFits(window.infoSheet)
    let fallback = window.infoSheet.text()
    Swag.require(Utf8.contains(fallback, "Viewer\nHexadecimal") and
                 Utf8.contains(fallback, "Detection\nAvailable for any file"),
                 fallback)

    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    window.refreshInformation()
    window.applyLayout()
    assertContentFits(window.infoSheet)
    let translated = window.infoSheet.text()
    Swag.require(Utf8.contains(translated, "Détection\nDisponible pour tout fichier"), translated)
}
