#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// A saved note can mark an otherwise empty cell without becoming a cell value.
#test
{
    let parts = [
        {part: "xl/workbook.xml",                    source: "<workbook><sheets><sheet name='Sheet' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",         source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/worksheets/sheet.xml",            source: "<worksheet><sheetData><row r='1'><c r='A1'><v>1</v></c></row></sheetData></worksheet>"},
        {part: "xl/worksheets/_rels/sheet.xml.rels", source: "<Relationships><Relationship Id='c' Type='local/comments' Target='../comments.xml'/></Relationships>"},
        {part: "xl/comments.xml",                    source: """
            <comments><authors><author>Editor</author></authors><commentList>
              <comment ref='C3' authorId='0'><text><r><t>Provenance &amp; </t></r><r><t>context</t></r></text></comment>
            </commentList></comments>"""}]
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = Gui.Testing.tempFilePath("scope-worksheet-note-", ".xlsx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    var host: HeadlessHost
    let window  = framedViewerWindow(ref host, path, false)
    let panel   = assume cast(*Xlsx.Panel, window.currentView)
    let grid    = unwrap panel.grid
    let sheet   = unwrap grid.sheet
    let address = Xlsx.Address{2, 2}
    let note    = unwrap sheet.noteAt(address)
    Swag.require(note.message() == "Editor\n\nProvenance & context")
    Swag.require(sheet.rowCount == 3 and sheet.columns.count == 3 and not sheet.cellAt(address))

    grid.hover(true, address)
    Swag.require(Utf8.contains(grid.toolTip, "Provenance & context"))
    let rect  = grid.cellRect(address, address)
    let point = grid.localToSurface(Math.Point{rect.right() - 2, rect.y + 2})
    let frame = host.render(window)
    let ink   = grid.themeColors().arc.ensuredContrast(Color.fromArgb(Argb.White), 3)
    Swag.require(frame.pixelColor(cast(s32, point.x), cast(s32, point.y)) == ink)
}
