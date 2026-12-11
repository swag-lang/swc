#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Relationship-resolved styles and theme colors retain the character of an authored worksheet.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestDataPath("viewer.styles.xlsx"))
    Swag.require(not workbook.sheets[0].simplifiedStyles and not workbook.sheets[0].showGridLines)
    let title  = workbook.styles.look(2)
    let header = workbook.styles.look(3)
    let note   = workbook.styles.look(5)
    Swag.require(title.font.size == 22 and title.font.bold and title.font.color != 0xFF000000)
    Swag.require(header.font.color == 0xFFFFFFFF and header.fill == 0xFF216A56)
    Swag.require(note.alignment.wrap and note.alignment.indent == 1 and note.font.italic)
    Swag.require(workbook.styles.look(4).edges[2].width == 2 and workbook.styles.look(4).fill == 0xFFDFF1E8)
    Swag.require(workbook.styles.look(7).font.bold and workbook.styles.look(7).font.size == 22)
    Swag.require(workbook.sheets[0].cellAt({11, 3})!.text == "$1,327.80")
}

// XF apply switches inherit base components; direct font and zero alignment values reset them.
#test
{
    let theme     = Package.OfficeTheme.defaults()
    let source    = "<styleSheet><fonts><font><b val='0'/><sz val='11'/></font><font><b/><sz val='20'/></font></fonts><fills><fill/><fill><patternFill patternType='solid'><fgColor rgb='FF102030'/></patternFill></fill></fills><borders><border/><border><bottom style='double'><color indexed='2'/></bottom></border></borders><cellStyleXfs><xf fontId='1' fillId='1' borderId='1'><alignment horizontal='right' vertical='top' wrapText='1' indent='2' textRotation='90'/></xf></cellStyleXfs><cellXfs><xf xfId='0' fontId='0' fillId='0' borderId='0' applyFont='0' applyFill='0' applyBorder='0' applyAlignment='0'><alignment wrapText='0'/></xf><xf xfId='0' fontId='0' fillId='0' borderId='0'><alignment horizontal='left' wrapText='0' indent='0' textRotation='0'/></xf></cellXfs></styleSheet>"
    let styles    = expect Xlsx.CellStyles.parse(source, ref theme)
    let inherited = styles.look(0)
    let direct    = styles.look(1)
    Swag.require(inherited.font.bold and inherited.font.size == 20 and inherited.fill == 0xFF102030)
    Swag.require(inherited.edges[3].doubleLine and inherited.edges[3].color == 0xFFFF0000)
    Swag.require(inherited.alignment.wrap and
                 inherited.alignment.indent == 2 and
                 inherited.alignment.rotation == -90 and
                 inherited.alignment.horizontal == .Right)
    Swag.require(not direct.font.bold and direct.font.size == 11 and direct.fill == 0 and not direct.hasBorder())
    Swag.require(not direct.alignment.wrap and
                 direct.alignment.indent == 0 and
                 direct.alignment.rotation == 0 and
                 direct.alignment.horizontal == .Left)
}

// Spreadsheet themes, indexed palettes and luminance tints resolve to bounded opaque colors.
#test
{
    var theme = Package.OfficeTheme.defaults()
    theme.colors[4] = "216A56"
    let colors = expect Xlsx.CellColors.parse("<styleSheet><colors><indexedColors><rgbColor rgb='FF123456'/></indexedColors></colors></styleSheet>", ref theme)
    struct Case {source: string; color: u32}
    for test in [Case{"<color theme='0'/>", 0xFFFFFFFF}, Case{"<color theme='1'/>", 0xFF000000},
                 Case{"<color theme='4'/>", 0xFF216A56}, Case{"<color indexed='0'/>", 0xFF123456},
                 Case{"<color indexed='2'/>", 0xFFFF0000}, Case{"<color rgb='FF000000' tint='0.5'/>", 0xFF808080}]
    {
        var scan = Package.Scanner.create(test.source)
        var token: Package.Token
        Swag.require(scan.next(ref token))
        let color = colors.color(ref token)
        Swag.require(color.valid and color.argb == test.color)
    }
}

// Unsupported visual effects keep the cell value and name their simplified presentation.
#test
{
    let path = formattedWorkbookVariant("xl/styles/book.xml", "<xf numFmtId=\"164\"/>", "<xf numFmtId=\"164\" fontId=\"999\"><alignment textRotation=\"45\"/></xf>")
    defer discard catch File.delete(path)
    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.sheets[0].simplifiedStyles and workbook.sheets[0].cellAt({1, 1})!.text == "$1,250.50")
    Swag.require(Utf8.contains(workbook.sheets[0].details(), Xlsx.texts().ui_StylesSimplified))
}

// The Normal font is identified by the built-in named style, independently of cell XF order.
#test
{
    let theme  = Package.OfficeTheme.defaults()
    let source = "<styleSheet><fonts><font><sz val='24'/></font><font><sz val='9'/></font></fonts><cellStyleXfs><xf fontId='0'/><xf fontId='1'/></cellStyleXfs><cellXfs><xf fontId='0'/></cellXfs><cellStyles><cellStyle name='Normal' builtinId='0' xfId='1'/></cellStyles></styleSheet>"
    let styles = expect Xlsx.CellStyles.parse(source, ref theme)
    Swag.require(styles.look(0).font.size == 24 and styles.normalFont.size == 9)
}

// Authored cell families and traits select installed faces through the renderer's font cache.
#test
{
    var host: HeadlessHost
    let access = Pixel.FontFamily.hasSystemFontAccess()
    Pixel.FontFamily.setSystemFontAccess(true)
    defer Pixel.FontFamily.setSystemFontAccess(access)

    let window = framedViewerWindow(ref host, scopeTestDataPath("viewer.named-fonts.xlsx"), false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    let cache  = host.app.renderer.fontCache()

    struct Case {address: Xlsx.Address; family: string; style: Pixel.FontFamilyStyle}
    let cases = [Case{{0, 0}, "DejaVu Serif", .Regular},
                 Case{{4, 4}, "Liberation Mono", .Bold},
                 Case{{4, 5}, "Liberation Sans", .Italic},
                 Case{{8, 5}, "Swag Test Unavailable Font", .Regular}]
    for item in cases
    {
        let cell     = unwrap sheet.cellAt(item.address)
        let font     = grid.styles.look(cell.style).font
        let expected = expect Pixel.FontFamily.createTypeFace(item.family, item.style)
        Swag.require(font.face == expected and font.familyStyle() == item.style)
        let displayed = font.create(grid.theme(), cache)
        if let face = expected
        {
            Swag.require(displayed == cache.createFont(face, 16))
        }
        else
        {
            Swag.require(displayed == grid.theme().createDefaultFont(16, item.style))
        }
    }

    var theme = Package.OfficeTheme.defaults()
    theme.minorFont = "DejaVu Serif"
    let styles    = expect Xlsx.CellStyles.parse("<styleSheet><fonts><font><name val='Swag Test Unavailable Font'/><scheme val='minor'/></font></fonts></styleSheet>", ref theme)
    let themeFace = expect Pixel.FontFamily.createTypeFace("DejaVu Serif", .Regular)
    Swag.require(styles.normalFont.face == themeFace)
}

// An accounting prefix stays at the leading edge, while its amount remains right-aligned.
#test
{
    let parts = [
        {part: "xl/workbook.xml",            source: "<workbook><sheets><sheet name='Amounts' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/styles.xml",              source: """
            <styleSheet>
              <numFmts><numFmt numFmtId='44' formatCode='_(&quot;$&quot;* #,##0.00_);_(&quot;$&quot;* (#,##0.00)'/></numFmts>
              <fonts><font><sz val='11'/><name val='Calibri'/></font><font><b/><sz val='11'/><name val='Calibri'/></font></fonts>
              <cellStyleXfs><xf fontId='0'/></cellStyleXfs><cellStyles><cellStyle name='Normal' xfId='0' builtinId='0'/></cellStyles>
              <cellXfs><xf numFmtId='44' fontId='0'/><xf numFmtId='44' fontId='1'/><xf numFmtId='7' fontId='0'/></cellXfs>
            </styleSheet>"""},
        {part: "xl/worksheets/sheet.xml",    source: """
            <worksheet><cols><col min='4' max='4' width='11.5703125'/><col min='5' max='5' width='4'/><col min='6' max='7' width='20'/></cols><sheetData>
              <row r='4'><c r='D4'><v>35119</v></c><c r='F4'><v>35119</v></c><c r='G4' s='2'><v>35119</v></c></row>
              <row r='5'><c r='D5'><v>12693</v></c><c r='E5'><v>12693</v></c><c r='F5'><v>-12693</v></c></row>
              <row r='6'><c r='D6' s='1'><v>22426</v></c></row>
            </sheetData></worksheet>"""}]
    var entries: Array!{ZipFixtureEntry}
    for ref member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-worksheet-accounting-", ".xlsx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(not FontFamily.hasSystemFontAccess())
    Swag.require(grid.styles.normalFont.size == 11 and grid.styles.normalFont.face!.familyName() == "Carlito")
    Swag.require(sheet.columns[3].width == 81 and sheet.columns[4].width == 28)

    var painter = Painter.create(host.app.renderer)
    painter.begin()
    let amounts = ["$35,119.00", "$12,693.00", "$22,426.00"]
    for expected, index in amounts
    {
        let address = Xlsx.Address{cast(u32, index + 3), 3}
        let cell    = unwrap sheet.cellAt(address)
        grid.drawCell(ref painter, grid.cellRect(address, address), cell, addressRow: address.row)
        Swag.require(grid.scratch.text == expected)
    }

    let narrow = Xlsx.Address{4, 4}
    let cell   = unwrap sheet.cellAt(narrow)
    grid.drawCell(ref painter, grid.cellRect(narrow, narrow), cell, addressRow: narrow.row)
    painter.end()
    Swag.require(cell.text == "$12,693.00" and Utf8.startsWith(grid.scratch.text, "#"))
    Swag.require((unwrap sheet.cellAt({4, 5})).text == "$(12,693.00)")

    let frame = host.render(window)
    for address in [Xlsx.Address{3, 5}, Xlsx.Address{4, 5}, Xlsx.Address{3, 6}]
    {
        let bounds = grid.cellRect(address, address)
        let point  = grid.localToSurface(Math.Point{bounds.x, bounds.y})
        var first  = cast(s32, bounds.width)
        var last   = 0_s32
        var middle = false
        for y in 1 until cast(s32, bounds.height - 1)
        {
            for x in 1 until cast(s32, bounds.width - 1)
            {
                if frame.pixelColor(cast(s32, point.x) + x, cast(s32, point.y) + y).argb == Argb.Black
                {
                    first  = Math.min(first, x)
                    last   = Math.max(last, x)
                    middle = middle or (x >= 20 and x < 42)
                }
            }
        }

        Swag.require(last > 120 and not middle)
        Swag.require(address.column == 5 ? first < 12 : first > 50)
    }
}

// A right-angle worksheet label keeps its ink inside the authored cell.
#test
{
    let parts = [
        {part: "xl/workbook.xml",            source: "<workbook><sheets><sheet name='Labels' id='s'/></sheets></workbook>"},
        {part: "xl/_rels/workbook.xml.rels", source: "<Relationships><Relationship Id='s' Type='local/worksheet' Target='worksheets/sheet.xml'/></Relationships>"},
        {part: "xl/styles.xml",              source: """
            <styleSheet>
              <fonts><font/><font><sz val='11'/><color rgb='FF5F2583'/></font></fonts>
              <cellXfs><xf/><xf fontId='1'><alignment horizontal='center' vertical='center' textRotation='90'/></xf>
                <xf fontId='1'><alignment horizontal='center' vertical='center' textRotation='180'/></xf>
              </cellXfs>
            </styleSheet>"""},
        {part: "xl/worksheets/sheet.xml",    source: """
            <worksheet><cols><col min='1' max='2' width='17'/></cols><sheetData>
              <row r='1' ht='93' customHeight='1'>
                <c r='A1' s='1' t='inlineStr'><is><t>Vertical label</t></is></c>
                <c r='B1' s='2' t='inlineStr'><is><t>Vertical label</t></is></c>
              </row>
            </sheetData></worksheet>"""}]
    var entries: Array!{ZipFixtureEntry}
    for ref member in parts
    {
        var entry: ZipFixtureEntry
        entry.name = member.part
        entry.plain.add(member.source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-worksheet-rotated-text-", ".xlsx")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())

    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.styles.look(1).alignment.rotation == -90 and workbook.styles.look(2).alignment.rotation == 90)
    Swag.require(not workbook.sheets[0].simplifiedStyles)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 660, height: 440)
    let view   = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap view.grid
    let frame  = host.render(window)
    for address in [Xlsx.Address{}, Xlsx.Address{0, 1}]
    {
        let bounds = grid.cellRect(address, address)
        let point  = grid.localToSurface(Math.Point{bounds.x, bounds.y})
        var minX   = Swag.S32.Max
        var maxX   = Swag.S32.Min
        var minY   = Swag.S32.Max
        var maxY   = Swag.S32.Min
        for y in 1 until cast(s32, bounds.height - 1)
        {
            for x in 1 until cast(s32, bounds.width - 1)
            {
                let ink = frame.pixelColor(cast(s32, point.x) + x, cast(s32, point.y) + y)
                if ink.argb == 0xFF5F2583
                {
                    minX = Math.min(minX, x)
                    maxX = Math.max(maxX, x)
                    minY = Math.min(minY, y)
                    maxY = Math.max(maxY, y)
                }
            }
        }

        Swag.require(minX <= maxX and minY <= maxY)
        Swag.require(maxY - minY > 50 and maxX - minX < 22)
    }
}
