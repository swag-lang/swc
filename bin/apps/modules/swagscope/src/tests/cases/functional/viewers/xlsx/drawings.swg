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
        {part: "xl/workbook.xml", source: "<workbook><sheets><sheet name='Sheet' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/worksheets/sheet.xml", source: "<worksheet><sheetViews><sheetView><pane xSplit='1' ySplit='1' state='frozen'/></sheetView></sheetViews><sheetData><row r='1'/><row r='2'/><row r='120'/></sheetData><drawing id='d'/></worksheet>"},
        {part: "xl/worksheets/_rels/sheet.xml.rels", source: "<Relationships><Relationship Id='d' Type='local/drawing' Target='../drawings/drawing.xml'/></Relationships>"},
        {part: "xl/drawings/drawing.xml", source: """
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
