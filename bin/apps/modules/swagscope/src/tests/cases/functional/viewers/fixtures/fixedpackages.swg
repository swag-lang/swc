#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

private func fixedPart(name, contents: string)->ZipFixtureEntry
{
    var result: #returntype
    result.name = name
    result.plain.add(contents)
    result.packed = result.plain
    return result
}

// Store the second authored page first in the archive to distinguish page order from file order.
private func buildFixedPackage(markupNamespace: string)->Array!{u8}
{
    const PartTypes = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="fdseq" ContentType="application/vnd.ms-package.xps-fixeddocumentsequence+xml"/>
          <Default Extension="fdoc" ContentType="application/vnd.ms-package.xps-fixeddocument+xml"/>
          <Default Extension="fpage" ContentType="application/vnd.ms-package.xps-fixedpage+xml"/>
        </Types>
        """
    let relations = Format.toString("""
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="fixed" Type="%/fixedrepresentation" Target="/FixedDocumentSequence.fdseq"/>
        </Relationships>
        """, markupNamespace)
    let sequence  = Format.toString("""
        <FixedDocumentSequence xmlns="%"><DocumentReference Source="/Documents/1/Fixed.fdoc"/></FixedDocumentSequence>
        """, markupNamespace)
    let document  = Format.toString("""
        <FixedDocument xmlns="%">
          <PageContent Source="Pages/2.fpage"/>
          <PageContent Source="Pages/1.fpage"/>
        </FixedDocument>
        """, markupNamespace)
    let first     = Format.toString("""
        <FixedPage xmlns="%" xml:lang="en-US" Width="480" Height="320">
          <Path Fill="#FF315D85" Data="M 12,24 L 132,24 132,60 12,60 Z"/>
        </FixedPage>
        """, markupNamespace)
    let last      = Format.toString("""
        <FixedPage xmlns="%" xml:lang="en-US" Width="320" Height="480">
          <Path Fill="#FF216A56" Data="M 24,12 L 60,12 60,132 24,132 Z"/>
        </FixedPage>
        """, markupNamespace)
    let parts     = [fixedPart("[Content_Types].xml", PartTypes),
                     fixedPart("_rels/.rels", relations),
                     fixedPart("Documents/1/Pages/1.fpage", last),
                     fixedPart("FixedDocumentSequence.fdseq", sequence),
                     fixedPart("Documents/1/Fixed.fdoc", document),
                     fixedPart("Documents/1/Pages/2.fpage", first)]
    return buildZipEntries(parts)
}

// Fixed-layout packages currently remain inspectable as Archive members.
#test
{
    const Formats = [{suffix: ".xps", url: "http://schemas.microsoft.com/xps/2005/06"},
                     {suffix: ".oxps", url: "http://schemas.openxps.org/oxps/v1.0"}]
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

        var host: Testing.HeadlessHost
        let window = createFramedViewerWindow(ref host, false)
        defer host.shutdown()
        window.openFile(fileName, remember: false)
        completeQueuedViewerFile(ref host, window)
        let explorer = unwrap window.explorer
        completeExplorer(ref host, explorer)
        Swag.require(window.isExploring() and explorer.listing.isArchive, format.suffix)
        Swag.require(Path.equals(explorer.listing.path, fileName) and explorer.listing.archive.tryFindEntry("Documents/1/Pages/2.fpage"))
    }
}
