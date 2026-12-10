#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Shared and inline styled runs retain their byte ranges without duplicating styles per cell.
#test
{
    struct Part {name: string; xml: string}
    let parts: [4] Part = [
        {"xl/workbook.xml",            "<workbook><sheets><sheet name='Instructions' id='s'/></sheets></workbook>"},
        {"xl/_rels/workbook.xml.rels", "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/summary.xml'/></Relationships>"},
        {"xl/sharedStrings.xml",       """
            <sst><si>
              <r><t>Voir </t></r><r><rPr><b/></rPr><t>Été &amp; hiver</t></r><r><t>.</t></r>
            </si><si><t>Ordinary cell</t></si></sst>"""},
        {"xl/worksheets/summary.xml",  """
            <worksheet><sheetData>
              <row r="1"><c r="A1" t="s"><v>0</v></c>
                <c r="B1" t="inlineStr"><is>
                  <r><t>Leave </t></r><r><rPr><i/><u val="double"/></rPr><t>unchanged</t></r><r><t>.</t></r>
                </is></c>
              </row>
              <row r="2"><c r="A2" t="s"><v>0</v></c><c r="B2" t="s"><v>1</v></c></row>
            </sheetData></worksheet>"""}]
    var entries: Array!{ZipFixtureEntry}
    for ref part in parts
    {
        var entry: ZipFixtureEntry
        entry.name = part.name
        entry.plain.add(part.xml)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-xlsx-rich-cells-", ".xlsx")
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    defer discard catch File.delete(path)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let rich   = panel.workbook.richText.toSlice()
    let shared = sheet.richCellIndex({0, 0})
    let inline = sheet.richCellIndex({0, 1})
    Swag.require(rich.count == 2 and sheet.richCells.count == 3 and shared != inline)
    Swag.require(shared == sheet.richCellIndex({1, 0}) and sheet.richCellIndex({1, 1}) == Swag.U32.Max)
    Swag.require(sheet.cellAt({0, 0})!.text == "Voir Été & hiver." and sheet.cellAt({0, 1})!.text == "Leave unchanged.")
    Swag.require(rich[shared].runs[0].first == "Voir ".count and rich[shared].runs[0].end == "Voir Été & hiver".count)

    let html = sheet.readingHtml(richText: rich)
    Swag.require(Utf8.contains(html, "Voir <strong>Été &amp; hiver</strong>."))
    Swag.require(Utf8.contains(html, "Leave <em><u>unchanged</u></em>."))
    let cell   = unwrap sheet.cellAt({0, 1})
    let normal = grid.styles.look(cell.style).font
    var word: RichString
    rich[inline].setString(ref word, cell.text, ref normal)
    word.compute()
    var checked = false
    for ref run in word.chunks where run.slice == "unchanged"
    {
        Swag.require(run.hasFontStyle and run.fontStyle == .Italic and run.under == .DoubleUnderline)
        checked = true
    }

    Swag.require(checked)
    discard host.render(window)
}
