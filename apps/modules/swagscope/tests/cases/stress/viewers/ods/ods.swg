#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Nonempty repetition cannot exceed the memory budget or the coordinates of a sheet.
#[Swag.TestTag("stress")]
#test
{
    for body in ["<table:table table:name='Cells'><table:table-row table:number-rows-repeated='1048576'><table:table-cell table:number-columns-repeated='16384'><text:p>Repeated</text:p></table:table-cell></table:table-row></table:table>", "<table:table table:name='Columns'><table:table-row><table:table-cell table:number-columns-repeated='16385'><text:p>Too wide</text:p></table:table-cell></table:table-row></table:table>"]
    {
        let path = odsTestPackage(body)
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Ods.load(path) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
    }
}

// Repeated rows share one copy of their text. Their reading text would not, so only the grid opens.
#[Swag.TestTag("stress")]
#test
{
    var body: String = "<table:table table:name='Reading budget'><table:table-row table:number-rows-repeated='2048'><table:table-cell><text:p>"
    for _ in 32768
    {
        body += "x"
    }

    body += "</text:p></table:table-cell></table:table-row></table:table>"
    let path = odsTestPackage(body)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.rows.count == 2048 and sheet.rows[0].cells[0].text.buffer == sheet.rows[2047].cells[0].text.buffer)
    Swag.require(not sheet.canReadAsText())
}

// A sheet can use every row and column that Calc addresses, with styled blank tails.
#[Swag.TestTag("stress")]
#test
{
    let path = odsTestPackage("<table:table table:name='Extent'><table:table-column table:number-columns-repeated='16384'/><table:table-row table:number-rows-repeated='150000'><table:table-cell office:value-type='string'><text:p>Row</text:p></table:table-cell><table:table-cell table:number-columns-repeated='16383'/></table:table-row><table:table-row table:number-rows-repeated='898575'><table:table-cell table:number-columns-repeated='16384'/></table:table-row><table:table-row><table:table-cell table:number-columns-repeated='16383'/><table:table-cell office:value-type='string'><text:p>Corner</text:p></table:table-cell></table:table-row></table:table>")
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require(sheet.rowCount == 1_048_576 and sheet.columns.count == 16_384 and sheet.cells == 150_001)
    Swag.require(sheet.cellAt({149_999, 0})!.text == "Row" and sheet.cellAt({1_048_575, 16_383})!.text == "Corner")
}
