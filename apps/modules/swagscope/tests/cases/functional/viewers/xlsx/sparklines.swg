#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Signed column sparklines and line markers render in their saved, otherwise empty cells.
#test
{
    let parts = [
        {part: "xl/workbook.xml",            source: "<workbook><sheets><sheet name='Summary' id='s'/><sheet name='Source data' id='d' state='hidden'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: """

            <Relationships>
            <Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/>
            <Relationship Id='d' Type='local/worksheet' Target='worksheets/data.xml'/>
            </Relationships>
            """},
        {part: "xl/worksheets/summary.xml",  source: """

            <worksheet><sheetData><row r='4' ht='29'/><row r='5' ht='29'/></sheetData>
            <extLst><ext><x14:sparklineGroups>
            <x14:sparklineGroup type='column' displayXAxis='1' first='1' last='1' negative='1'>
            <x14:colorSeries rgb='FF378642'/><x14:colorFirst rgb='FFD4A530'/>
            <x14:colorLast rgb='FFD4A530'/><x14:colorNegative rgb='FFB94353'/>
            <x14:colorAxis rgb='FF505050'/>
            <x14:sparklines><x14:sparkline><xm:f>'Source data'!$A$1:$E$1</xm:f><xm:sqref>$C$4</xm:sqref></x14:sparkline></x14:sparklines>
            </x14:sparklineGroup>
            <x14:sparklineGroup displayEmptyCellsAs='span' markers='1' lineWeight='1.5'>
            <x14:colorSeries rgb='FF206D82'/><x14:colorMarkers rgb='FF9649A8'/>
            <x14:sparklines><x14:sparkline><xm:f>'Source data'!A2:D2</xm:f><xm:sqref>$D$5</xm:sqref></x14:sparkline></x14:sparklines>
            </x14:sparklineGroup>
            </x14:sparklineGroups></ext></extLst>
            </worksheet>
            """},
        {part: "xl/worksheets/data.xml",     source: """

            <worksheet><cols><col min='5' max='5' hidden='1'/></cols><sheetData>
            <row r='1'><c r='A1'><v>2</v></c><c r='B1'><v>-4</v></c><c r='C1'><v>8</v></c><c r='D1'><v>5</v></c><c r='E1'><v>100</v></c></row>
            <row r='2'><c r='A2'><v>1</v></c><c r='C2'><v>4</v></c><c r='D2'><v>2</v></c></row>
            </sheetData></worksheet>
            """}]
    var entries: Array!{ZipFixtureEntry}
    for ref member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    // Exceed the viewer's small-package threshold without changing either worksheet.
    var padding: ZipFixtureEntry
    padding.name = "unused.txt"
    padding.plain.resize(300_000)
    padding.packed = padding.plain
    entries.add(#move padding)

    let path = tempFilePath("scope-worksheet-sparklines-", ".xlsx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.cells == 0 and sheet.sparklines.count == 2 and sheet.sparklineGroups.count == 2)
    Swag.require(sheet.columns.count == 4 and sheet.rowCount == 5)
    Swag.require(sheet.sparklines[0].address == Xlsx.Address{3, 2} and sheet.sparklines[1].address == Xlsx.Address{4, 3})

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 680, height: 360)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    Swag.require(view.workbook.loads[1] == .Deferred and view.workbook.sheets[1].rows.isEmpty())
    let grid    = unwrap view.grid
    let columns = grid.cellRect({3, 2}, {3, 2})
    let line    = grid.cellRect({4, 3}, {4, 3})
    let left    = grid.localToSurface(Math.Point{columns.x, columns.y})
    let lower   = grid.localToSurface(Math.Point{line.x, line.y})
    let frame   = host.render(window)

    var gold     = false
    var negative = false
    var peak     = false
    for dy in 2 until cast(s32, columns.height - 2)
    {
        for dx in 2 until cast(s32, columns.width - 2)
        {
            let ink = frame.pixelColor(cast(s32, left.x) + dx, cast(s32, left.y) + dy).argb
            gold     = gold or ink == 0xFFD4A530
            negative = negative or (ink == 0xFFB94353 and cast(f32, dy) > columns.height * 0.6)
            peak     = peak or (ink == 0xFF378642 and cast(f32, dy) < columns.height * 0.45)
        }
    }

    var bridge = false
    var marker = false
    for dy in 2 until cast(s32, line.height - 2)
    {
        for dx in 2 until cast(s32, line.width - 2)
        {
            let ink = frame.pixelColor(cast(s32, lower.x) + dx, cast(s32, lower.y) + dy).argb
            bridge = bridge or
                     (ink == 0xFF206D82 and
                      cast(f32, dx) > line.width * 0.2 and
                      cast(f32, dx) < line.width * 0.6)
            marker = marker or ink == 0xFF9649A8
        }
    }

    Swag.require(gold and negative and peak and bridge and marker)
}
