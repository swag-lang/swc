#global private

using Core, Gui, Pixel, Viewers

internal func makeExplorerPreviewPdf(fileName: string, pageCount: u32)
{
    var document = Pdf.Document.create()
    for index in 0 until pageCount
    {
        var page = Pdf.Page.create(320, 440)
        page.addText(Format.toString("Field notes · Page %", index + 1), 32, 38, 22, Color.fromArgb(Argb.Black))
        page.addText("Site observations and measurements", 32, 84, 13, Color.fromArgb(Argb.Black))
        page.addText("Condition · Temperature · Time", 32, 132, 13, Color.fromArgb(Argb.Black))
        document.addPage(#move page)
    }

    expect document.save(fileName)
}

// A tall page keeps its opening at thumbnail resolution and remains whole in the page preview.
#test
{
    let file   = scopeTestFixturePath("pdf/document-outline.pdf")
    var reader = expect Pdf.Reader.open(file)
    let tile   = expect PdfDocument.renderPreviewPage(ref reader, 0, 320, tile: true)
    let whole  = expect PdfDocument.renderPreviewPage(ref reader, 0, 320)
    Swag.require(tile.isValid() and tile.width == 320 and tile.height == 320)
    Swag.require(whole.isValid() and whole.width == 86 and whole.height == 320)
}

internal func selectExplorerPreviewPdf(window: *ViewerWindow, name: string)
{
    let explorer = unwrap window.explorer
    for ref entry, index in explorer.entries where entry.name == name
    {
        explorer.grid.select(index)
        window.refreshInformation()
        return
    }

    Swag.require(false, name)
}

internal func completeExplorerPdfPreview(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for _ in ViewerPdfPreview.PageLimit + 3
    {
        if not window.information.pdfPreview.started
        {
            return
        }

        window.information.pdfPreview.task.wait()
        host.pump()
    }

    Swag.require(false, "PDF selection preview did not settle")
}

// The preview scrolls through a bounded sample. A new selection drops the old request even
// when its completion is already waiting to be published.
#test
{
    let folder = Testing.tempFilePath("scope-pdf-preview-folder-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    makeExplorerPreviewPdf(Path.combine(folder, "Field notes.pdf"), 6)
    makeExplorerPreviewPdf(Path.combine(folder, "Site report.pdf"), 1)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    selectExplorerPreviewPdf(window, "Field notes.pdf")
    window.toggleInformation()

    let sheet   = window.infoSheet
    let preview = ref window.information.pdfPreview
    host.clickWnd(unwrap sheet.secondary)
    Swag.require(preview.active)
    completeExplorerPdfPreview(ref host, window)
    Swag.require(preview.pages.count == ViewerPdfPreview.PageLimit and preview.count == 6)
    Swag.require(Utf8.contains(sheet.text(), "Page 4") and not Utf8.contains(sheet.text(), "Page 5"))
    for ref texture in preview.pages
    {
        Swag.require(texture.isValid() and
                     texture.width <= ViewerPdfPreview.RasterSide and
                     texture.height <= ViewerPdfPreview.RasterSide)
    }

    let before = sheet.action!.position.y
    Swag.require(sheet.hasFocus())
    host.keyPress(.PageDown)
    Swag.require(sheet.action.position.y < before)
    host.keyPress(.Home)
    Swag.require(sheet.action.position.y == before)
    host.clickWnd(sheet.secondary)
    Swag.require(not preview.active and preview.pages.isEmpty())

    window.information.openPdfPreview()
    Swag.require(preview.started)
    selectExplorerPreviewPdf(window, "Site report.pdf")
    Swag.require(not preview.active and preview.task.isCancelled())
    window.information.openPdfPreview()
    completeExplorerPdfPreview(ref host, window)
    Swag.require(preview.active and preview.pages.count == 1 and preview.count == 1)
    Swag.require(sheet.title == "Site report.pdf" and not Utf8.contains(sheet.text(), "Page 2"))
}

// A structurally incomplete PDF leaves the ordinary Open and Details actions available.
#test
{
    let folder = Testing.tempFilePath("scope-pdf-preview-damage-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllBytes(Path.combine(folder, "Incomplete report.pdf"), "%PDF-1.6\n")

    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    selectExplorerPreviewPdf(window, "Incomplete report.pdf")
    window.toggleInformation()
    host.clickWnd(unwrap window.infoSheet.secondary)
    completeExplorerPdfPreview(ref host, window)

    let sheet   = window.infoSheet
    let preview = ref window.information.pdfPreview
    Swag.require(preview.pages.isEmpty() and not preview.started)
    Swag.require(Utf8.contains(sheet.text(), "PDF catalog is missing"))
    Swag.require(sheet.action!.text() == appStrings().cmd_OpenChosen)
    host.clickWnd(unwrap sheet.secondary)
    Swag.require(not preview.active and sheet.secondary.text() == PdfDocument.texts().ui_PreviewPages)
}
