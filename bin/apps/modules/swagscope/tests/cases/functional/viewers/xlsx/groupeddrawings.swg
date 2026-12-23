#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

private func drawingWorkbook(drawing: string)->String
{
    let parts = [
        {part: "xl/workbook.xml",                    source: "<workbook><sheets><sheet name='Sheet' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",         source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/worksheets/sheet.xml",            source: "<worksheet><sheetViews><sheetView showGridLines='0'/></sheetViews><sheetData><row r='20'><c r='H20'><v>1</v></c></row></sheetData><drawing id='d'/></worksheet>"},
        {part: "xl/worksheets/_rels/sheet.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml",            source: drawing},
        {part: "xl/drawings/_rels/drawing.xml.rels", source: "<Relationships><Relationship Id='vector' Type='local/image' Target='../media/vector.emf'/></Relationships>"},
        {part: "xl/media/vector.emf",                source: "a metafile that no decoder claims"}]
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-xlsx-groups-", ".xlsx")
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}

// Groups place their children by scale, flips and rotation. Triangles, flips, straight and elbow connectors
// follow their saved geometry.
#test
{
    const Drawing = """
        <xdr:wsDr>
          <xdr:absoluteAnchor><xdr:pos x="381000" y="381000"/><xdr:ext cx="1905000" cy="952500"/>
            <xdr:grpSp><xdr:nvGrpSpPr/>
              <xdr:grpSpPr><a:xfrm><a:off x="381000" y="381000"/><a:ext cx="1905000" cy="952500"/><a:chOff x="9525" y="9525"/><a:chExt cx="952500" cy="476250"/></a:xfrm></xdr:grpSpPr>
              <xdr:sp><xdr:spPr><a:xfrm><a:off x="9525" y="9525"/><a:ext cx="476250" cy="238125"/></a:xfrm>
                <a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="C02030"/></a:solidFill></xdr:spPr></xdr:sp>
              <xdr:sp><xdr:spPr><a:xfrm flipV="1"><a:off x="485775" y="247650"/><a:ext cx="476250" cy="238125"/></a:xfrm>
                <a:prstGeom prst="triangle"/><a:solidFill><a:srgbClr val="2040C0"/></a:solidFill></xdr:spPr></xdr:sp>
            </xdr:grpSp><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="2857500" y="381000"/><xdr:ext cx="952500" cy="952500"/>
            <xdr:grpSp><xdr:nvGrpSpPr/>
              <xdr:grpSpPr><a:xfrm rot="5400000" flipH="1"><a:off x="2857500" y="381000"/><a:ext cx="952500" cy="952500"/><a:chOff x="0" y="0"/><a:chExt cx="952500" cy="952500"/></a:xfrm></xdr:grpSpPr>
              <xdr:grpSp><xdr:nvGrpSpPr/>
                <xdr:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="476250" cy="190500"/><a:chOff x="0" y="0"/><a:chExt cx="952500" cy="381000"/></a:xfrm></xdr:grpSpPr>
                <xdr:sp><xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="381000"/></a:xfrm>
                  <a:prstGeom prst="rtTriangle"/><a:solidFill><a:srgbClr val="20A040"/></a:solidFill></xdr:spPr></xdr:sp>
              </xdr:grpSp>
            </xdr:grpSp><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="381000" y="1714500"/><xdr:ext cx="1905000" cy="571500"/>
            <xdr:cxnSp><xdr:nvCxnSpPr/><xdr:spPr><a:xfrm flipV="1"><a:off x="381000" y="1714500"/><a:ext cx="1905000" cy="571500"/></a:xfrm>
              <a:prstGeom prst="straightConnector1"/><a:ln w="38100"><a:solidFill><a:srgbClr val="101010"/></a:solidFill><a:tailEnd type="triangle"/></a:ln></xdr:spPr></xdr:cxnSp><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="2857500" y="1714500"/><xdr:ext cx="952500" cy="571500"/>
            <xdr:cxnSp><xdr:nvCxnSpPr/><xdr:spPr><a:xfrm><a:off x="2857500" y="1714500"/><a:ext cx="952500" cy="571500"/></a:xfrm>
              <a:prstGeom prst="bentConnector3"/><a:ln w="38100"><a:solidFill><a:srgbClr val="803090"/></a:solidFill></a:ln></xdr:spPr></xdr:cxnSp><xdr:clientData/>
          </xdr:absoluteAnchor>
        </xdr:wsDr>"""
    let path = drawingWorkbook(Drawing)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, 760, 520)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(sheet.pictures.count == 5 and not sheet.omittedDrawings and not sheet.simplifiedDrawings)
    Swag.require(sheet.pictures[0].bounds(grid) == Math.Rectangle{40, 40, 100, 50})
    Swag.require(sheet.pictures[1].bounds(grid) == Math.Rectangle{140, 90, 100, 50})

    let data  = grid.dataRect()
    let frame = host.render(window)
    let marks = [
        {x: 60.0_f32, y: 60.0_f32, ink: 0xFFC02030_u32, painted: true},
        {x: 190.0_f32, y: 130.0_f32, ink: 0xFF2040C0_u32, painted: true},     // The triangle points down.
        {x: 150.0_f32, y: 95.0_f32, ink: 0xFF2040C0_u32, painted: true},
        {x: 150.0_f32, y: 130.0_f32, ink: 0xFF2040C0_u32, painted: false},
        {x: 383.0_f32, y: 95.0_f32, ink: 0xFF20A040_u32, painted: false},     // The nested triangle turns with its group.
        {x: 383.0_f32, y: 136.0_f32, ink: 0xFF20A040_u32, painted: true},
        {x: 396.0_f32, y: 110.0_f32, ink: 0xFF20A040_u32, painted: false},
        {x: 140.0_f32, y: 210.0_f32, ink: 0xFF101010_u32, painted: true},     // The connector rises to the right.
        {x: 60.0_f32, y: 186.0_f32, ink: 0xFF101010_u32, painted: false},
        {x: 350.0_f32, y: 210.0_f32, ink: 0xFF803090_u32, painted: true},
        {x: 325.0_f32, y: 180.0_f32, ink: 0xFF803090_u32, painted: true},
        {x: 325.0_f32, y: 210.0_f32, ink: 0xFF803090_u32, painted: false}]
    for mark in marks
    {
        let point = grid.localToSurface(Math.Point{data.x + mark.x, data.y + mark.y})
        let ink   = frame.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb
        Swag.require((ink == mark.ink) == mark.painted, Format.toString("% %", mark.x, mark.y))
    }
}

// A drawing that cannot be shown is counted in the sheet's details. A hidden one is not, and a fallback
// stands in for a choice that gives nothing.
#test
{
    const Drawing = """
        <xdr:wsDr>
          <xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
            <xdr:pic><xdr:blipFill><a:blip r:embed="missing"/></xdr:blipFill></xdr:pic><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
            <mc:AlternateContent><mc:Choice Requires="xdr14"><xdr:contentPart/></mc:Choice><mc:Fallback/></mc:AlternateContent><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
            <xdr:sp><xdr:nvSpPr><xdr:cNvPr id="4" name="Button" hidden="1"/></xdr:nvSpPr>
              <xdr:spPr><a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="C02030"/></a:solidFill></xdr:spPr></xdr:sp><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
            <mc:AlternateContent>
              <mc:Choice Requires="sle15"><xdr:graphicFrame/></mc:Choice>
              <mc:Fallback><xdr:sp><xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm>
                <a:prstGeom prst="diamond"/><a:solidFill><a:srgbClr val="2040C0"/></a:solidFill></xdr:spPr></xdr:sp></mc:Fallback>
            </mc:AlternateContent><xdr:clientData/>
          </xdr:absoluteAnchor>
        </xdr:wsDr>"""
    let path = drawingWorkbook(Drawing)
    defer discard catch File.delete(path)
    let workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.pictures.count == 1 and sheet.pictures[0].shape.fill == 0xFF2040C0)
    Swag.require(sheet.omittedDrawings == 2)
    Swag.require(Utf8.contains(sheet.details(), "2 drawings not shown"))
}

// Excel anchors a drawing at a quarter turn by its turned box. Its upright frame shares the center of that box.
#test
{
    const Drawing = """
        <xdr:wsDr>
          <xdr:oneCellAnchor><xdr:from><xdr:col>0</xdr:col><xdr:colOff>952500</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>190500</xdr:rowOff></xdr:from>
            <xdr:ext cx="381000" cy="762000"/>
            <xdr:sp><xdr:spPr><a:xfrm rot="16200000"><a:off x="762000" y="381000"/><a:ext cx="762000" cy="381000"/></a:xfrm>
              <a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="2040C0"/></a:solidFill></xdr:spPr></xdr:sp><xdr:clientData/>
          </xdr:oneCellAnchor>
        </xdr:wsDr>"""
    let path = drawingWorkbook(Drawing)
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, 760, 520)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let bounds = sheet.pictures[0].bounds(grid)
    Swag.require(bounds.width == 80 and bounds.height == 40, Format.toString("%", bounds))
    let data  = grid.dataRect()
    let frame = host.render(window)
    let left  = bounds.horzCenter()
    let top   = bounds.vertCenter()
    for mark in [{x: 0.0_f32, y: 35.0_f32, painted: true}, {x: 0.0_f32, y: -35.0_f32, painted: true}, {x: 30.0_f32, y: 0.0_f32, painted: false}]
    {
        let point = grid.localToSurface(Math.Point{data.x + left + mark.x, data.y + top + mark.y})
        let ink   = frame.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb
        Swag.require((ink == 0xFF2040C0) == mark.painted, Format.toString("% %", mark.x, mark.y))
    }
}

// A look that is left out is named in the sheet's details while the shape keeps its fill and its text.
#test
{
    const Pattern = """
        <xdr:wsDr><xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
          <xdr:sp><xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm><a:prstGeom prst="rect"/>
            <a:solidFill><a:srgbClr val="2040C0"/></a:solidFill>%</xdr:spPr>
            <xdr:txBody><a:bodyPr %/><a:p>%</a:p></xdr:txBody></xdr:sp><xdr:clientData/></xdr:absoluteAnchor></xdr:wsDr>"""
    const Plain   = "<a:r><a:rPr sz='1100'/><a:t>Label</a:t></a:r>"
    let looks = [
        {look: "",                                                                                                   body: "",                   text: Plain,                                                                                   simplified: false},
        {look: "<a:effectLst/>",                                                                                     body: "vert='vert270'",     text: Plain,                                                                                   simplified: false},
        {look: "<a:ln w='9525'><a:solidFill><a:srgbClr val='101010'/></a:solidFill><a:prstDash val='dash'/></a:ln>", body: "",                   text: Plain,                                                                                   simplified: false},
        {look: "<a:effectLst><a:outerShdw blurRad='50800'><a:srgbClr val='000000'/></a:outerShdw></a:effectLst>",    body: "",                   text: Plain,                                                                                   simplified: true},
        {look: "<a:ln w='38100' cmpd='dbl'><a:solidFill><a:srgbClr val='101010'/></a:solidFill></a:ln>",             body: "",                   text: Plain,                                                                                   simplified: true},
        {look: "",                                                                                                   body: "vert='wordArtVert'", text: Plain,                                                                                   simplified: true},
        {look: "",                                                                                                   body: "",                   text: "<a:r><a:rPr sz='1100'/><a:t>La</a:t></a:r><a:r><a:rPr sz='2000'/><a:t>bel</a:t></a:r>", simplified: true}]
    for item, index in looks
    {
        let path = drawingWorkbook(Format.toString(Pattern, item.look, item.body, item.text))
        defer discard catch File.delete(path)
        let workbook = expect Xlsx.Workbook.load(path)
        let sheet    = ref workbook.sheets[0]
        Swag.require(sheet.pictures.count == 1 and sheet.pictures[0].shape.fill == 0xFF2040C0, Format.toString("%", index))
        Swag.require(sheet.pictures[0].shape.text.text == "Label", Format.toString("%", index))
        Swag.require(sheet.simplifiedDrawings == item.simplified, Format.toString("%", index))
    }
}

// A picture in a format without a decoder is counted instead of shown. A shape that it fills keeps its outline.
#test
{
    const Drawing = """
        <xdr:wsDr>
          <xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
            <xdr:pic><xdr:blipFill><a:blip r:embed="vector"/></xdr:blipFill><xdr:spPr><a:prstGeom prst="rect"/></xdr:spPr></xdr:pic><xdr:clientData/>
          </xdr:absoluteAnchor>
          <xdr:absoluteAnchor><xdr:pos x="0" y="0"/><xdr:ext cx="952500" cy="952500"/>
            <xdr:sp><xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm><a:prstGeom prst="rect"/>
              <a:blipFill><a:blip r:embed="vector"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>
              <a:ln><a:solidFill><a:srgbClr val="2040C0"/></a:solidFill></a:ln></xdr:spPr></xdr:sp><xdr:clientData/>
          </xdr:absoluteAnchor>
        </xdr:wsDr>"""
    let path = drawingWorkbook(Drawing)
    defer discard catch File.delete(path)
    let workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.omittedDrawings == 1 and sheet.simplifiedDrawings)
    Swag.require(sheet.pictures.count == 1 and sheet.pictures[0].shape.line == 0xFF2040C0)
}
