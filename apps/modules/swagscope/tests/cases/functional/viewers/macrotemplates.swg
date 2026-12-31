#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

private func opened(fileName: string, plugin: string)->String
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    Swag.require(window.choices[window.activeChoiceIndex].key == plugin)
    let content = window.instances[window.activeChoiceIndex].view
    if plugin == "docx"
    {
        return (assume cast(*Docx.Panel, content)).document.html
    }

    let cell = (assume cast(*Xlsx.Panel, content)).workbook.sheets[0].cellAt({0, 0})
    return cell ? cell.text : ""
}

// Macro-enabled documents and templates open in the reader of the plain form, and their VBA part stays unread.
#test
{
    let registry = createViewerPluginRegistry()
    for form in [{plugin: "docx", source: "docm/macros.docm", extensions: [".docx", ".docm", ".dotx", ".dotm", ".DOTM"]},
                 {plugin: "xlsx", source: "xlsm/macros.xlsm", extensions: [".xlsx", ".xlsm", ".xltx", ".xltm", ".XLTM"]}]
    {
        for extension in form.extensions
        {
            let choices = registry.choices(Format.toString("office%", extension))
            Swag.require(choices.count and choices[0].key == form.plugin)
            let path = tempFilePath("scope-office-form", extension)
            expect File.writeAllBytes(path, (expect File.readAllBytes(scopeTestFixturePath(form.source))).toSlice())
            defer catch File.delete(path)
            Swag.require(Utf8.contains(opened(path, form.plugin), "Macro stays inert"))
            let image = form.plugin == "docx" ? expect Docx.renderThumbnail(path, 128) : expect Xlsx.renderThumbnail(path, 128)
            Swag.require(image.width != 0)
        }
    }
}
