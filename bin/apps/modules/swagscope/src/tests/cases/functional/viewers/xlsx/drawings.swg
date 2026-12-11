#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Embedded worksheet images keep their authored anchor and stay above the frozen cells.
#test
{
    var mark = Image.create(4, 4, .BGRA8)
    let ink  = Color.fromRgb(192, 27, 85)
    mark.fill(ink)
    let encoded = expect mark.encode(".png")

    let parts = [
        {part: "xl/workbook.xml",                    source: "<workbook><sheets><sheet name='Sheet' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",         source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/worksheets/sheet.xml",            source: "<worksheet><sheetViews><sheetView><pane xSplit='1' ySplit='1' state='frozen'/></sheetView></sheetViews><sheetData><row r='1'/><row r='2'/><row r='120'/></sheetData><drawing id='d'/></worksheet>"},
        {part: "xl/worksheets/_rels/sheet.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml",            source: """
            <xdr:wsDr>
              <xdr:twoCellAnchor editAs='oneCell'>
                <xdr:from><xdr:col>0</xdr:col><xdr:colOff>95250</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>38100</xdr:rowOff></xdr:from>
                <xdr:to><xdr:col>1</xdr:col><xdr:row>1</xdr:row></xdr:to>
                <xdr:pic><a:blipFill><a:blip r:embed='p'/></a:blipFill><xdr:spPr><a:xfrm><a:ext cx='114300' cy='114300'/></a:xfrm></xdr:spPr></xdr:pic>
              </xdr:twoCellAnchor>
              <xdr:oneCellAnchor>
                <xdr:from><xdr:col>1</xdr:col><xdr:row>1</xdr:row></xdr:from>
                <xdr:ext cx='95250' cy='95250'/>
                <xdr:pic><a:blip r:embed='external'/></xdr:pic>
              </xdr:oneCellAnchor>
            </xdr:wsDr>"""},
        {part: "xl/drawings/_rels/drawing.xml.rels", source: """
            <Relationships>
              <Relationship Id='p' Type='local/image' Target='../media/mark.png'/>
              <Relationship Id='external' Type='local/image' Target='https://example.invalid/mark.png' TargetMode='External'/>
            </Relationships>"""}]
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    var entry: ZipFixtureEntry
    entry.name   = "xl/media/mark.png"
    entry.plain  = encoded.toArray()
    entry.packed = entry.plain
    entries.add(#move entry)
    let path = Gui.Testing.tempFilePath("scope-worksheet-picture-", ".xlsx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.sheets[0].pictures.count == 1)
    Swag.require(workbook.sheets[0].pictures[0].image.pixelColor(0, 0) == ink)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    Swag.require(grid.sheet!.pictures[0].bounds(grid) == Math.Rectangle{10, 4, 12, 12})

    let cellRect = grid.cellRect({0, 0}, {0, 0})
    let point    = grid.localToSurface(Math.Point{cellRect.x + 16, cellRect.y + 10})
    let frame    = host.render(window)
    Swag.require(frame.pixelColor(cast(s32, point.x), cast(s32, point.y)) == ink)

    grid.originY = grid.rowOffsets[20]
    grid.syncScroll()
    let scrolled = host.render(window)
    Swag.require(scrolled.pixelColor(cast(s32, point.x), cast(s32, point.y)) == ink)
}

// A saved worksheet shape keeps its text, fill and local workbook link.
#test
{
    struct Part {name: string; xml: string}
    let parts: [7] Part = [
        {"xl/workbook.xml",                    "<workbook><sheets><sheet name='Home' id='h'/><sheet name='Details' id='d'/></sheets></workbook>"},
        {"xl/_rels/workbook.xml.rels",         """
            <Relationships>
              <Relationship Id="h" Type="local/worksheet" Target="worksheets/home.xml"/>
              <Relationship Id="d" Type="local/worksheet" Target="worksheets/details.xml"/>
            </Relationships>"""},
        {"xl/worksheets/home.xml",             "<worksheet><cols><col min='1' max='4' width='12'/></cols><sheetData><row r='7'/></sheetData><drawing id='drawing'/></worksheet>"},
        {"xl/worksheets/details.xml",          "<worksheet><sheetData><row r='2'><c r='B2' t='inlineStr'><is><t>Saved destination</t></is></c></row></sheetData></worksheet>"},
        {"xl/worksheets/_rels/home.xml.rels",  "<Relationships><Relationship Id='drawing' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {"xl/drawings/drawing.xml",            """
            <xdr:wsDr>
              <xdr:oneCellAnchor>
                <xdr:from><xdr:col>0</xdr:col><xdr:row>1</xdr:row></xdr:from>
                <xdr:ext cx="1428750" cy="381000"/>
                <xdr:sp>
                  <xdr:nvSpPr><xdr:cNvPr id="1" name="Details"><a:hlinkClick r:id="link"/></xdr:cNvPr></xdr:nvSpPr>
                  <xdr:spPr>
                    <a:prstGeom prst="roundRect"/>
                    <a:solidFill><a:srgbClr val="A0C6E8"/></a:solidFill>
                  </xdr:spPr>
                  <xdr:txBody><a:bodyPr anchor="ctr"/><a:p>
                    <a:pPr algn="ctr"/><a:r><a:rPr b="1" sz="1100"/><a:t>See details</a:t></a:r>
                  </a:p></xdr:txBody>
                </xdr:sp>
                <xdr:clientData/>
              </xdr:oneCellAnchor>
              <xdr:twoCellAnchor editAs="absolute">
                <xdr:from><xdr:col>1</xdr:col><xdr:row>0</xdr:row></xdr:from>
                <xdr:to><xdr:col>2</xdr:col><xdr:row>1</xdr:row></xdr:to>
                <xdr:sp><xdr:spPr>
                  <a:xfrm rot="5400000"><a:off x="2286000" y="1143000"/><a:ext cx="762000" cy="285750"/></a:xfrm>
                  <a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="1E8054"/></a:solidFill>
                </xdr:spPr></xdr:sp>
                <xdr:clientData/>
              </xdr:twoCellAnchor>
            </xdr:wsDr>"""},
        {"xl/drawings/_rels/drawing.xml.rels", "<Relationships><Relationship Id='link' Type='local/hyperlink' Target='#Details!B2'/></Relationships>"}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.name
        entry.plain.add(part.xml)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-xlsx-shapes-", ".xlsx")
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, path, true, 620, 420)
    let view    = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap view.grid
    let drawing = ref grid.sheet!.pictures[0]
    Swag.require(drawing.shape.present and
                 drawing.shape.round and
                 drawing.shape.horizontal == .Center and
                 drawing.shape.text.text == "See details")
    Swag.require(drawing.shape.fill == 0xFFA0C6E8 and drawing.shape.link == "Details!B2")
    let rect  = drawing.bounds(grid)
    let data  = grid.dataRect()
    var point = grid.localToSurface(Math.Point{data.x + rect.right() - 12, data.y + rect.y + 8})
    let frame = host.render(window)
    Swag.require(frame.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb == 0xFFA0C6E8)
    let worksheet = grid.sheet
    Swag.require(worksheet.pictures.count == 2)
    let rotated = ref worksheet.pictures[1]
    let fixed   = rotated.bounds(grid)
    Swag.require(fixed == Math.Rectangle{240, 120, 80, 30} and rotated.shape.rotation == 90)
    Swag.require(rotated.shape.contains(fixed, {280, 100}) and not rotated.shape.contains(fixed, {245, 135}))
    let green = grid.localToSurface(Math.Point{data.x + 280, data.y + 100})
    Swag.require(frame.pixelColor(cast(s32, green.x), cast(s32, green.y)).argb == 0xFF1E8054)
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    Swag.require(view.sheet == 1 and
                 view.grid.selected.label() == "B2" and
                 view.grid.selectedText() == "Saved destination")
}

// A drawing keeps its resolved fill, paragraph alignment and separate inline text colors.
#test
{
    var theme = Package.OfficeTheme.defaults()
    theme.colors[4] = "204080"
    let source = """
        <xdr:sp>
          <xdr:spPr><a:prstGeom prst="rect"/>
            <a:gradFill><a:gsLst>
              <a:gs pos="0"><a:schemeClr val="accent1"><a:tint val="50000"/></a:schemeClr></a:gs>
              <a:gs pos="100000"><a:schemeClr val="accent1"/></a:gs>
            </a:gsLst><a:lin ang="5400000"/></a:gradFill>
            <a:ln><a:noFill/></a:ln>
          </xdr:spPr>
          <xdr:txBody><a:bodyPr wrap="none"/>
            <a:p><a:pPr algn="ctr"><a:defRPr b="1"/></a:pPr>
              <a:r><a:rPr><a:solidFill><a:srgbClr val="C52B46"/></a:solidFill></a:rPr><a:t>First</a:t></a:r>
              <a:r><a:rPr b="0"><a:solidFill><a:srgbClr val="29729B"/></a:solidFill></a:rPr><a:t>Second</a:t></a:r>
            </a:p>
          </xdr:txBody>
        </xdr:sp>"""
    var shape  = Xlsx.readWorksheetShape(source, ref theme, [])
    Swag.require(shape.present and shape.horizontal == .Center and not shape.wrap and shape.line == 0)
    Swag.require(shape.gradient.stops.count == 2 and shape.gradient.angle == 90)
    Swag.require(shape.gradient.stops[0].color.argb == Color.lighter(Color.fromArgb(0xFF204080), 0.5).argb)
    Swag.require(shape.gradient.stops[1].color.argb == 0xFF204080)
    Swag.require(shape.palette[0] == 0xFFC52B46 and shape.palette[1] == 0xFF29729B)
    shape.text.compute()
    Swag.require(shape.text.chunks.count == 2 and
                 shape.text.chunks[0].colorIdx == 1 and
                 shape.text.chunks[1].colorIdx == 2)
}

// An equation in a worksheet drawing paints its exponent and a stacked fraction.
#test
{
    let source = """
        <xdr:sp><xdr:spPr><a:prstGeom prst="rect"/>
          <a:solidFill><a:srgbClr val="E1EED4"/></a:solidFill>
        </xdr:spPr><xdr:txBody><a:bodyPr/><a:p>
          <mc:AlternateContent><mc:Choice Requires="a14"><a14:m><m:oMathPara><m:oMath>
            <m:sSup><m:e><m:r><m:t>𝑥</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup>
            <m:r><m:t>=</m:t></m:r>
            <m:f><m:num><m:r><m:t>12</m:t></m:r></m:num><m:den><m:r><m:t>3</m:t></m:r></m:den></m:f>
          </m:oMath></m:oMathPara></a14:m></mc:Choice><mc:Fallback/></mc:AlternateContent>
        </a:p></xdr:txBody></xdr:sp>"""
    let theme  = Package.OfficeTheme.defaults()
    var shape  = Xlsx.readWorksheetShape(source, ref theme, [])
    Swag.require(shape.present and shape.text.isEmpty() and not shape.equation.isEmpty())
    Swag.require(shape.equation.retainedBytes() > 0)

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/monthly-budget.xlsx"), true, width: 1200, height: 900)
    let view    = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap view.grid
    let drawing = ref grid.sheet!.pictures[0]
    drawing.shape = #move shape
    let bounds = drawing.bounds(grid)
    let data   = grid.dataRect()
    let center = grid.localToSurface(Math.Point{bounds.horzCenter() + data.x, bounds.vertCenter() + data.y})
    let frame  = host.render(window)

    var above = false
    var below = false
    var bar   = false
    for dy in -28_s32 until 28
    {
        var run = 0_u32
        for dx in -30_s32 until 40
        {
            let ink = frame.pixelColor(cast(s32, center.x) + dx, cast(s32, center.y) + dy)
            if ink.r < 90 and ink.g < 90 and ink.b < 90
            {
                above = above or dy < -4
                below = below or dy > 4
                run   += 1
                bar   = bar or run >= 11
            }
            else
            {
                run = 0
            }
        }
    }

    Swag.require(above and below and bar)
}
