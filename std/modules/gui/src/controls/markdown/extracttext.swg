#global #[Swag.StrictSafety]
#global public
#global namespace Markdown

using Core

private func extractTableText(source, cellSeparator: string)->String
{
    var result: String
    var inline: InlineView
    let rows = Tokenize.splitLines(source)
    for row, index in rows where index != 1
    {
        if not result.isEmpty()
        {
            result += "\n"
        }

        let cells = parseTableCells(row)
        for ref cell, column in cells
        {
            if column
            {
                result += cellSeparator
            }

            inline.parse(renderInline(cell.toString()).toString())
            result += inline.text()
        }
    }

    return result
}

// Returns the readable body of UTF-8 Markdown as an owned string.
//
// The projection follows source order and uses the reader's syntax for prose, code, formulas
// and tables. Links contribute their labels, and images contribute their alternative text.
// `cellSeparator` stands between the cells of a table row.
func extractText(source: string, cellSeparator = " ")->String
    where waits
    where ends any HtmlDocument.nodes
{
    var result: String
    var inline: InlineView
    let blocks = parseBlocks(source)
    for ref block in blocks where block.kind != .Metadata and block.kind != .TableOfContents
    {
        var text: String
        switch block.kind
        {
        case .Html:
            text = HtmlView.extractText(block.text.toString())

        case .Math:
            text = block.text

        case .Table:
            text = extractTableText(block.text.toString(), cellSeparator)

        default:
            inline.parse(block.text.toString())
            text = inline.text()
        }

        text.trim()
        if not text.isEmpty()
        {
            if not result.isEmpty()
            {
                result += "\n"
            }

            result += text
        }
    }

    return result
}
