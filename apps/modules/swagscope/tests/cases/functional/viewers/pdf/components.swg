#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// The Information sheet lists the passive components of a document as localized readings, and
// the explicit extraction commands write the stored bytes of its attachments and JPEG images.
#test
{
    var host: HeadlessHost
    host.setup(640, 450)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/inventory.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 420)
    view.applyLayout()
    let tags = PdfDocument.texts()

    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(not Utf8.contains(text, tags.ui_Permissions), text)
    Swag.require(Utf8.contains(text, tags.ui_Annotations) and Utf8.contains(text, "Widget\n4"), text)
    Swag.require(Utf8.contains(text, "Page 1 · Text\nCheck this figure"), text)
    Swag.require(Utf8.contains(text, "data.csv\ntext/csv · 23 bytes"), text)
    Swag.require(Utf8.contains(text, "notes.txt\n") and Utf8.contains(text, "readme.txt\n"), text)
    Swag.require(Utf8.contains(text, "form.name\nText field · Alice"), text)
    Swag.require(Utf8.contains(text, "form.country\nDrop-down list · France"), text)
    Swag.require(Utf8.contains(text, "Background\nShown") and Utf8.contains(text, "Draft\nHidden"), text)
    Swag.require(Utf8.contains(text, "Print marks\nShown · locked"), text)
    Swag.require(Utf8.contains(text, "form.signature\nTest Signer"), text)
    Swag.require(Utf8.contains(text, "Not verified by this viewer"), text)
    Swag.require(Utf8.contains(text, "5 (never run)"), text)

    // The page images are those of the page in view.
    Swag.require(not Utf8.contains(text, tags.ui_PageImages), text)
    view.pdfView.showPage(1)
    Swag.require(view.pdfView.pageIndex == 1)
    let second = InfoSheet.create(ref host.root)
    view.describeInformation(second)
    let imageText = second.text()
    Swag.require(Utf8.contains(imageText, tags.ui_PageImages) and Utf8.contains(imageText, "Jpg\n16 × 16 · JPEG · 717 bytes"), imageText)

    let folder = Gui.Testing.tempFilePath("scope-pdf-components-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)

    view.runExtract(true, ["path:", folder.toString()])
    var listing: String
    for ref child in expect Directory.enumerate(folder, {})
    {
        listing += child.fullName
        listing += ";"
    }

    Swag.require(Utf8.contains(listing, "inventory-page-2-object-28.jpg"), listing)
    let jpeg = expect File.readAllBytes(Path.combine(folder, "inventory-page-2-object-28.jpg"))
    var digest: String
    for word in Hash.Sha256.compute(jpeg.toSlice())
    {
        digest += Format.toString("%{X08}", word)
    }

    // Poppler's `pdfimages -j` writes the same 717 bytes for this object.
    Swag.require(jpeg.count == 717 and digest == "310392DBA7063FA2816169A20D47500769D9CEDD4D6C149CC08BD3AF1E2A2487")

    view.runExtract(false, ["path:", folder.toString()])
    let table = expect File.readAllBytes(Path.combine(folder, "data.csv"))
    Swag.require(table.toSlice() == cast([..] const u8, "id,name\n1,alpha\n2,beta\n"))
    let notes = expect File.readAllBytes(Path.combine(folder, "notes.txt"))
    Swag.require(notes.toSlice() == cast([..] const u8, "Review notes for the inventory fixture.\n"))
    Swag.require(File.exists(Path.combine(folder, "readme.txt")))

    // A second extraction refuses to replace the files the first one wrote.
    discard expect File.writeAllBytes(Path.combine(folder, "data.csv"), cast([..] const u8, "kept"))
    view.runExtract(false, ["path:", folder.toString()])
    let kept = expect File.readAllBytes(Path.combine(folder, "data.csv"))
    Swag.require(kept.toSlice() == cast([..] const u8, "kept"))
}

// Author-supplied names are data: separators and reserved characters cannot leave the folder.
#test
{
    Swag.require(PdfDocument.safeComponentName("../../etc/passwd", "x") == "passwd")
    Swag.require(PdfDocument.safeComponentName("C:\\temp\\a<b>.txt", "x") == "a_b_.txt")
    Swag.require(PdfDocument.safeComponentName("..", "attachment-2") == "attachment-2")
    Swag.require(PdfDocument.safeComponentName("", "attachment-3") == "attachment-3")
    Swag.require(PdfDocument.safeComponentName("résumé.pdf", "x") == "résumé.pdf")
}

// An encrypted file shows what its author allows, with strings and attachments decrypted.
#test
{
    var host: HeadlessHost
    host.setup(640, 450)
    var session = openTestViewer(PdfDocument.viewerPlugin(), ref host.root, scopeTestFixturePath("pdf/inventory-encrypted.pdf"))
    let view    = assume cast(*PdfDocument.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.resize(640, 420)
    view.applyLayout()
    let tags  = PdfDocument.texts()
    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, tags.ui_Permissions), text)
    Swag.require(Utf8.contains(text, "Print\nNot allowed") and Utf8.contains(text, "Copy text and images\nNot allowed"), text)
    Swag.require(Utf8.contains(text, "Annotate\nAllowed"), text)
    Swag.require(Utf8.contains(text, "Page 1 · Text\nEncrypted comment"), text)
    Swag.require(Utf8.contains(text, "secret.txt\n"), text)
}
