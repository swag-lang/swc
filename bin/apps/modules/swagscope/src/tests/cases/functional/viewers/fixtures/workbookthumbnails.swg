#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Both producer files retain their opening worksheet values and draw the sample on the CPU.
#test
{
    let excelFile = scopeTestFixturePath("xlsx/monthly-budget.xlsx")
    let calcFile  = scopeTestFixturePath("ods/monthly-budget.ods")
    var excel     = expect Xlsx.loadPreviewSheet(excelFile)
    var calc      = expect Ods.loadPreviewSheet(calcFile)
    for sheet in [ref excel, ref calc]
    {
        Swag.require(sheet.name == "Simple Monthly Budget" and sheet.rowCount == 6 and sheet.columns.count == 5)
        Swag.require((unwrap sheet.cellAt({0, 0})).text == "SIMPLE MONTHLY BUDGET")
        Swag.require((unwrap sheet.cellAt({4, 2})).text == "$2,500.00")
        Swag.require(not sheet.cellAt({6, 1}) and not sheet.cellAt({3, 5}))
    }

    let excelThumbnail = unwrap Xlsx.viewerPlugin().thumbnail
    let calcThumbnail  = unwrap Ods.viewerPlugin().thumbnail
    let excelImage     = expect excelThumbnail(excelFile, 96)
    let calcImage      = expect calcThumbnail(calcFile, 96)
    let images         = [ref excelImage, ref calcImage]
    for sheet, index in [ref excel, ref calc]
    {
        let image = images[index]
        Swag.require(image.isValid() and image.width == 96 and image.height == 66)
        for ref cell in sheet.rows[0].cells where cell.column == 0
        {
            cell.text = ""
        }

        let withoutLabel = expect Xlsx.renderThumbnail(sheet, 96)
        Swag.require(withoutLabel.isValid() and not Slice.equals(image.pixels.toSlice(), withoutLabel.pixels.toSlice()))
    }
}

// Workbook order wins over the active tab, and cached formulas expose only their saved results.
#test
{
    let excel = expect Xlsx.loadPreviewSheet(scopeTestFixturePath("xlsx/navigation.xlsx"))
    let calc  = expect Ods.loadPreviewSheet(scopeTestFixturePath("ods/navigation.ods"))
    for sheet in [ref excel, ref calc]
    {
        Swag.require(sheet.name == "Budget")
        Swag.require((unwrap sheet.cellAt({0, 0})).text == "Monthly budget")
    }

    let formulas = expect Xlsx.loadPreviewSheet(scopeTestFixturePath("xlsx/formulas.xlsx"))
    Swag.require((unwrap formulas.cellAt({0, 0})).text == "Safe & sound")
    Swag.require((unwrap formulas.cellAt({0, 2})).text == "")
    Swag.require((unwrap formulas.cellAt({0, 3})).text == "")
    let cached = unwrap formulas.cellAt({0, 4})
    Swag.require(cached.text == "4" and cached.formula == "")
}

// Later OOXML worksheet XML is unnecessary for a preview of the first worksheet.
#test
{
    let path = formattedWorkbookVariant("xl/worksheets/two.xml", "", "<broken", replacePart: true)
    defer discard catch File.delete(path)
    let sheet = expect Xlsx.loadPreviewSheet(path)
    Swag.require(sheet.name == "Everyday numbers" and sheet.rows.count == 6 and sheet.columns.count == 5)
    Swag.require((unwrap sheet.cellAt({1, 0})).text == "Monthly rent")
}

// A Calc writer's potentially enormous repeats stay inside the preview's cell window.
#test
{
    let path = odsTestPackage("""
        <table:table table:name="Hidden" table:display="false">
            <table:table-row><table:table-cell office:string-value="Private"/></table:table-row>
        </table:table>
        <table:table table:name="First displayed">
            <table:table-row table:number-rows-repeated="1048576">
                <table:table-cell table:number-columns-repeated="16384" office:value-type="string" office:string-value="Repeated"/>
            </table:table-row>
        </table:table>""")
    defer discard catch File.delete(path)
    let sheet = expect Ods.loadPreviewSheet(path)
    Swag.require(sheet.name == "First displayed" and
                 sheet.rows.count == 6 and
                 sheet.columns.count == 5 and
                 sheet.cells == 30)
    Swag.require((unwrap sheet.cellAt({5, 4})).text == "Repeated" and not sheet.cellAt({6, 0}))
}

// Cells in authored hidden rows or columns are absent from the sample.
#test
{
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", """
        <worksheet><cols><col min="2" max="2" hidden="1"/><col min="3" max="3" width="0"/></cols><sheetData>
            <row r="1"><c r="A1"><v>11</v></c><c r="B1"><v>22</v></c><c r="C1"><v>33</v></c></row>
            <row r="2" hidden="1"><c r="A2"><v>44</v></c></row>
            <row r="3" ht="0"><c r="A3"><v>55</v></c></row>
        </sheetData></worksheet>""", replacePart: true)
    defer discard catch File.delete(path)
    let sheet = expect Xlsx.loadPreviewSheet(path)
    Swag.require((unwrap sheet.cellAt({0, 0})).text == "11")
    Swag.require(not sheet.cellAt({0, 1}) and
                 not sheet.cellAt({0, 2}) and
                 not sheet.cellAt({1, 0}) and
                 not sheet.cellAt({2, 0}))
}

// Unsafe or invalid package content leaves Scope's neutral Explorer preview available.
#test
{
    let excelThumbnail = unwrap Xlsx.viewerPlugin().thumbnail
    let excelImage     = expect excelThumbnail(scopeTestFixturePath("xlsx/damaged.xlsx"), 96)
    Swag.require(not excelImage.isValid())
    let path = odsTestPackage("<table:table table:name=\"Invalid\"/>", manifest: "<broken")
    defer discard catch File.delete(path)
    let calcThumbnail = unwrap Ods.viewerPlugin().thumbnail
    let calcImage     = expect calcThumbnail(path, 96)
    Swag.require(not calcImage.isValid())
}

// XML past the preview budget keeps the neutral card even if its opening cells are readable.
#test
{
    var source: StrConv.StringBuilder
    source.appendString("""<worksheet><sheetData><row><c t="inlineStr"><is><t>Visible</t></is></c></row></sheetData><!--""")
    let padding = "A large later worksheet payload. More information follows. "
    for Xlsx.ThumbnailXmlLimit / padding.count + 1
    {
        source.appendString(padding)
    }

    source.appendString("--></worksheet>")
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", source.moveToString(), replacePart: true)
    defer discard catch File.delete(path)
    let thumbnail = unwrap Xlsx.viewerPlugin().thumbnail
    let image     = expect thumbnail(path, 96)
    Swag.require(not image.isValid())
}
