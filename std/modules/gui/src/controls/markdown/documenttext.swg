#global #[Swag.StrictSafety]
#global public
#global namespace Markdown

using Core

// About how much source one call of [[Gui.Markdown.readText]] reads.
private const ReadChunkSize = 64 * 1024_u64

// Names a block of a Markdown document, and where its words begin in the text read with it.
struct TextBlock
{
    public
    {
        sourceOffset: u64     // Byte offset of the block in the Markdown source.
        start:        u64     // Byte offset of its first word in [[Gui.Markdown.DocumentText.text]].
    }
}

// The words of consecutive blocks of a Markdown document, for finding a passage in them.
//
// The text is the one a [[Gui.Markdown.View]] displays: markup leaves no trace, so a phrase stays
// whole across a link or an emphasis, and a line feed separates blocks and table cells, so a phrase
// never runs from one into the next.
struct DocumentText
{
    public
    {
        text:   String     // The words of the blocks in document order, encoded in UTF-8.
        blocks: Array!{TextBlock}     // The blocks `text` was read from, in the same order.
    }
}

private impl DocumentText
{
    mtd addTable(source: string, inline: *InlineView)
    {
        let lines = Tokenize.splitLines(source)
        if lines.count < 2
        {
            return
        }

        // Every row of a table view holds the same number of cells, empty ones included.
        let columns = Math.max((parseTableCells(lines[0])).count, (parseTableCells(lines[1])).count)
        for line, index in lines where index != 1 and (index == 0 or (Latin1.trim(line)).count)
        {
            let cells = parseTableCells(line)
            for column in columns
            {
                if column < cells.count
                {
                    inline.parse(renderInline(cells[column].toString()).toString())
                    .text += inline.text()
                }

                .text += "\n"
            }
        }
    }

    mtd addBlock(block: *const Block, sourceOffset: u64, inline: *InlineView)
    {
        .blocks.add({sourceOffset + block.sourceOffset, .text.length})
        switch block.kind
        {
        case .Math:
            .text += block.text

        case .Table:
            .addTable(block.text.toString(), inline)

        case .Html:
            var document = HtmlDocument.create()
            var parser: HtmlParser
            parser.start(ref document, .Fragment)
            parser.feed(block.text.toString())
            parser.finish()
            .text += (HtmlDocumentText.read(ref document)).text

        default:
            inline.parse(blockDisplayText(block.kind, block.text).toString())
            .text += inline.text()
        }

        .text += "\n"
    }
}

// Reads the words of the blocks from `offset`, and moves `offset` to the first block after them.
//
// Start at zero and read until `offset` reaches the end of `source`. A call reads whole blocks, about
// 64 KiB of source at a time, so a caller can stop between two calls. Pass a match to
// [[Gui.Markdown.View.revealText]] as the source offset of its block and its place inside that block.
// It uses no window and can run on a worker.
func readText(source: string, offset: *u64)->DocumentText
    where waits
    where ends any HtmlDocument.nodes
{
    var result: #returntype
    let start = deref offset
    if start >= source.count
    {
        return result
    }

    // A block longer than a chunk is searched again for its end in twice as much source.
    var size = ReadChunkSize
    var end: u64
    while not end
    {
        end  = source.count - start <= size ? source.count - start : streamBoundary(source[start until start + size], start == 0)
        size *= 2
    }

    deref offset = start + end
    let blocks = parseBlocks(source[start until start + end], frontmatter: start == 0)
    var inline: InlineView
    for ref block in blocks
    {
        result.addBlock(block, start, ref inline)
    }

    return result
}
