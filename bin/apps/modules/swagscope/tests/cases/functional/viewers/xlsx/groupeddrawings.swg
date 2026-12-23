#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

private func drawingWorkbook(drawing: string)->String
{
    let parts = [
        {part: "xl/workbook.xml",                    source: "<workbook><sheets><sheet name='Sheet' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",         source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/worksheets/sheet.xml",            source: "<worksheet><sheetViews><sheetView showGridLines='0'/></sheetViews><sheetData><row r='20'><c r='H20'><v>1</v></c></row></sheetData><drawing id='d'/></worksheet>"},
        {part: "xl/worksheets/_rels/sheet.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml",            source: drawing}]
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
