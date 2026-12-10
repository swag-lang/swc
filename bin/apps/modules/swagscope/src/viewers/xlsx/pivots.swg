#global internal
#global namespace Viewers.Xlsx

using Core

struct SavedPivot
{
    name:   String
    range:  MergedCells
    rows:   Array!{String}
    values: Array!{String}
}

func readPivotFields(source: string)->Array!{String}
{
    var result: #returntype
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token) and result.count < 4096
    {
        if token.kind == .Start and token.isElement("cacheField")
        {
            result.add(String.from(token.attribute("name") orelse ""))
        }
        else if token.kind == .End and token.isElement("cacheFields")
        {
            break
        }
    }

    return result
}

func readSavedPivot(source: string, fields: [..] const String)->SavedPivot fail
{
    var result: #returntype
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    var located = false
    var rowFields = false
    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            if result.name.isEmpty() and token.isElement("pivotTableDefinition")
            {
                result.name = token.attribute("name") orelse ""
            }
            else if token.isElement("location")
            {
                result.range = try conditionalRange(token.attribute("ref") orelse "")
                located = true
            }
            else if token.isElement("rowFields")
            {
                rowFields = not token.empty
            }
            else if rowFields and token.isElement("field") and result.rows.count < 128
            {
                let index = catch StrConv.toU64(token.attribute("x") orelse "") orelse Swag.U64.Max
                if index < fields.count and not fields[index].isEmpty()
                {
                    result.rows.add(fields[index])
                }
            }
            else if token.isElement("dataField") and result.values.count < 128
            {
                if let title = token.attribute("name")
                {
                    result.values.add(String.from(title))
                }
            }
        }
        else if token.kind == .End and token.isElement("rowFields")
        {
            rowFields = false
        }
    }

    if scan.damaged or not located or result.name.isEmpty()
    {
        fail Errors.InvalidFormatError{}
    }

    return result
}

func readWorksheetPivots(parts: *const Package.PartReader, sheetPath: string)->Array!{SavedPivot} fail
{
    var result: #returntype
    let links = try parts.relationships(sheetPath)
    for link in links where Utf8.endsWith(link.kind, "/pivotTable")
    {
        if result.count >= 64
        {
            break
        }

        let source = catch parts.text(link.path, limit: 2 * 1024 * 1024) { continue; }
        let cacheLinks = catch parts.relationships(link.path) orelse {}
        let cachePath = Package.relationshipPath(cacheLinks.toSlice(), "/pivotCacheDefinition")
        var fields: Array!{String}
        if not cachePath.isEmpty()
        {
            let cache = catch parts.text(cachePath, limit: 4 * 1024 * 1024) orelse String{}
            fields = readPivotFields(cache)
        }

        let pivot = catch readSavedPivot(source, fields.toSlice()) { continue; }
        result.add(pivot)
    }

    return result
}
