#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// A slide may hold any number of charts: a dashboard of nine opens and draws them all.
#test
{
    let fixture = scopeTestFixturePath("pptx/pie-chart.pptx")
    let archive = expect Archive.Zip.load(fixture)
    let parts   = Package.PartReader{fixture, ref archive, "", ""}
    let slide   = expect parts.text("ppt/slides/slide1.xml")
    let links   = expect parts.text("ppt/slides/_rels/slide1.xml.rels")
    let chart   = expect parts.text("ppt/charts/chart1.xml")

    let first = Utf8.indexOf(slide.toString(), "<p:graphicFrame>")
    let last  = Utf8.indexOf(slide.toString(), "</p:graphicFrame>") + "</p:graphicFrame>".count
    let frame = slide.toString()[first until last]
    var frames, relationships: String
    for index in 9
    {
        var other = String.from(frame)
        other.replace("rIdChart1", Format.toString("rIdChart%", index + 1))
        frames += other
        relationships += Format.toString("<Relationship Id=\"rIdChart%\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart\" Target=\"../charts/chart1.xml\"/>", index + 1)
    }

    var page = String.from(slide.toString()[0 until first])
    page += frames
    page += slide.toString()[last until slide.count]
    var pageLinks = String.from("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">")
    pageLinks += relationships
    pageLinks += "</Relationships>"

    var entries: [5] ZipFixtureEntry
    entries[0].name = "ppt/presentation.xml"
    entries[0].plain.add(expect parts.text("ppt/presentation.xml"))
    entries[1].name = "ppt/_rels/presentation.xml.rels"
    entries[1].plain.add(expect parts.text("ppt/_rels/presentation.xml.rels"))
    entries[2].name = "ppt/slides/slide1.xml"
    entries[2].plain.add(page)
    entries[3].name = "ppt/slides/_rels/slide1.xml.rels"
    entries[3].plain.add(pageLinks)
    entries[4].name = "ppt/charts/chart1.xml"
    entries[4].plain.add(chart)
    for ref entry in entries
    {
        entry.packed = entry.plain
    }

    let path = Gui.Testing.tempFilePath("scope-slides-many-charts-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let deck = expect Pptx.Presentation.load(path)
    Swag.require(not deck.slides[0].simplified)
    let canvas = deck.slides[0].canvasHtml(deck.width, deck.height)
    var drawn = 0_u32
    var rest  = canvas.toString()
    for
    {
        let at = Utf8.indexOf(rest, "data:image/png;base64,")
        if at >= rest.count
        {
            break
        }

        drawn += 1
        rest = rest[at + 1 until rest.count]
    }

    Swag.require(drawn == 9, Format.toString("% charts drawn", drawn))
}
