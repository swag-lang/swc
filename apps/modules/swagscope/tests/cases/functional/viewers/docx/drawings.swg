#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// The text of an anchored rectangle is read once, from the branch that carries it, and the rectangle is drawn
// at its anchor with its fill opacity, its text insets and the paragraphs of its text box; the title keeps its text flow.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/anchored-text-box.docx"))
    let html     = document.html.toString()
    Swag.require(document.omittedImages == 0, html)
    Swag.require(not Utf8.contains(html, "FALLBACKTEXT"), html)

    // R1: behind the text, from the page's left edge, at a paragraph offset of -175895 EMU, 25 percent of #4472C4.
    Swag.require(Utf8.contains(html, "position:absolute;display:block;box-sizing:border-box;z-index:-1;width:600.00px;height:96.00px;left:0px;transform:translateY(-18.47px);background-color:rgba(68,114,196,0.25);padding:4.80px 9.60px 4.80px 9.60px;"), html)

    // The text box's table is a table at its own indent, and the title stays in its paragraph.
    let first = Utf8.indexOf(html, "Alpha Institute (AI)")
    Swag.require(first < html.count, html)
    Swag.require(Utf8.indexOf(html, "Alpha Institute (AI)", first + 1) >= html.count, html)
    Swag.require(Utf8.contains(html, "<table style=\"margin-left:266.67px;width:200.00px;max-width:100%;\"><tr><td style=\"width:185.60px;\">"), html)
    Swag.require(Utf8.contains(html, "T1 Title over a translucent box behind it"), html)

    // R2: in front of the text, 48 px right of the margin, an outline, no insets and no fill opacity.
    Swag.require(Utf8.contains(html, "z-index:1;width:288.00px;height:67.00px;margin-left:48.00px;transform:translateY(0.00px);background-color:rgba(255,192,0,1.00);border:2.00px solid #C00000;padding:0.00px 0.00px 0.00px 0.00px;"), html)
    Swag.require(Utf8.contains(html, "Gamma Lab"), html)
    Swag.require(Utf8.contains(html, "Delta Group"), html)
}

// DrawingML anchors can place the text within the rectangle without moving the rectangle.
#test
{
    let fixture = scopeTestFixturePath("docx/anchored-text-box.docx")
    let archive = expect Archive.Zip.load(fixture)
    let parts   = Package.PartReader{fixture, ref archive, "", ""}
    var source  = expect parts.text("word/document.xml")
    source.replace("<wps:bodyPr />", "<wps:bodyPr anchor=\"ctr\"/>")
    source.replace("bIns=\"0\"/>", "bIns=\"0\" anchor=\"b\"/>")

    var entries: [1] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add(source)
    entries[0].packed = entries[0].plain
    let path = Gui.Testing.tempFilePath("scope-word-anchored-text-alignment-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    let html     = document.html
    Swag.require(Utf8.contains(html, "display:flex;flex-direction:column;justify-content:center;box-sizing:border-box;z-index:-1;width:600.00px;height:96.00px;left:0px;"), html)
    Swag.require(Utf8.contains(html, "display:flex;flex-direction:column;justify-content:flex-end;box-sizing:border-box;z-index:1;width:288.00px;height:67.00px;"), html)
}

// Pictures the text runs around float to their side below the margin of the paragraph before, one between lines stands centered in the flow, and one behind the
// text is a layer that takes no room.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/floating-pictures.docx"))
    let html     = document.html.toString()
    Swag.require(Utf8.contains(html, "width:192.00px;height:144.00px;float:right;margin-left:12.00px;margin-right:0.00px;margin-bottom:0.00px;margin-top:0.00px;\"><img"), html)
    Swag.require(Utf8.contains(html, "width:144.00px;height:96.00px;float:left;margin-left:0.00px;margin-right:12.00px;"), html)
    Swag.require(Utf8.contains(html, "width:192.00px;height:96.00px;margin-left:auto;margin-right:auto;"), html)
    Swag.require(Utf8.contains(html, "z-index:-1;width:96.00px;height:72.00px;margin-left:384.00px;"), html)

    // The top right quarter fills the cropped frame, and a quarter turn swaps the sides the line leaves for the picture.
    Swag.require(Utf8.contains(html, "width:96.00px;height:96.00px;\"><img width=\"96\" height=\"96\" style=\"position:absolute;left:-96.00px;top:0.00px;width:192.00px;height:192.00px;"), html)
    Swag.require(Utf8.contains(html, "width:72.00px;height:96.00px;\"><span style=\"display:block;position:absolute;overflow:hidden;left:-12.00px;top:12.00px;width:96.00px;height:72.00px;transform:rotate(90.00deg);\">"), html)
    Swag.require(document.omittedImages == 0)
}

// A text box holds its own paragraphs and table, the paragraph around it goes on with its format, and the table that
// follows keeps its own borders.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/shapes.docx"))
    let html     = document.html.toString()
    Swag.require(document.omittedImages == 0, html)
    Swag.require(Utf8.contains(html, "float:right;margin-left:12.00px;margin-right:0.00px;margin-bottom:0.00px;margin-top:0.00px;background-color:rgba(255,242,204,1.00);border:1.33px solid #C00000;"), html)
    Swag.require(Utf8.contains(html, "<b>Boxed bold</b></span></p><table style=\"width:200.00px;max-width:100%;\"><tr><td style=\"width:85.60px;\">"), html)
    Swag.require(Utf8.contains(html, "<b>after the box: this text keeps its centered bold paragraph.</b>"), html)
    Swag.require(Utf8.contains(html, "<table style=\"width:266.67px;margin-left:auto;margin-right:auto;\"><tr><td style=\"border-top:1.0000px solid;"), html)

    // An ellipse, an arrow, a star and a rounded box in the line, then a line with an arrow head.
    Swag.require(countText(html, "src=\"data:image/svg+xml") == 5, html)
    Swag.require(Utf8.contains(html, ">Round</span>"), html)
    Swag.require(Utf8.contains(html, "z-index:1;width:288.00px;height:0.00px;margin-left:96.00px;transform:translateY(32.00px);"), html)
}

// A group places its shapes, its connector and its picture; an older VML text box and a horizontal rule are drawn too.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/group.docx"))
    let html     = document.html.toString()
    Swag.require(document.omittedImages == 0, html)
    Swag.require(Utf8.contains(html, "left:0.00px;top:0.00px;width:96.00px;height:48.00px;background-color:rgba(189,215,238,1.00);border:1.33px solid #1F3864;"), html)
    Swag.require(Utf8.contains(html, "left:240.00px;top:0.00px;width:144.00px;height:96.00px;display:flex;flex-direction:column;justify-content:center;"), html)
    Swag.require(countText(html, "src=\"data:image/svg+xml") == 2 and countText(html, "src=\"data:image/png") == 1, html)
    Swag.require(Utf8.contains(html, "<div style=\"border-top:1px solid #A0A0A0;margin:4px 0;\"></div>"), html)
    Swag.require(Utf8.contains(html, "width:200.00px;height:53.00px;float:right;"), html)
    Swag.require(countText(html, "Legacy box") == 1 and countText(html, ">Start</span>") == 1, html)
}

// A chart is drawn at its size in the line with its labels.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/chart.docx"))
    let html     = document.html.toString()
    Swag.require(document.omittedImages == 0, html)
    Swag.require(Utf8.contains(html, "width:480.00px;height:288.00px;"), html)
    Swag.require(countText(html, "src=\"data:image/png") == 1 and
                 Utf8.contains(html, ">Tue</span>") and
                 Utf8.contains(html, ">Visits</span>"),
                 html)
}

private func countText(text, part: string)->u64
{
    var count = 0_u64
    var at    = Utf8.indexOf(text, part)
    while at < text.count
    {
        count += 1
        at    = Utf8.indexOf(text, part, at + part.count)
    }

    return count
}
