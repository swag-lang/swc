#global internal
#global namespace Viewers.Xlsx

using Core

struct WorksheetPrintSettings
{
    area:       MergedCells = {first: {Swag.U32.Max, 0}}
    firstTitle: u32
    endTitle:   u32
}

private func localPrintReference(source, sheet: string)->string fail
{
    let delimiter = Utf8.lastIndexOf(source, '!'_rune)
    if delimiter == Swag.U64.Max or (try decodeWorksheetName(source[until delimiter])) != sheet
    {
        fail Errors.InvalidFormatError{}
    }

    return source[delimiter + 1 to]
}

private func printTitleEndpoint(source: string)->{row: bool, index: u32} fail
{
    let value = source.count and source[0] == '$'_u8 ? source[1 to] : source
    if not value.count
    {
        fail Errors.InvalidFormatError{}
    }

    if Latin1.isDigit(value[0])
    {
        for byte in value where not Latin1.isDigit(byte)
        {
            fail Errors.InvalidFormatError{}
        }

        let address = try Address.parse(Format.toString("A%", value))
        return {true, address.row}
    }

    for byte in value where byte < 'A'_u8 or byte > 'Z'_u8
    {
        fail Errors.InvalidFormatError{}
    }

    let address = try Address.parse(Format.toString("%1", value))
    return {false, address.column}
}

// Print_Titles can carry one row range and one column range separated by a comma.
private func readPrintTitleRows(source, sheet: string)->{first: u32, end: u32}
{
    var quoted = false
    var columns = false
    var first  = 0_u64
    var result: #returntype
    for index in source.count + 1
    {
        if index < source.count and source[index] == '\''_u8
        {
            quoted = not quoted
        }

        if index < source.count and (quoted or source[index] != ','_u8)
        {
            continue
        }

        let clause = Latin1.trim(source[first until index])
        first = index + 1
        let reference = catch localPrintReference(clause, sheet) { return {0, 0}; }
        let colon = Utf8.indexOf(reference, ':'_rune)
        if colon == Swag.U64.Max
        {
            return {0, 0}
        }

        let start = catch printTitleEndpoint(reference[until colon]) { return {0, 0}; }
        let last  = catch printTitleEndpoint(reference[colon + 1 to]) { return {0, 0}; }
        if last.row != start.row or last.index < start.index or (start.row ? result.end != 0 : columns)
        {
            return {0, 0}
        }

        if start.row
        {
            result = {start.index, last.index + 1}
        }
        else
        {
            columns = true
        }
    }

    return result
}

func readWorksheetPrintSettings(names: [..] const DefinedName, index: u64, sheet: string)->WorksheetPrintSettings
{
    var result: #returntype
    for ref name in names where name.sheet == index and name.value.count <= 1024
    {
        var source = Latin1.trim(name.value)
        if source.count and source[0] == '='_u8
        {
            source = Latin1.trim(source[1 to])
        }

        if Utf8.compare(name.name, "_xlnm.Print_Area", .UnicodeNoCase) == 0
        {
            let local = catch localPrintReference(source, sheet) { continue; }
            var reference = String.from(local)
            reference.replace("$", "")
            result.area = catch conditionalRange(reference) { continue; }
        }
        else if Utf8.compare(name.name, "_xlnm.Print_Titles", .UnicodeNoCase) == 0
        {
            let rows = readPrintTitleRows(source, sheet)
            result.firstTitle = rows.first
            result.endTitle   = rows.end
        }
    }

    return result
}
