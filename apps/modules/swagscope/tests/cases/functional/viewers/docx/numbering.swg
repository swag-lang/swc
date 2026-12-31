#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Word decimal, alphabetic and Roman numbering levels map to ordered HTML lists.
#test
{
    let source    = """
        <w:numbering>
        <w:abstractNum w:abstractNumId="0">
        <w:lvl w:ilvl="0"><w:start w:val="3"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>
        <w:lvl w:ilvl="1"><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/></w:lvl>
        <w:lvl w:ilvl="2"><w:numFmt w:val="upperRoman"/><w:lvlText w:val="%3."/></w:lvl>
        </w:abstractNum>
        <w:num w:numId="7"><w:abstractNumId w:val="0"/></w:num>
        </w:numbering>
        """
    let numbering = expect Docx.NumberingCatalog.parse(source)
    let decimal   = numbering.lookup("7", 0)
    let letters   = numbering.lookup("7", 1)
    let roman     = numbering.lookup("7", 2)
    Swag.require(not decimal.limited and decimal.tag == "ol" and decimal.type == "1" and decimal.start == 3)
    Swag.require(not letters.limited and letters.tag == "ol" and letters.type == "a")
    Swag.require(not roman.limited and roman.tag == "ol" and roman.type == "I")
    Swag.require(Docx.listMarker(28, "a", "(", ")") == "(ab)")
    Swag.require(Docx.listMarker(42, "i", "(", ")") == "(xlii)")
}

// A numbering instance can restart an abstract list or replace one level's style.
#test
{
    let source    = """
        <numbering>
        <abstractNum abstractNumId="0">
        <lvl ilvl="0"><start val="1"/><numFmt val="decimal"/><lvlText val="%1."/></lvl>
        </abstractNum>
        <num numId="7"><abstractNumId val="0"/><lvlOverride ilvl="0"><startOverride val="4"/></lvlOverride></num>
        <num numId="8"><abstractNumId val="0"/><lvlOverride ilvl="0"><lvl ilvl="0"><start val="2"/><numFmt val="lowerLetter"/><lvlText val="%1)"/></lvl></lvlOverride></num>
        <num numId="9"><abstractNumId val="0"/><lvlOverride ilvl="0"><startOverride val="6"/><lvl ilvl="0"><start val="2"/><numFmt val="upperRoman"/><lvlText val="%1."/></lvl></lvlOverride></num>
        </numbering>
        """
    let numbering = expect Docx.NumberingCatalog.parse(source)
    let restarted = numbering.lookup("7", 0)
    let replaced  = numbering.lookup("8", 0)
    let both      = numbering.lookup("9", 0)
    Swag.require(not restarted.limited and
                 restarted.tag == "ol" and
                 restarted.type == "1" and
                 restarted.start == 4)
    Swag.require(not replaced.limited and replaced.tag == "ol" and replaced.type == "a" and replaced.start == 2)
    Swag.require(not both.limited and both.tag == "ol" and both.type == "I" and both.start == 6)
}

// Numbering levels with a literal single-item label preserve that marker instead of defaulting to 1.
#test
{
    let numbering = expect Docx.NumberingCatalog.parse("""<numbering><abstractNum abstractNumId="0"><lvl ilvl="0"><numFmt val="decimal"/><lvlText val="179."/></lvl></abstractNum><num numId="1"><abstractNumId val="0"/></num></numbering>""")
    let style     = numbering.lookup("1", 0)
    Swag.require(not style.limited and style.markerStatic == "179.")
}

// Word bullet levels retain their common marker shape without trusting custom markup.
#test
{
    let source       = """
        <numbering>
        <abstractNum abstractNumId="4">
        <lvl ilvl="0"><numFmt val="bullet"/><lvlText val="▪"/></lvl>
        <lvl ilvl="1"><numFmt val="bullet"/><lvlText val="o"/></lvl>
        <lvl ilvl="2"><numFmt val="bullet"/><lvlText val="◆"/></lvl>
        <lvl ilvl="3"><numFmt val="bullet"/><lvlText val=""/></lvl>
        <lvl ilvl="4"><numFmt val="bullet"/><lvlText val=""/></lvl>
        <lvl ilvl="5"><numFmt val="bullet"/><lvlText val="-"/></lvl>
        <lvl ilvl="6"><numFmt val="bullet"/><lvlText val="·"/></lvl>
        </abstractNum>
        <num numId="2"><abstractNumId val="4"/></num>
        </numbering>
        """
    let numbering    = expect Docx.NumberingCatalog.parse(source)
    let square       = numbering.lookup("2", 0)
    let circle       = numbering.lookup("2", 1)
    let custom       = numbering.lookup("2", 2)
    let legacyDisc   = numbering.lookup("2", 3)
    let legacySquare = numbering.lookup("2", 4)
    let dash         = numbering.lookup("2", 5)
    let middleDot    = numbering.lookup("2", 6)
    Swag.require(not square.limited and square.tag == "ul" and square.type == "square")
    Swag.require(not circle.limited and circle.tag == "ul" and circle.type == "circle")
    Swag.require(custom.limited and custom.tag == "ul" and custom.type == "disc")
    Swag.require(not legacyDisc.limited and legacyDisc.type == "disc")
    Swag.require(not legacySquare.limited and legacySquare.type == "square")
    Swag.require(not dash.limited and dash.markerStatic == "-")
    Swag.require(not middleDot.limited and middleDot.markerStatic == "·")
}

// Unknown numbering references and formats are reported for the caller to disclose.
#test
{
    let numbering   = expect Docx.NumberingCatalog.parse("""
        <numbering>
        <abstractNum abstractNumId="1"><lvl ilvl="0"><numFmt val="chicago"/></lvl></abstractNum>
        <num numId="5"><abstractNumId val="1"/></num>
        </numbering>
        """)
    let unsupported = numbering.lookup("5", 0)
    let missing     = numbering.lookup("99", 0)
    Swag.require(unsupported.limited and unsupported.tag == "ol" and unsupported.type == "1")
    Swag.require(missing.limited)
}

// Malformed levels are rejected instead of silently changing list meaning.
#test
{
    var error: Swag.Error
    discard catch Docx.NumberingCatalog.parse("<numbering><abstractNum abstractNumId=\"1\"><lvl ilvl=\"9\"/></abstractNum></numbering>") into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Duplicate numbering IDs are rejected instead of making list references ambiguous.
#test
{
    var error: Swag.Error
    discard catch Docx.NumberingCatalog.parse("""
        <numbering>
        <abstractNum abstractNumId="1"><lvl ilvl="0"><numFmt val="decimal"/></lvl></abstractNum>
        <abstractNum abstractNumId="1"><lvl ilvl="0"><numFmt val="bullet"/></lvl></abstractNum>
        </numbering>
        """) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A missing nested definition inherits the closest available level from the same abstract list.
#test
{
    let numbering = expect Docx.NumberingCatalog.parse("""
        <numbering>
        <abstractNum abstractNumId="5"><lvl ilvl="0"><numFmt val="bullet"/><lvlText val="·"/></lvl></abstractNum>
        <num numId="22"><abstractNumId val="5"/></num>
        </numbering>
        """)
    let fallback  = numbering.lookup("22", 1)
    Swag.require(not fallback.limited and fallback.tag == "ul" and fallback.markerStatic == "·")
}

// A cached break before a numbered paragraph moves the list marker with its item.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>First item</w:t></w:r></w:p><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:lastRenderedPageBreak/><w:t>Second item</w:t></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdNumbering" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/numbering.xml"
    entries[2].plain.add("""<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-leading-list-break-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document     = expect Docx.Document.load(path)
    let split        = Utf8.indexOf(document.html, "</ol></div></div><hr>")
    let continuation = Utf8.indexOf(document.html, "<ol type=\"1\" start=\"1\"><li style=\"list-style:none;\"></li><li>")
    let item         = Utf8.indexOf(document.html, "Second item")
    Swag.require(split != Swag.U64.Max and continuation > split and item > continuation, document.html)
}

// An empty paragraph closes the HTML list but Word continues the same numbering ID afterward.
#test
{
    var entries: [3] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[0].plain.add("""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Second item</w:t></w:r></w:p><w:p/><w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Third item</w:t></w:r></w:p><w:sectPr/></w:body></w:document>""")
    entries[0].packed = entries[0].plain
    entries[1].name   = "word/_rels/document.xml.rels"
    entries[1].plain.add("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdNumbering" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>""")
    entries[1].packed = entries[1].plain
    entries[2].name   = "word/numbering.xml"
    entries[2].plain.add("""<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>""")
    entries[2].packed = entries[2].plain
    let path = Gui.Testing.tempFilePath("scope-word-list-gap-continues-", ".docx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let document = expect Docx.Document.load(path)
    Swag.require(Utf8.contains(document.html, "<ol type=\"1\"><li><p>Second item</p></li></ol><p style=\"min-height:1em;\"></p><ol type=\"1\" start=\"2\"><li><p>Third item</p></li></ol>"), document.html)
}
