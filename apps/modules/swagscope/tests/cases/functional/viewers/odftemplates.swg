#global private

using Core, Gui, Viewers

// A template holds the content of its document family and declares its own media type.
private func odfTemplatePackage(extension, mime, body: string)->String
{
    let content = Format.toString("""<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"><office:body>%</office:body></office:document-content>""", body)
    let path    = Testing.tempFilePath("scope-odf-template-", extension)
    writeOdfTestPackage(path, mime, content)
    return path
}

#test
{
    let registry = createViewerPluginRegistry()
    for pair in [["a.ott", "odt"], ["a.ots", "ods"], ["a.otp", "odp"], ["A.OTG", "odg"]]
    {
        let choices = registry.choices(pair[0])
        Swag.require(choices.count and choices[0].key == pair[1], pair[0])
    }

    let text = odfTemplatePackage(".ott", "application/vnd.oasis.opendocument.text-template", "<office:text><text:p>Letterhead</text:p></office:text>")
    defer discard catch File.delete(text)
    let document = expect Odt.Document.load(text)
    Swag.require(Utf8.contains(document.html, "Letterhead"))

    let sheet = odfTemplatePackage(".ots",
                                   "application/vnd.oasis.opendocument.spreadsheet-template",
                                   "<office:spreadsheet><table:table table:name=\"Budget\"><table:table-row><table:table-cell><text:p>Total</text:p></table:table-cell></table:table-row></table:table></office:spreadsheet>")
    defer discard catch File.delete(sheet)
    let workbook = expect Ods.load(sheet)
    Swag.require(workbook.sheets.count == 1 and workbook.sheets[0].name == "Budget")

    let slides = odfTemplatePackage(".otp", "application/vnd.oasis.opendocument.presentation-template", "<office:presentation><draw:page draw:name=\"Cover\"/></office:presentation>")
    defer discard catch File.delete(slides)
    let presentation = expect Odp.load(slides)
    Swag.require(presentation.slides.count == 1)

    let graphics = odfTemplatePackage(".otg", "application/vnd.oasis.opendocument.graphics-template", "<office:drawing><draw:page draw:name=\"Plan\"/></office:drawing>")
    defer discard catch File.delete(graphics)
    let drawing = expect Odg.load(graphics)
    Swag.require(drawing.slides.count == 1)

    // A template of another family stays refused.
    var error: Swag.Error
    discard catch Ods.load(text) into error
    Swag.require(error.value())
}
