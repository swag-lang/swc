#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

private const PointsPerInch = 72.0_f32
private const DefaultPaper  = Math.Point{210 * PointsPerInch / 25.4, 297 * PointsPerInch / 25.4}

const WorksheetPrintMargin = 36.0_f32

struct WorksheetPrintMargins
{
    left:   f32 = WorksheetPrintMargin
    right:  f32 = WorksheetPrintMargin
    top:    f32 = WorksheetPrintMargin
    bottom: f32 = WorksheetPrintMargin
}

struct WorksheetPrintPaper
{
    portrait:  Math.Point = DefaultPaper
    margins:   WorksheetPrintMargins
    landscape: bool
    authored:  bool
}

impl WorksheetPrintPaper
{
    mtd readSetup(token: *const Package.Token)
    {
        // OOXML uses the DMPAPER identifiers for saved standard paper sizes.
        var size: Math.Point
        switch token.attribute("paperSize") orelse ""
        {
        case "1": size = {612, 792}
        case "5": size = {612, 1008}
        case "9": size = DefaultPaper
        }

        if size.x > 0
        {
            .portrait = size
            .authored = true
        }

        let orientation = token.attribute("orientation") orelse ""
        if orientation == "portrait" or orientation == "landscape"
        {
            .landscape = orientation == "landscape"
            .authored  = true
        }
    }

    mtd readMargins(token: *const Package.Token)
    {
        func read(value: string, side: *f32)->bool
        {
            let inches = catch StrConv.toF64(value) { return false }
            if not Math.isFinite(inches) or inches < 0 or inches > 14
            {
                return false
            }

            deref side = cast(f32, inches) * PointsPerInch
            return true
        }

        let left   = read(token.attribute("left") orelse "", ref .margins.left)
        let right  = read(token.attribute("right") orelse "", ref .margins.right)
        let top    = read(token.attribute("top") orelse "", ref .margins.top)
        let bottom = read(token.attribute("bottom") orelse "", ref .margins.bottom)
        .authored = .authored or left or right or top or bottom
    }
}

struct WorksheetPrintSettings
{
    area:       MergedCells = {first: {Swag.U32.Max, 0}}
    firstTitle: u32
    endTitle:   u32
    paper:      WorksheetPrintPaper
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

private func printTitleEndpoint(source: string)->struct {row: bool, index: u32} fail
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
private func readPrintTitleRows(source, sheet: string)->struct {first: u32, end: u32}
{
    var quoted  = false
    var columns = false
    var first   = 0_u64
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
        let reference = catch localPrintReference(clause, sheet) { return {0, 0} }
        let colon     = Utf8.indexOf(reference, ':'_rune)
        if colon == Swag.U64.Max
        {
            return {0, 0}
        }

        let start = catch printTitleEndpoint(reference[until colon]) { return {0, 0} }
        let last  = catch printTitleEndpoint(reference[colon + 1 to]) { return {0, 0} }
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

impl WorksheetPrintSettings
{
    mtd readRanges(names: [..] const DefinedName, index: u64, sheet: string)
    {
        for ref name in names where name.sheet == index and name.value.count <= 1024
        {
            var source = Latin1.trim(name.value)
            if source.count and source[0] == '='_u8
            {
                source = Latin1.trim(source[1 to])
            }

            if Utf8.compare(name.name, "_xlnm.Print_Area", .UnicodeNoCase) == 0
            {
                let local     = catch localPrintReference(source, sheet) { continue }
                var reference = String.from(local)
                reference.replace("$", "")
                .area = catch conditionalRange(reference) { continue }
            }
            else if Utf8.compare(name.name, "_xlnm.Print_Titles", .UnicodeNoCase) == 0
            {
                let rows = readPrintTitleRows(source, sheet)
                .firstTitle = rows.first
                .endTitle   = rows.end
            }
        }
    }
}
