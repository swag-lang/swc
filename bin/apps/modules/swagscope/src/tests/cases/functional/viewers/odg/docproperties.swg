#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

// A flat Draw file supplies its document metadata to the shared information sheet.
#test
{
    let fileName = scopeTestFixturePath("fodg/sample.fodg")
    var host: HeadlessHost
    let window   = framedViewerWindow(ref host, fileName, false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "odg")

    window.toggleInformation()
    let text = window.infoSheet.text()
    Swag.require(Utf8.contains(text, "Application\nLibreOfficeDev/26.8.0.0.alpha0"), text)
    Swag.require(not Utf8.contains(text, "Linux_X86_64"), text)
}

// A drawing's own title remains with the drawing when the document metadata omits a title.
#test
{
    var source = expect File.readAllText(scopeTestFixturePath("fodg/sample.fodg"))
    source.replace("<draw:image draw:mime-type=\"image/png\">",
                   "<draw:image draw:mime-type=\"image/png\"><svg:title>Artwork title</svg:title>")
    let fileName = tempFilePath("scope-drawing-properties-", ".fodg")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, source)

    let drawing = expect Odg.load(fileName)
    Swag.require(Utf8.contains(drawing.slides[0].shapes[0].html, "alt=\"Artwork title\""))
    Swag.require(drawing.properties.title.isEmpty())
    Swag.require(drawing.properties.application == "LibreOfficeDev/26.8.0.0.alpha0")
}
