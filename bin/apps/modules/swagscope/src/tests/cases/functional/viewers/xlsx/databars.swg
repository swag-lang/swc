#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Viewers

#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/monthly-budget.xlsx"))
    let sheet    = ref workbook.sheets[0]
    let cell     = unwrap sheet.cellAt({3, 4})
    let bar      = unwrap sheet.dataBarAt({3, 4})
    Swag.require(cell.merge != Swag.U32.Max and sheet.merges[cell.merge].last == Xlsx.Address{4, 6})
    Swag.require(cell.text == "2336" and cell.number == 2336)
    Swag.require(bar.lower == 0 and bar.upper == 3750 and not bar.showValue and not bar.gradient)
    Swag.require(bar.color == 0xFF7FD13B and Math.abs(bar.fraction(cell.number) - 0.62293333) < 0.00001)
    Swag.require(not sheet.dataBarAt({3, 7}))
}

#test
{
    let source   = """
                 <worksheet>
                   <conditionalFormatting sqref="A1 B2:C3">
                     <cfRule type="dataBar">
                       <dataBar showValue="1"><cfvo type="num" val="0"/><cfvo type="num" val="100"/>
                         <color rgb="FF123456"/>
                       </dataBar>
                       <extLst><ext><x14:id>first</x14:id></ext></extLst>
                     </cfRule>
                   </conditionalFormatting>
                   <extLst><ext><x14:conditionalFormattings><x14:conditionalFormatting>
                     <x14:cfRule type="dataBar" id="first">
                       <x14:dataBar showValue="0" gradient="0" minLength="0" maxLength="100">
                         <x14:cfvo type="num"><xm:f>0</xm:f></x14:cfvo>
                         <x14:cfvo type="num"><xm:f>Ceiling</xm:f></x14:cfvo>
                       </x14:dataBar>
                     </x14:cfRule><xm:sqref>A1 B2:C3</xm:sqref>
                   </x14:conditionalFormatting></x14:conditionalFormattings></ext></extLst>
                 </worksheet>
                 """
    let workbook = """
                   <workbook><definedNames>
                     <definedName name="Ceiling">200</definedName>
                     <definedName name="Ceiling" localSheetId="0">'Local'!$A$1</definedName>
                   </definedNames></workbook>
                   """
    let names    = Xlsx.readDefinedNames(workbook)
    let theme    = Package.OfficeTheme.defaults()
    let colors   = expect Xlsx.CellColors.parse("", ref theme)
    var drafts   = Xlsx.readDataBars(source, ref colors)
    var sheets: [1] Xlsx.Sheet
    sheets[0].name = "Local"
    var row: Xlsx.Row
    row.cells.add(Xlsx.Cell{number: 80, numeric: true})
    sheets[0].rows.add(#move row)

    let bars = Xlsx.resolveDataBars(drafts.toSlice(), names.toSlice(), sheets, 0)
    Swag.require(bars.count == 2 and bars[1].range.last == Xlsx.Address{2, 2})
    Swag.require(bars[0].upper == 80 and bars[0].color == 0xFF123456)
    Swag.require(not bars[0].showValue and not bars[0].gradient)
    Swag.require(bars[0].fraction(20) == 0.25)
}
