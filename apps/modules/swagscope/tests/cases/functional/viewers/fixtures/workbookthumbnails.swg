#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Invalid packages return without painting a substitute document.
#test
{
    let excel = scopeTestFixturePath("xlsx/damaged.xlsx")
    let calc  = odsTestPackage("<table:table table:name=\"Invalid\"/>", manifest: "<broken")
    defer discard catch File.delete(calc)
    let excelImage = expect Xlsx.renderThumbnail(excel, 96)
    let calcImage  = expect Ods.renderThumbnail(calc, 96)
    Swag.require(not excelImage.isValid() and not calcImage.isValid())
}

// Both formats use the real worksheet chart painter in the thumbnail's opening viewport.
#test
{
    let excel = scopeTestFixturePath("xlsx/chart-combos.xlsx")
    let calc  = scopeTestFixturePath("ods/column-charts.ods")
    var colors: ThemeColors
    colors.setDark()
    var workbooks = [expect Xlsx.Workbook.load(excel, prioritizeActive: true), expect Ods.load(calc)]
    for ref book, index in workbooks
    {
        let path  = index == 0 ? excel : calc
        let chart = expect Xlsx.paintWorkbookThumbnail(book, 320, ref colors)
        book.sheets[book.activeSheet].pictures.clear()
        let cells = expect Xlsx.paintWorkbookThumbnail(book, 320, ref colors)
        Swag.require(chart.isValid() and cells.isValid())
        Swag.require(not Slice.equals(chart.pixels.toSlice(), cells.pixels.toSlice()), path)
    }
}
