#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The authored drawing still opens as selectable Text and offers a source-linked Binary report.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    let path = scopeTestFixturePath("qualification/dxf/north-basin.dxf")
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is PlainText.Panel)
    window.setFileViewer(path, PlainText.ViewerKey, "binary")
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Binary.Panel)
    let binary = assume cast(*Binary.Panel, window.currentView)
    binary.loadTask.wait()
    host.fireTimers()
    let doc    = ref binary.doc
    let report = doc.report.toText()
    Swag.require(doc.report.formatName == "DXF" and doc.report.summary == "AC1009")
    Swag.require(Utf8.contains(report, "120.00 × 80.00"))
    for token in ["LINE: BANK", "ARC: BANK", "CIRCLE: STATIONS", "TEXT: STATIONS", "North Basin", "SOLID: BANK"]
    {
        Swag.require(Utf8.contains(report, token), token)
    }

    var layers = 0_u32
    for ref row in doc.report.rows where row.kind == .Field and row.label == Binary.texts().dxf_Layer
    {
        Swag.require(row.value == "0" or row.value == "BANK" or row.value == "STATIONS")
        layers += 1
    }

    Swag.require(layers == 3)
    let line = ref doc.report.rows[doc.report.rowAt(442)]
    Swag.require(line.label == "LINE" and line.offset == 442 and line.length == 65)
    Swag.require(Utf8.contains(report, Binary.texts().dxf_EntityOmitted))
    Swag.require(doc.previews.count == 1 and doc.previews[0].label == Binary.texts().dxf_Preview)
    let raster = ref doc.previews[0].image
    Swag.require(raster.isValid() and raster.width == 320 and raster.height == 219)
    let background = raster.pixelColor(2, 2)
    Swag.require(background.r == 255 and background.g == 255 and background.b == 255)
    let lineColor = raster.pixelColor(160, 109)
    Swag.require(lineColor.b == 255 and lineColor.r < 128 and lineColor.g < 128)
    let arcColor = raster.pixelColor(185, 46)
    Swag.require(arcColor.b == 255 and arcColor.r < 128 and arcColor.g < 128)
    let circleColor = raster.pixelColor(104, 114)
    Swag.require(circleColor.g == 255 and circleColor.r < 128 and circleColor.b < 128)
    let solidColor = raster.pixelColor(41, 170)
    Swag.require(solidColor.b == 255 and solidColor.r == 0 and solidColor.g == 0)
}

// A physical cut retains completed records without publishing a complete fitted drawing.
#test
{
    let data = expect File.readAllText(scopeTestFixturePath("qualification/dxf/north-basin.dxf"))
    let path = Testing.tempFilePath("scope-dxf-incomplete-", ".dxf")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, data[until 621])
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "DXF")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, "LINE: BANK") and Utf8.contains(report, "ARC: BANK"))
    Swag.require(not Utf8.contains(report, "CIRCLE: STATIONS"))
    Swag.require(Utf8.contains(report, Binary.texts().dxf_Incomplete) and doc.previews.isEmpty())
}

// Source record and rendered geometry limits are both bounded, independent of file size.
#test
{
    var source: String = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
    source += "0\nINSERT\n2\nOUTSIDE.DWG\n"
    for 512
    {
        source += "0\nLINE\n10\n1\n20\n2\n11\n5\n21\n8\n"
    }

    source += "0\nENDSEC\n0\nEOF\n"
    let path = Testing.tempFilePath("scope-dxf-entity-limit-", ".dxf")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, source)
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "DXF")
    var lines = 0_u64
    for ref row in doc.report.rows where row.kind == .Group and row.label == "LINE"
    {
        lines += 1
    }

    let report = doc.report.toText()
    Swag.require(lines == 511 and doc.previews.count == 1)
    Swag.require(Utf8.contains(report, "INSERT") and Utf8.contains(report, Binary.texts().dxf_EntityOmitted))
    Swag.require(Utf8.contains(report, Binary.texts().dxf_InspectionLimit))
}

// Invalid coordinates and paper-space entities retain their records without distorting model-space fit.
#test
{
    var source: String = "999\nGenerated DXF\n0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
    source += "0\nLINE\n10\n10000000\n20\n4000000\n11\n10000008\n21\n4000004\n"
    source += "0\nLINE\n10\n1e999\n20\n-200\n11\n0\n21\n7\n"
    source += "0\nLINE\n67\n1\n10\n-100000\n20\n-500\n11\n1\n21\n2\n0\nENDSEC\n0\nEOF\n"
    let path = Testing.tempFilePath("scope-dxf-model-space-", ".dxf")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, source)
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "DXF")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, Binary.texts().dxf_InvalidEntity))
    Swag.require(Utf8.contains(report, Binary.texts().dxf_EntityOmitted))
    Swag.require(doc.previews.count == 1)
    let raster = ref doc.previews[0].image
    Swag.require(raster.width == 320 and raster.height == 168)
}

// R12 linetype names are case-insensitive, including layer inheritance through ByLayer.
#test
{
    var source: String = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n"
    source += "0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLAYER\n70\n1\n"
    source += "0\nLAYER\n2\n0\n70\n0\n62\n7\n6\nContinuous\n0\nENDTAB\n0\nENDSEC\n"
    source += "0\nSECTION\n2\nENTITIES\n0\nLINE\n6\nByLayer\n8\n0\n"
    source += "10\n0\n20\n0\n11\n10\n21\n10\n0\nENDSEC\n0\nEOF\n"
    let path = Testing.tempFilePath("scope-dxf-linetypes-", ".dxf")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, source)
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "DXF")
    Swag.require(doc.previews.count == 1 and doc.previews[0].image.isValid())
}

// Negative authored angles wrap around zero while preserving a bounded arc preview.
#test
{
    var source: String = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n"
    source += "0\nSECTION\n2\nENTITIES\n0\nARC\n10\n0\n20\n0\n40\n10\n50\n-45\n51\n45\n"
    source += "0\nENDSEC\n0\nEOF\n"
    let path = Testing.tempFilePath("scope-dxf-negative-arc-", ".dxf")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, source)
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "DXF")
    Swag.require(doc.previews.count == 1 and doc.previews[0].image.isValid())
}

// Unbalanced TABLE records are incomplete and cannot produce a fitted drawing.
#test
{
    let entity         = "0\nSECTION\n2\nENTITIES\n0\nLINE\n10\n0\n20\n0\n11\n10\n21\n10\n0\nENDSEC\n0\nEOF\n"
    var source: String = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n"
    source += "0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLAYER\n0\nTABLE\n2\nLTYPE\n"
    source += "0\nENDTAB\n0\nENDSEC\n"
    let path = Testing.tempFilePath("scope-dxf-table-", ".dxf")
    defer discard catch File.delete(path)
    source.append(entity)
    discard expect File.writeAllText(path, source)
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.previews.isEmpty())
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().dxf_Incomplete))

    source = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n0\nENDSEC\n"
    source += "0\nSECTION\n2\nTABLES\n0\nENDTAB\n0\nENDSEC\n"
    source.append(entity)
    discard expect File.writeAllText(path, source)
    Swag.require(doc.open(path) and doc.previews.isEmpty())
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().dxf_Incomplete))
}
