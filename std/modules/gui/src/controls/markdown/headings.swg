#global #[Swag.StrictSafety]
#global public
#global namespace Markdown

using Core

// Returns owned headings in source order, using the same block and inline syntax as the view.
//
// Fenced code, metadata, and other non-heading blocks contribute no entries. Offsets address
// the supplied UTF-8 source and can be passed to [[Gui.Markdown.View.revealHeading]].
func parseHeadings(source: string)->Array!{DocumentHeading}
    where waits
{
    var result: #returntype
    let blocks = parseBlocks(source, headingsOnly: true)
    var inline: InlineView
    for ref block in blocks where block.kind >= .Heading1 and block.kind <= .Heading6
    {
        var heading: DocumentHeading
        inline.parse(block.text.toString())
        heading.title        = inline.text()
        heading.level        = cast(u32, block.kind) - cast(u32, BlockKind.Heading1) + 1
        heading.sourceOffset = block.sourceOffset
        result.add(#move heading)
    }

    return result
}

// Returns the source offset of the heading a link fragment names, or `U64.Max` when none does.
//
// `fragment` is written without its `#` and may hold `%XX` escapes. A heading is named by its
// lowercase text, with spaces turned into hyphens and punctuation other than `-` and `_` removed.
// A repeated name takes the suffix `-1`, `-2` and so on, in document order.
func headingOffset(headings: [..] const DocumentHeading, fragment: string)->u64
{
    let decoded = htmlDecodePercent(fragment)
    if decoded.isEmpty() or not Utf8.isValid(decoded.toSlice())
    {
        return Swag.U64.Max
    }

    let wanted = decoded.toLower(.Unicode)
    var uses: HashTable!{String, u32}
    for ref heading in headings
    {
        var name = headingName(heading.title.toString())
        if let previous = uses.tryFind(name)
        {
            previous.value += 1
            name += Format.toString("-%", previous.value)
        }
        else
        {
            uses.add(name, 0)
        }

        if name == wanted
        {
            return heading.sourceOffset
        }
    }

    return Swag.U64.Max
}

private func headingName(title: string)->String
{
    var result: #returntype
    Utf8.visitRunes(title)
    {
        if c == ' '
        {
            result += '-'
        }
        else if Unicode.isWord(c) or c == '-'
        {
            result.append(Unicode.toLower(c))
        }
    }

    return result
}
