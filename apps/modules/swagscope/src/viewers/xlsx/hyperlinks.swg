#global internal
#global namespace Viewers.Xlsx

using Core

struct WorksheetHyperlink
{
    range:    MergedCells
    target:   String
    external: bool
}

private func hyperlinkRange(source: string)->MergedCells fail
{
    let separator = Utf8.indexOf(source, ':'_rune)
    let first     = try referenceAddress(separator == Swag.U64.Max ? source : source[until separator])
    let last      = separator == Swag.U64.Max ? first : try referenceAddress(source[separator + 1 to])
    if first.row > last.row or first.column > last.column
    {
        fail Errors.InvalidFormatError{}
    }

    return {first, last}
}

impl Sheet
{
    mtd readHyperlinks(source: string, parts: *const Package.PartReader, worksheetPath: string, budget: u64) fail
        where ends .hyperlinks
    {
        var scan = Package.Scanner.create(source)
        var token:    Package.Token
        var local:    Array!{Package.Relationship}
        var outgoing: Array!{Package.ExternalRelationship}
        var haveRelations = false
        while scan.next(ref token)
        {
            if token.kind != .Start or not token.isElement("hyperlink")
            {
                continue
            }

            let range    = catch hyperlinkRange(Latin1.trim(token.attribute("ref") orelse "")) { continue; }
            var item     = WorksheetHyperlink{range: range}
            let location = Latin1.trim(token.attribute("location") orelse "")
            if let id = token.attribute("id")
            {
                if not haveRelations
                {
                    local         = catch parts.relationships(worksheetPath) orelse {}
                    outgoing      = catch parts.externalRelationships(worksheetPath) orelse {}
                    haveRelations = true
                }

                for ref relation in local where relation.id == id and not relation.fragment.isEmpty()
                {
                    item.target = relation.fragment
                    break
                }

                for ref relation in outgoing where relation.id == id and Utf8.endsWith(relation.kind, "/hyperlink")
                {
                    item.target   = relation.target
                    item.external = true
                    break
                }
            }
            else if location.count
            {
                item.target = location[0] == '#'_u8 ? location[1 to] : location
            }

            if not item.target.isEmpty()
            {
                .readingBytes += #sizeof(WorksheetHyperlink) + item.target.count
                if .readingBytes > budget
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                .hyperlinks.add(#move item)
            }
        }
    }

    mtd const hyperlinkAt(address: Address)->maybe *const WorksheetHyperlink
    {
        for ref link in .hyperlinks where address.row >= link.range.first.row and
                                          address.row <= link.range.last.row and
                                          address.column >= link.range.first.column and
                                          address.column <= link.range.last.column
        {
            return link
        }

        return null
    }
}
