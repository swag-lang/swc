#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Viewers

#test
{
    let cache = "<pivotCacheDefinition><cacheFields><cacheField name='Project'/><cacheField name='Region'/><cacheField name='Status'/></cacheFields></pivotCacheDefinition>"
    let fields = Xlsx.readPivotFields(cache)
    let definition = "<pivotTableDefinition name='Project Summary'><location ref='A1:O31'/><rowFields><field x='1'/><field x='2'/><field x='99'/></rowFields><dataFields><dataField name='Count of Project'/></dataFields><extLst><ext><x14:pivotTableDefinition hideValuesRow='1'/></ext></extLst></pivotTableDefinition>"
    let pivot = expect Xlsx.readSavedPivot(definition, fields.toSlice())
    Swag.require(pivot.name == "Project Summary")
    Swag.require(pivot.range.first.label() == "A1" and pivot.range.last.label() == "O31")
    Swag.require(pivot.rows.count == 2 and pivot.rows[0] == "Region" and pivot.rows[1] == "Status")
    Swag.require(pivot.values.count == 1 and pivot.values[0] == "Count of Project")

    var error: Swag.Error
    discard catch Xlsx.readSavedPivot("<pivotTableDefinition name='Missing range'/>", fields.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}
