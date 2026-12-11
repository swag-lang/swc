#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The standalone page preserves big-endian geometry, little-endian resolution and chunk ranges.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(scopeTestFixturePath("qualification/djvu/survey-outline.djvu")))
    Swag.require(doc.kind == .DjVu and doc.report.formatName == "DjVu" and not doc.image.truncated)
    let width      = ref doc.report.rows[doc.report.rowAt(24)]
    let height     = ref doc.report.rows[doc.report.rowAt(26)]
    let resolution = ref doc.report.rows[doc.report.rowAt(30)]
    let raster     = ref doc.report.rows[doc.report.rowAt(78)]
    Swag.require(width.label == "Width" and width.value == "96" and width.length == 2)
    Swag.require(height.label == "Height" and height.value == "64")
    Swag.require(resolution.label == "Resolution" and resolution.value == "150")
    Swag.require(raster.label == "Sjbz" and raster.offset == 34 and raster.length == 45)
}

// Directory order governs page numbering, even when its references reverse the stored forms.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("qualification/djvu/survey-bundle.djvu"))
    let path  = Testing.tempFilePath("scope-djvu-order-", "")
    defer discard catch File.delete(path)
    bytes[30] = 0xA2
    bytes[34] = 0x56
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    Swag.require(window.currentView is Binary.Panel)
    let choice = ref window.choices[window.activeChoiceIndex]
    Swag.require(choice.key == "binary" and choice.source == .Content)
    let view   = assume cast(*Binary.Panel, window.currentView)
    let rows   = ref view.doc.report.rows
    let first  = view.doc.report.rowAt(27)
    let second = view.doc.report.rowAt(31)
    Swag.require(first < second and rows[first].label == "FORMOffset" and rows[first].value == "162")
    Swag.require(rows[second].label == "FORMOffset" and rows[second].value == "86")
    Swag.require(rows[view.doc.report.rowAt(182)].value == "64")
    Swag.require(rows[view.doc.report.rowAt(106)].value == "96")
}

// Duplicate references and indirect directories stay inspectable without creating a second page.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("qualification/djvu/survey-bundle.djvu"))
    let path  = Testing.tempFilePath("scope-djvu-bounds-", ".djvu")
    defer discard catch File.delete(path)
    bytes[34] = 0x56
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.kind == .DjVu)
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().djvu_InvalidComponent))
    Swag.require(doc.report.rows[doc.report.rowAt(31)].label != "FORMOffset")

    bytes[24] = 1
    discard expect File.writeAllBytes(path, bytes.toSlice())
    Swag.require(doc.open(path) and not doc.image.truncated)
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().djvu_DirectoryOutsideScope))

    discard expect File.writeAllBytes(path, bytes.toSlice()[until 60])
    Swag.require(doc.open(path) and doc.kind == .DjVu and doc.image.truncated)
}
