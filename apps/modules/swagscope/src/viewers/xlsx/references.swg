#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

struct WorksheetVector
{
    sheet: u64 = Swag.U64.Max
    first: Address
    rows:  u32
    cols:  u32
}

func referenceAddress(reference: string)->Address fail
{
    var cleaned: String
    for byte in reference where byte != '$'_u8
    {
        cleaned += byte
    }

    return try Address.parse(cleaned)
}

// A stored reference to one row or column of cached values.
func worksheetVector(reference: string, sheets: [..] const Sheet, sheetIndex: u64)->WorksheetVector fail
{
    var result    = WorksheetVector{sheet: sheetIndex}
    var addresses = reference
    let delimiter = Utf8.lastIndexOf(reference, '!'_rune)
    if delimiter != Swag.U64.Max
    {
        let name = try decodeWorksheetName(reference[0 until delimiter])
        result.sheet = Swag.U64.Max
        for ref sheet, index in sheets where sheet.name == name
        {
            result.sheet = index
            break
        }

        addresses = reference[delimiter + 1 to]
    }

    let colon = Utf8.indexOf(addresses, ':'_rune)
    result.first = try referenceAddress(colon == Swag.U64.Max ? addresses : addresses[0 until colon])
    let last = colon == Swag.U64.Max ? result.first : try referenceAddress(addresses[colon + 1 to])
    if result.sheet >= sheets.count or
       last.row < result.first.row or
       last.column < result.first.column or
       (last.row != result.first.row and last.column != result.first.column)
    {
        fail Errors.InvalidFormatError{}
    }

    result.rows = last.row - result.first.row + 1
    result.cols = last.column - result.first.column + 1
    return result
}

impl WorksheetVector
{
    mtd const count()->u32 => Math.max(.rows, .cols)

    mtd const matches(other: WorksheetVector)->bool
    {
        return .sheet == other.sheet and
               .first == other.first and
               .rows == other.rows and
               .cols == other.cols
    }

    mtd const address(index: u32)->Address
    {
        return {.first.row + (.rows == 1 ? 0 : index),
                .first.column + (.cols == 1 ? 0 : index)}
    }
}

func worksheetRangeList(source: string)->Array!{MergedCells}
{
    var result: #returntype
    var first = 0_u64
    for last in 0 until source.count + 1
    {
        if last == source.count or Latin1.isSpace(source[last])
        {
            if first < last
            {
                let range = catch conditionalRange(source[first until last]) { first = last + 1
                    continue }
                result.add(range)
            }

            first = last + 1
        }
    }

    return result
}

private const MaxDefinedNames = 1024

struct DefinedName
{
    name:  String
    value: String
    sheet: u64 = Swag.U64.Max
}

func readDefinedNames(source: string)->Array!{DefinedName}
{
    var result: #returntype
    var names = false
    var item:   DefinedName
    var scan  = Package.Scanner.create(source)
    var token:  Package.Token
    while scan.next(ref token) and result.count < MaxDefinedNames
    {
        if token.kind == .Start and token.isElement("definedNames")
        {
            names = not token.empty
        }
        else if names and token.kind == .End and token.isElement("definedNames")
        {
            break
        }
        else if names and token.kind == .Start and token.isElement("definedName")
        {
            item = {}
            if not token.empty
            {
                item.name = token.attribute("name") orelse ""
                if let localIndex = token.attribute("localSheetId")
                {
                    item.sheet = catch StrConv.toU64(localIndex) orelse Swag.U64.Max - 1
                }
            }
        }
        else if names and not item.name.isEmpty() and token.kind == .Text
        {
            item.value += token.text
        }
        else if names and not item.name.isEmpty() and token.kind == .End and token.isElement("definedName")
        {
            item.value.trim()
            result.add(#move item)
            item = {}
        }
    }

    return result
}

func definedName(names: [..] const DefinedName, name: string, worksheet: u64)->maybe *const DefinedName
    where result from names
{
    var entry: maybe *const DefinedName
    for ref candidate in names where Utf8.compare(candidate.name, name, .UnicodeNoCase) == 0
    {
        if candidate.sheet == worksheet
        {
            return candidate
        }

        if candidate.sheet == Swag.U64.Max
        {
            entry = candidate
        }
    }

    return entry
}
