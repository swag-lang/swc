#global private

using Core, Gui, Gui.Testing, Viewers

// Pictures, shapes and groups of a cell keep their place and stay out of its text, and unsafe or
// damaged drawings are left out.
#test
{
    var nested: String
    for 20
    {
        nested += "<g>"
    }

    nested += """<rect style-name="box" x="1in" y="1in" width="1in" height="1in"/>"""
    for 20
    {
        nested += "</g>"
    }

    let worksheet = Format.toString("""
        <document-content><automatic-styles>
          <style name="box" family="graphic"><graphic-properties stroke="none" fill="solid" fill-color="#ff8000"/></style>
          <style name="pointer" family="graphic"><graphic-properties stroke="solid" stroke-color="#0000ff" marker-end="Arrow" marker-end-width="0.1in"/></style>
          <style name="red" family="text"><text-properties color="#cc0000" font-weight="bold"/></style>
        </automatic-styles><body><spreadsheet><table name="Plan">
          <shapes>
            <frame x="1in" y="2in" width="1in" height="0.5in"><image href="Pictures/dot.png"/></frame>
            <line style-name="pointer" x1="2in" y1="1in" x2="1in" y2="1in"/>
            <frame x="0" y="0" width="1in" height="1in"><image href="../Pictures/dot.png"/></frame>
            <frame x="0" y="0" width="1in" height="1in"><image href="https://example.test/dot.png"/></frame>
            <rect style-name="box" x="1in" y="nowhere" width="1in" height="1in"/>
            %
          </shapes>
          <table-row><table-cell><p>Value</p>
            <custom-shape style-name="box" x="0.5in" y="0.25in" width="1in" height="0.5in" end-cell-address="Plan.C4" end-x="0.1in" end-y="0.2in">
              <title>Not the text</title><p>Read <span style-name="red">this</span></p><p>twice</p><enhanced-geometry type="diamond" mirror-vertical="true"/></custom-shape>
            <g><circle style-name="box" x="0" y="0" width="0.5in" height="0.5in"/><rect style-name="box" x="1in" y="0" width="0.5in" height="0.5in"/></g>
          </table-cell></table-row>
        </table></spreadsheet></body></document-content>""", nested)
    let parts     = [{name: "mimetype", value: "application/vnd.oasis.opendocument.spreadsheet"},
                     {name: "content.xml", value: worksheet.toString()}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.name
        entry.plain.add(part.value)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    var dot: ZipFixtureEntry
    dot.name   = "Pictures/dot.png"
    dot.plain  = expect File.readAllBytes(scopeTestFixturePath("png/appicon.png"))
    dot.packed = dot.plain
    entries.add(#move dot)
    let path = tempFilePath("scope-ods-drawings-", ".ods")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require((unwrap sheet.cellAt({0, 0})).text == "Value")
    Swag.require(sheet.pictures.count == 5 and sheet.simplifiedStyles)
    Swag.require(sheet.pictures[0].image.isValid())
    let arrow = ref sheet.pictures[1].shape
    Swag.require(arrow.segment and arrow.ends[0].x == 1 and arrow.ends[1].x == 0 and arrow.line == 0xFF0000FF)
    Swag.require(arrow.arrows[0] == 0 and arrow.arrows[1] > 0)
    let diamond = ref sheet.pictures[2].shape
    Swag.require(diamond.corners.count == 4 and
                 diamond.corners[0].y == 1 and
                 diamond.fill == 0xFFFF8000 and
                 not diamond.line)
    Swag.require(diamond.text.text == "Read this\ntwice" and diamond.palette[0] == 0xFFCC0000)
    Swag.require(sheet.pictures[2].lastColumn() == 2 and sheet.pictures[3].shape.ellipse)
}
