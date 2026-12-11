#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Explicit-VR image properties and the payload carry the source byte ranges used for navigation.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(scopeTestFixturePath("dicom/dcm/grayscale.dcm")))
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
    Swag.require(doc.previews.count == 1 and doc.previews[0].label == Binary.texts().dicom_FramePreview)
    let preview = ref doc.previews[0].image
    Swag.require(preview.width == 48 and preview.height == 32)
    Swag.require(preview.pixelColor(0, 0).r == 0 and preview.pixelColor(47, 0).r == 255)
    Swag.require(preview.pixelColor(0, 31).r == 255 and preview.pixelColor(47, 31).r == 0)
    Swag.require(preview.pixelColor(24, 0).r == 130 and preview.pixelColor(24, 31).r == 125)
}

// Other transfer syntaxes keep their file metadata and disclose the data-set inspection boundary.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(scopeTestFixturePath("dicom/dcm/deflated.dcm")))
    Swag.require(doc.kind == .Dicom and not doc.image.truncated)
    let syntax = ref doc.report.rows[doc.report.rowAt(252)]
    Swag.require(syntax.label == "TransferSyntaxUID" and syntax.value == "1.2.840.10008.1.2.1.99")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, Binary.texts().dicom_DataSetOutsideScope))
    Swag.require(not Utf8.contains(report, "PixelData"))
    Swag.require(doc.previews.isEmpty())
}

// A DICOM file without an extension goes through the content offer at the normal open boundary.
#test
{
    let bytes = expect File.readAllBytes(scopeTestFixturePath("dicom/dcm/grayscale.dcm"))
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
    let bytes = expect File.readAllBytes(scopeTestFixturePath("dicom/dcm/grayscale.dcm"))
    let path  = Testing.tempFilePath("scope-dicom-damage-", ".dcm")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice()[until 876])

    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.kind == .Dicom and doc.image.truncated)
    let rows = ref doc.report.rows[doc.report.rowAt(772)]
    Swag.require(rows.label == "Rows" and rows.value == "32")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, Binary.texts().rep_Truncated) and not Utf8.contains(report, "PixelData"))
    Swag.require(doc.previews.isEmpty())
}

// Signed stored values, a modality rescale and the first LINEAR window affect grayscale independently.
#test
{
    const Samples: [8] u8 = [0, 8, 255, 15, 0, 0, 255, 7]
    var image  = Binary.BinaryImage{fileSize: Samples.count, bytes: Samples}
    var pixels = Binary.DicomPixels{rows: 1, columns: 4, samples: 1, allocated: 16, stored: 12,
                                    highBit: 11, representation: 1, photometric: "MONOCHROME1",
                                    windowCenter: "10\\100", windowWidth: "8\\24", rescaleSlope: "2", rescaleIntercept: "10"}
    let field   = Binary.DicomElement{group: 0x7FE0, number: 0x10, vr: "OW", length: Samples.count}
    let preview = expect pixels.render(ref image, ref field)
    Swag.require(preview.width == 4 and preview.height == 1)
    Swag.require(preview.pixelColor(0, 0).r == 255 and preview.pixelColor(3, 0).r == 0)
    Swag.require(preview.pixelColor(1, 0).r == 182 and preview.pixelColor(2, 0).r == 109)

    pixels.windowWidth = "1"
    let threshold = expect pixels.render(ref image, ref field)
    Swag.require(threshold.pixelColor(1, 0).r == 255 and threshold.pixelColor(2, 0).r == 0)
}

// A padded native eight-bit row uses center sampling and a fixed maximum preview side.
#test
{
    var samples: [642] u8
    samples[1]   = 255
    samples[639] = 189
    var image  = Binary.BinaryImage{fileSize: samples.count, bytes: samples}
    var pixels = Binary.DicomPixels{rows: 1, columns: 641, samples: 1, allocated: 8, stored: 8,
                                    highBit: 7, representation: 0, photometric: "MONOCHROME2"}
    var field   = Binary.DicomElement{group: 0x7FE0, number: 0x10, vr: "OB", length: samples.count}
    let preview = expect pixels.render(ref image, ref field)
    Swag.require(preview.width == 320 and preview.height == 1)
    Swag.require(preview.pixelColor(0, 0).r == 255 and preview.pixelColor(319, 0).r == 189)

    pixels.firstFrameOnly = false
    Swag.require(not (expect pixels.render(ref image, ref field)).isValid())
    pixels.firstFrameOnly = true
    field.length -= 2
    Swag.require(not (expect pixels.render(ref image, ref field)).isValid())
}
