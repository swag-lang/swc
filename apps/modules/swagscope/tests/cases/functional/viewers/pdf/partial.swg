#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// A PDF whose first page holds an unsupported image, a damaged image and a damaged form still
// opens: the readable marks and the next page stay, and the Information sheet names each
// omission with its cause instead of the viewer reporting a failed file.
#test
{
    var host: HeadlessHost
    host.setup(640, 450)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/partial-decode.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 420)
    view.applyLayout()

    let pdf = view.pdfView
    Swag.require(pdf.pageCount() == 2)
    Threading.waitUntil("page 1 of the document to be decoded", func|host = ref host, pdf|()->bool
    {
        discard host.render()
        host.fireTimers()
        return pdf.isPageDecoded(0)
    })

    Swag.require(pdf.isPageDecoded(0) and not pdf.isPageUnreadable(0))
    let omissions = pdf.pageOmissions(0)
    Swag.require(omissions.count == 3)
    Swag.require(omissions[0].bounds == Math.Rectangle{20, 100, 40, 40})
    Swag.require(omissions[1].bounds == Math.Rectangle{70, 100, 40, 40})
    Swag.require(omissions[2].bounds == Math.Rectangle{0, 170, 50, 50})

    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    let tags = PdfDocument.texts()
    Swag.require(Utf8.contains(text, tags.ui_OmittedContent), text)
    Swag.require(Utf8.contains(text, "Image ImBad\nNot supported by this viewer"), text)
    Swag.require(Utf8.contains(text, "Image ImDamaged\nDamaged or unreadable"), text)
    Swag.require(Utf8.contains(text, "Form FmDamaged\nDamaged or unreadable"), text)
    Swag.require(not Utf8.contains(text, "SwagUnknownDecode"), text)
    Swag.require(pdf.findText("After the omissions"))
    Swag.require(pdf.selectedText() == "After the omissions")

    // Turning to the complete page reports no gap.
    pdf.showPage(1)
    Threading.waitUntil("page 2 of the document to be decoded", func|host = ref host, pdf|()->bool
    {
        discard host.render()
        host.fireTimers()
        return pdf.isPageDecoded(1)
    })

    Swag.require(pdf.pageIndex == 1 and pdf.pageOmissions(1).isEmpty())
    let second = InfoSheet.create(ref host.root)
    view.describeInformation(second)
    Swag.require(not Utf8.contains(second.text(), tags.ui_OmittedContent))
}
