#global #[Swag.StrictSafety]
#global public
#global namespace Markdown

using Core

private func appendTableCellText(result: *String, source: string, pendingSpace: *bool)
{
    for character in source
    {
        if character == ' ' or character == '\t' or character == '\n' or character == '\r'
        {
            deref pendingSpace = true
            continue
        }

        if deref pendingSpace and not result.isEmpty()
        {
            deref result += ' '
        }

        deref pendingSpace = false
        if character < 128 and not Latin1.isLetterOrDigit(cast(u8, character))
        {
            // Decode punctuation as text after the Markdown table structure has been parsed.
            deref result += Format.toString("&#%;", cast(u32, character))
        }
        else
        {
            deref result += character
        }
    }
}

private func appendPlainTableCell(result: *String, document: *const HtmlDocument, cell: u32)->bool
{
    var text: String
    var pendingSpace = false
    for child in document.children(cell)
    {
        let node = document.constNode(child)
        if node.kind == .Text
        {
            appendTableCellText(ref text, document.textOf(child), ref pendingSpace)
        }
        else if node.tag == .Br
        {
            pendingSpace = true
        }
        else
        {
            return false
        }
    }

    deref result += " "
    deref result += text.toString()
    deref result += " |"
    return true
}

// Projects a single flat HTML table into Markdown using its text and header row.
//
// Reads fragments up to 64 KiB and accepts up to 128 rows and 32 columns. Each row must
// have the same number of cells, and the first must consist of header cells. Wrapper
// div elements and stylesheets carry no information into the result. The output
// contains table syntax and escaped cell text. Unsupported fragments return an empty string.
func tableFromHtml(source: string)->String
    where ends any HtmlDocument.nodes
{
    const MaxRows    = 128_u64
    const MaxColumns = 32_u64
    if not source.count or source.count > 64 * 1024
    {
        return {}
    }

    var document: HtmlDocument
    var parser:   HtmlParser
    parser.start(ref document, .Fragment)
    parser.feed(source)
    parser.finish()
    if parser.depthCapped
    {
        return {}
    }

    var table = HtmlNoNode
    var rows: Array!{u32}
    for ref node, index in document.nodes
    {
        if node.kind == .Element
        {
            switch node.tag
            {
            case .Table:
                if table != HtmlNoNode
                {
                    return {}
                }

                table = cast(u32, index)

            case .Tr:
                if table == HtmlNoNode or rows.count >= MaxRows
                {
                    return {}
                }

                let parent = document.constNode(node.parent)
                if node.parent != table and
                   (parent.parent != table or
                    (parent.tag != .THead and parent.tag != .TBody and parent.tag != .TFoot))
                {
                    return {}
                }

                rows.add(cast(u32, index))

            case .Div, .Style, .THead, .TBody, .TFoot, .Td, .Th, .Br:
                continue

            default:
                return {}
            }
        }
        else if node.kind == .Text and Latin1.trim(document.textOf(cast(u32, index))).count
        {
            let tag = document.constNode(node.parent).tag
            if tag != .Td and tag != .Th and tag != .Style
            {
                return {}
            }
        }
    }

    if rows.isEmpty()
    {
        return {}
    }

    var result: #returntype
    var columns = 0_u64
    for row, index in rows
    {
        var count = 0_u64
        result += "|"
        for cell in document.children(row)
        {
            let node = document.constNode(cell)
            if node.kind == .Text and not Latin1.trim(document.textOf(cell)).count
            {
                continue
            }

            let columnSpan = document.attribute(cell, "colspan")
            let rowSpan    = document.attribute(cell, "rowspan")
            if (node.tag != .Th and (not index or node.tag != .Td)) or
               count >= MaxColumns or
               (columnSpan.count and columnSpan != "1") or
               (rowSpan.count and rowSpan != "1") or
               not appendPlainTableCell(ref result, ref document, cell)
            {
                return {}
            }

            count += 1
        }

        result += "\n"
        if not index
        {
            if not count or count * rows.count > 2048
            {
                return {}
            }

            columns = count
            result  += "|"
            for _ in count
            {
                result += " --- |"
            }

            result += "\n"
        }
        else if count != columns
        {
            return {}
        }
    }

    return result
}
