#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

private func fixedPart(name, contents: string)->ZipFixtureEntry
{
    var result: #returntype
    result.name = name
    result.plain.add(contents)
    result.packed = result.plain
    return result
}

// Store the second authored page first in the archive to distinguish page order from file order.
private const XpsFixtureNamespace     = "http://schemas.microsoft.com/xps/2005/06"
private const OpenXpsFixtureNamespace = "http://schemas.openxps.org/oxps/v1.0"

private func buildFixedPackage(markupNamespace: string, secondMarkup: string = "", firstPagePath: string = "Pages/2.fpage", relationshipMode: string = "Internal")->Array!{u8}
{
    let mime      = markupNamespace == XpsFixtureNamespace ? "application/vnd.ms-package.xps" : "application/vnd.openxps"
    let partTypes = Format.toString("""
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="fdseq" ContentType="%-fixeddocumentsequence+xml"/>
          <Default Extension="fdoc" ContentType="%-fixeddocument+xml"/>
          <Default Extension="fpage" ContentType="%-fixedpage+xml"/>
        </Types>
        """, mime, mime, mime)
    let relations = Format.toString("""
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="fixed" Type="%/fixedrepresentation" Target="/FixedDocumentSequence.fdseq" TargetMode="%"/>
        </Relationships>
        """, markupNamespace, relationshipMode)
    let sequence  = Format.toString("""
        <FixedDocumentSequence xmlns="%"><DocumentReference Source="/Documents/1/Fixed.fdoc"/></FixedDocumentSequence>
        """, markupNamespace)
    let document  = Format.toString("""
        <FixedDocument xmlns="%">
          <PageContent Source="%"/>
          <PageContent Source="Pages/1.fpage"/>
        </FixedDocument>
        """, markupNamespace, firstPagePath)
    let first     = Format.toString("""
        <FixedPage xmlns="%" xml:lang="en-US" Width="480" Height="320">
          <Path Fill="#FF315D85" Data="M 12,24 L 132,24 132,60 12,60 Z"/>
        </FixedPage>
        """, markupNamespace)
    let last      = Format.toString("""
        <FixedPage xmlns="%" xml:lang="en-US" Width="320" Height="480">
          <Path Fill="#FF216A56" Data="M 24,12 L 60,12 60,132 24,132 Z"/>%
        </FixedPage>
        """, markupNamespace, secondMarkup)
    let parts     = [fixedPart("[Content_Types].xml", partTypes),
                     fixedPart("_rels/.rels", relations),
                     fixedPart("Documents/1/Pages/1.fpage", last),
                     fixedPart("FixedDocumentSequence.fdseq", sequence),
                     fixedPart("Documents/1/Fixed.fdoc", document),
                     fixedPart("Documents/1/Pages/2.fpage", first)]
    return buildZipEntries(parts)
}

// Binary reads authored pages in package order. Archive still opens first and Hex is available.
#test
{
    const Formats = [{suffix: ".xps", url: XpsFixtureNamespace, name: "XPS"},
                     {suffix: ".oxps", url: OpenXpsFixtureNamespace, name: "OpenXPS"}]
    for format in Formats
    {
        let fileName = Testing.tempFilePath("scope-fixed-package-", format.suffix)
        defer discard catch File.delete(fileName)
        let bytes = buildFixedPackage(format.url)
        discard expect File.writeAllBytes(fileName, bytes.toSlice())
        let archive  = expect Archive.Zip.load(fileName)
        let parts    = Package.PartReader{fileName, ref archive, "Invalid fixed package fixture", "Fixed package fixture is too large"}
        let root     = expect parts.text("_rels/.rels")
        let sequence = expect parts.text("FixedDocumentSequence.fdseq")
        let document = expect parts.text("Documents/1/Fixed.fdoc")
        let earlier  = unwrap archive.tryFindEntry("Documents/1/Pages/1.fpage")
        let later    = unwrap archive.tryFindEntry("Documents/1/Pages/2.fpage")
        Swag.require(earlier.localOffset < later.localOffset)
        let relationship = Format.toString("%/fixedrepresentation", format.url)
        Swag.require(Utf8.contains(root.toString(), relationship.toString()))
        Swag.require(Utf8.contains(sequence, "Source=\"/Documents/1/Fixed.fdoc\""))
        Swag.require(Utf8.indexOf(document, "Pages/2.fpage") < Utf8.indexOf(document, "Pages/1.fpage"))
        let wide = expect parts.text("Documents/1/Pages/2.fpage")
        let tall = expect parts.text("Documents/1/Pages/1.fpage")
        Swag.require(Utf8.contains(wide, "Width=\"480\" Height=\"320\"") and Utf8.contains(wide, "#FF315D85"))
        Swag.require(Utf8.contains(tall, "Width=\"320\" Height=\"480\"") and Utf8.contains(tall, "#FF216A56"))

        var decoded: Binary.Document
        Swag.require(decoded.open(fileName) and decoded.kind == .Zip and decoded.report.formatName == format.name)
        var pageOffsets:     Array!{u64}
        var widths, heights: Array!{f32}
        for ref row in decoded.report.rows
        {
            if row.kind == .Group and
               (row.value == "Documents/1/Pages/2.fpage" or row.value == "Documents/1/Pages/1.fpage") and
               row.open
            {
                pageOffsets.add(row.offset)
            }
            else if row.label == "Width" or row.label == "Height"
            {
                let dimension = expect StrConv.toF32(row.value)
                if row.label == "Width"
                {
                    widths.add(dimension)
                }
                else
                {
                    heights.add(dimension)
                }
            }
        }

        Swag.require(pageOffsets.count == 2 and
                     pageOffsets[0] == later.localOffset and
                     pageOffsets[1] == earlier.localOffset)
        Swag.require(widths.count == 2 and widths[0] == 480 and widths[1] == 320)
        Swag.require(heights.count == 2 and heights[0] == 320 and heights[1] == 480)
        Swag.require(decoded.previews.count == 2)
        let landscape = ref decoded.previews[0].image
        let portrait  = ref decoded.previews[1].image
        Swag.require(landscape.width == 320 and landscape.height == 213)
        Swag.require(portrait.width == 213 and portrait.height == 320)
        Swag.require(landscape.pixelColor(20, 30) == Color.fromRgb(49, 93, 133))
        Swag.require(portrait.pixelColor(30, 20) == Color.fromRgb(33, 106, 86))
        Swag.require(landscape.pixelColor(2, 2) == Color.fromArgb(Argb.White))

        var host: Testing.HeadlessHost
        let window = createFramedViewerWindow(ref host, false)
        defer host.shutdown()
        window.openFile(fileName, remember: false)
        completeQueuedViewerFile(ref host, window)
        let explorer = unwrap window.explorer
        completeExplorer(ref host, explorer)
        Swag.require(window.isExploring() and explorer.listing.isArchive, format.suffix)
        Swag.require(Path.equals(explorer.listing.path, fileName) and explorer.listing.archive.tryFindEntry("Documents/1/Pages/2.fpage"))

        window.setFileViewer(fileName, "archive", "binary")
        window.openFile(fileName, remember: false)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.currentView is Binary.Panel)
        let binary = assume cast(*Binary.Panel, window.currentView)
        binary.loadTask.wait()
        host.fireTimers()
        Swag.require(binary.doc.report.formatName == format.name)
        window.setFileViewer(fileName, "archive", "hex")
        window.openFile(fileName, remember: false)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.currentView is Hex.Panel)
    }
}

// A page with unsupported or damaged content stays listed even when it cannot produce a preview.
#test
{
    const Glyphs  = """<Glyphs FontUri="https://example.invalid/remote.odttf" UnicodeString="Omitted"/>"""
    const Polygon = """<Path Fill="#FF216A56" Data="M 24,12 L 60,12 60,132 24,132 Z"/>"""
    var excess: String
    for 128
    {
        excess += Polygon
    }

    let texts = Binary.texts()
    let file  = Testing.tempFilePath("scope-fixed-omission-", ".oxps")
    defer discard catch File.delete(file)
    for scenario in [{markup: Glyphs, note: texts.xps_OmittedPreview},
                     {markup: "<Glyphs>", note: texts.xps_InvalidPage},
                     {markup: excess.toString(), note: texts.xps_InspectionLimit}]
    {
        let bytes = buildFixedPackage(OpenXpsFixtureNamespace, secondMarkup: scenario.markup)
        discard expect File.writeAllBytes(file, bytes.toSlice())
        var doc: Binary.Document
        Swag.require(doc.open(file) and doc.report.formatName == "OpenXPS")
        Swag.require(doc.previews.count == 1)
        let report = doc.report.toText()
        Swag.require(Utf8.contains(report, "Documents/1/Pages/1.fpage") and Utf8.contains(report, scenario.note))
    }
}

// A package root can reference only a local part. An escaping page path cannot replace it.
#test
{
    let file = Testing.tempFilePath("scope-fixed-path-", ".xps")
    defer discard catch File.delete(file)
    let external = buildFixedPackage(XpsFixtureNamespace, relationshipMode: "External")
    let escaping = buildFixedPackage(XpsFixtureNamespace, firstPagePath: "../../../Pages/2.fpage")
    let usable   = buildFixedPackage(XpsFixtureNamespace)
    for bytes in [external.toSlice(), escaping.toSlice(), usable.toSlice()[until usable.count - 6]]
    {
        discard expect File.writeAllBytes(file, bytes)
        var doc: Binary.Document
        Swag.require(doc.open(file) and doc.kind == .Zip and doc.report.formatName == "ZIP")
        Swag.require(doc.previews.isEmpty() and Utf8.contains(doc.report.toText(), Binary.texts().xps_InvalidPackage))
    }
}
