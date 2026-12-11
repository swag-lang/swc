#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Explicit-VR image properties and the payload carry the source byte ranges used for navigation.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(scopeTestDataPath("dicom/viewer.grayscale.dcm")))
    Swag.require(doc.kind == .Dicom and doc.report.formatName == "DICOM Part 10")
    let syntax = ref doc.report.rows[doc.report.rowAt(252)]
    Swag.require(syntax.label == "TransferSyntaxUID" and syntax.value == "1.2.840.10008.1.2.1")
    let rows    = ref doc.report.rows[doc.report.rowAt(772)]
    let columns = ref doc.report.rows[doc.report.rowAt(782)]
    Swag.require(rows.label == "Rows" and rows.value == "32")
    Swag.require(columns.label == "Columns" and columns.value == "48")
    let pixels = ref doc.report.rows[doc.report.rowAt(860)]
    Swag.require(pixels.label == "PixelData" and pixels.offset == 860 and pixels.length == 3072)
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, "MONOCHROME2") and Utf8.contains(report, "WindowWidth"))
}

// Other transfer syntaxes keep their file metadata and disclose the data-set inspection boundary.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(scopeTestDataPath("dicom/viewer.deflated.dcm")))
    Swag.require(doc.kind == .Dicom and not doc.image.truncated)
    let syntax = ref doc.report.rows[doc.report.rowAt(252)]
    Swag.require(syntax.label == "TransferSyntaxUID" and syntax.value == "1.2.840.10008.1.2.1.99")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, Binary.texts().dicom_DataSetOutsideScope))
    Swag.require(not Utf8.contains(report, "PixelData"))
}

// A DICOM file without an extension goes through the content offer at the normal open boundary.
#test
{
    let bytes = expect File.readAllBytes(scopeTestDataPath("dicom/viewer.grayscale.dcm"))
    let path  = Testing.tempFilePath("scope-dicom-probe-", "")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    Swag.require(window.currentView is Binary.Panel)
    let choice = ref window.choices[window.activeChoiceIndex]
    Swag.require(choice.key == "binary" and choice.source == .Content)
    let binary = assume cast(*Binary.Panel, window.currentView)
    Swag.require(binary.doc.kind == .Dicom)
}

// A truncated pixel payload preserves the earlier fields and reports that it exceeds the file.
#test
{
    let bytes = expect File.readAllBytes(scopeTestDataPath("dicom/viewer.grayscale.dcm"))
    let path  = Testing.tempFilePath("scope-dicom-damage-", ".dcm")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice()[until 876])

    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.kind == .Dicom and doc.image.truncated)
    let rows = ref doc.report.rows[doc.report.rowAt(772)]
    Swag.require(rows.label == "Rows" and rows.value == "32")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, Binary.texts().rep_Truncated) and not Utf8.contains(report, "PixelData"))
}
