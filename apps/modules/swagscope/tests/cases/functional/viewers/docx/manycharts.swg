#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// A document may hold any number of charts: nine of them are all drawn.
#test
{
    let fixture = scopeTestFixturePath("docx/layout/chart.docx")
    let archive = expect Archive.Zip.load(fixture)
    let parts   = Package.PartReader{fixture, ref archive, "", ""}
    let source  = expect parts.text("word/document.xml")
    let chart   = expect parts.text("word/charts/chart1.xml")

    let first = Utf8.indexOf(source.toString(), "<w:p><w:r><w:drawing>")
    let last  = Utf8.indexOf(source.toString(), "</w:drawing></w:r></w:p>") + "</w:drawing></w:r></w:p>".count
    let frame = source.toString()[first until last]
    var frames, relationships: String
    for index in 9
    {
        var other = String.from(frame)
        other.replace("r:id=\"rChart\"", Format.toString("r:id=\"rChart%\"", index + 1))
        frames += other
        relationships += Format.toString("<Relationship Id=\"rChart%\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart\" Target=\"charts/chart1.xml\"/>", index + 1)
    }

    var body = String.from(source.toString()[0 until first])
    body += frames
    body += source.toString()[last until source.count]
    var links = String.from("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">")
    links += relationships
    links += "</Relationships>"

    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add(body)
    entries[1].name = "word/_rels/document.xml.rels"
    entries[1].plain.add(links)
    entries[2].name = "word/charts/chart1.xml"
    entries[2].plain.add(chart)
    for ref entry in entries
    {
        entry.packed = entry.plain
    }

    let path = Gui.Testing.tempFilePath("scope-word-many-charts-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html.toString()
    Swag.require(document.omittedImages == 0, html)
    var drawn = 0_u32
    var rest  = html
    for
    {
        let at = Utf8.indexOf(rest, "src=\"data:image/png")
        if at >= rest.count
        {
            break
        }

        drawn += 1
        rest = rest[at + 1 until rest.count]
    }

    Swag.require(drawn == 9, Format.toString("% charts drawn", drawn))
}
