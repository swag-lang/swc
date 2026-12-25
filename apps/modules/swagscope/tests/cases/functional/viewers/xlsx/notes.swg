#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Packs a one-sheet workbook whose only value is A1 and whose comments part holds `comments`.
private func noteWorkbook(comments: string)->Array!{u8}
{
    let parts = [
        {part: "xl/workbook.xml",                    source: "<workbook><sheets><sheet name='Sheet' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels",         source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/worksheets/sheet.xml",            source: "<worksheet><sheetData><row r='1'><c r='A1'><v>1</v></c></row></sheetData></worksheet>"},
        {part: "xl/worksheets/_rels/sheet.xml.rels", source: "<Relationships><Relationship Id='c' Type='local/comments' Target='../comments.xml'/></Relationships>"},
        {part: "xl/comments.xml",                    source: comments}]
    var entries: Array!{ZipFixtureEntry}
    for member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    return buildZipEntries(entries.toSlice())
}

// A saved note can mark an otherwise empty cell without becoming a cell value.
#test
{
    let path = Gui.Testing.tempFilePath("scope-worksheet-note-", ".xlsx")
    defer discard catch File.delete(path)
    let comments = """

        <comments><authors><author>Editor</author></authors><commentList>
        <comment ref='C3' authorId='0'><text><r><t>Provenance &amp; </t></r><r><t>context</t></r></text></comment>
        </commentList></comments>
        """
    discard expect File.writeAllBytes(path, noteWorkbook(comments).toSlice())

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

// The marker opens its note, a click elsewhere in the cell does not, and search finds the note text.
#test
{
    let path = Gui.Testing.tempFilePath("scope-worksheet-note-search-", ".xlsx")
    defer discard catch File.delete(path)
    let comments = """

        <comments><authors><author>Reviewer</author></authors><commentList>
        <comment ref='A1' authorId='0'><text><r><t>Rounded upstream</t></r></text></comment>
        <comment ref='C3' authorId='0'><text><r><t>Provenance &amp; </t></r><r><t>context</t></r></text></comment>
        </commentList></comments>
        """
    discard expect File.writeAllBytes(path, noteWorkbook(comments).toSlice())

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let rect   = grid.cellRect({2, 2}, {2, 2})
    Swag.require(grid.noteMarkerAt({rect.right() - 2, rect.y + 2}, {2, 2}))
    Swag.require(not grid.noteMarkerAt({rect.x + 2, rect.y + 2}, {2, 2}))

    host.click(grid.localToSurface(Math.Point{rect.x + 2, rect.y + 2}))
    Swag.require(not host.autoHandled)
    host.clickModalButtonWhenShown(Dialog.BtnOk)
    host.click(grid.localToSurface(Math.Point{rect.right() - 2, rect.y + 2}))
    Swag.require(host.autoHandled and host.autoFailure.isEmpty())
    Swag.require(grid.selected.label() == "C3")

    // A note matches whether or not its cell holds a value, and a cell matching on its own counts once.
    window.showSearch()
    window.searchBox.setText("context")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and grid.selected.label() == "C3")
    window.searchBox.setText("upstream")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and grid.selected.label() == "A1")
    window.searchBox.setText("1")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.count == 1)
    window.searchBox.setText("Reviewer")
    completeWorksheetFind(ref host, window)
    Swag.require(window.searchMatches.isEmpty())
}
