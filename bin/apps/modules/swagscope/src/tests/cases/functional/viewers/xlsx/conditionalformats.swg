#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Viewers

// Saved scales and traffic lights use cached values, including values hidden by filtering.
#test
{
    let source = """
                 <worksheet><sheetData>
                   <row r='1'><c r='A1'><v>0</v></c><c r='B1'><v>-1</v></c></row>
                   <row r='2' hidden='1'><c r='A2'><v>50</v></c><c r='B2'><v>899999</v></c></row>
                   <row r='3'><c r='A3'><v>100</v></c><c r='B3'><v>900000</v></c></row>
                 </sheetData>
                 <conditionalFormatting sqref='A1:A3'>
                   <cfRule type='colorScale' priority='3'><colorScale>
                     <cfvo type='min'/><cfvo type='percentile' val='50'/><cfvo type='max'/>
                     <color rgb='FFC00000'/><color rgb='FFFFFF00'/><color rgb='FF0070C0'/>
                   </colorScale></cfRule>
                 </conditionalFormatting>
                 <conditionalFormatting sqref='B1:B3'>
                   <cfRule type='iconSet' priority='2'><iconSet showValue='0'>
                     <cfvo type='percent' val='0'/><cfvo type='num' val='0' gte='0'/><cfvo type='num' val='900000' gte='0'/>
                   </iconSet></cfRule>
                   <cfRule type='cellIs' priority='1' stopIfTrue='1' operator='greaterThanOrEqual'>
                     <formula>900000</formula>
                   </cfRule>
                 </conditionalFormatting></worksheet>
                 """
    let path = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)
    let book = expect Xlsx.Workbook.load(path)
    let sheet = ref book.sheets[0]
    Swag.require(sheet.conditionalVisual({0, 0}, 0).fill == 0xFFC00000)
    Swag.require(sheet.conditionalVisual({1, 0}, 50).fill == 0xFFFFFF00)
    Swag.require(sheet.conditionalVisual({2, 0}, 100).fill == 0xFF0070C0)
    Swag.require(sheet.conditionalVisual({0, 1}, -1).icon == 0xFFF86A62)
    Swag.require(sheet.conditionalVisual({1, 1}, 899999).icon == 0xFFFFCE55)
    Swag.require(not sheet.conditionalVisual({1, 1}, 899999).showValue)
    Swag.require(not sheet.conditionalVisual({2, 1}, 900000).icon)
    Swag.require(sheet.conditionalVisual({2, 1}, 900000).showValue)
}
