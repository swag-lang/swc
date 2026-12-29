#global #[Swag.StrictSafety]
#global internal
#global namespace Markdown

using Core

const MaxPrintSource         = 1024 * 1024_u64
private const MaxPrintMarkup = 8 * 1024 * 1024_u64

private const PrintStyles = """

    <style>
    body { margin: 0; font-family: sans-serif; font-size: 14px; line-height: 1.45; overflow-wrap: anywhere; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.2; margin-block: 0.8em 0.35em; }
    p, .lines { margin-block: 0.45em 0.7em; }
    blockquote { margin-inline: 0; padding-inline-start: 0.8em; border-inline-start: 2px solid #9a9a9a; }
    .lines, pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    .source { padding: 0.5em; background: #f4f4f4; }
    .label, .caption { color: #555; }
    .link { text-decoration: underline; }
    table { border-collapse: collapse; max-width: 100%; margin-block: 0.6em; }
    th, td { border-bottom: 1px solid #bbb; padding: 0.25em 0.6em; text-align: left; }
    img { max-width: 100%; }
    </style>

    """

private func appendPrintCharacter(out: *String, byte: u8)
{
    switch byte
    {
    case '&': deref out += "&amp;"
    case '<': deref out += "&lt;"
    case '>': deref out += "&gt;"
    case '"': deref out += "&quot;"
    default:  deref out += byte
    }
}

private func appendPrintLiteral(out: *String, text: string)
{
    for offset in text.count
    {
        appendPrintCharacter(out, cast(u8, text[offset]))
    }
}

// The parser's inline protocol already made source '<' bytes literal by doubling them.
// Translate only its known formatting tags. Link destinations have no printed representation.
private func appendPrintInline(out: *String, text: string, preserveLines = false)
{
    var offset = 0_u64
    while offset < text.count
    {
        let byte = cast(u8, text[offset])
        if byte != '<'
        {
            if byte == '\n' and not preserveLines
            {
                deref out += "<br>"
            }
            else
            {
                appendPrintCharacter(out, byte)
            }

            offset += 1
            continue
        }

        if offset + 1 < text.count and text[offset + 1] == '<'
        {
            deref out += "&lt;"
            offset    += 2
            continue
        }

        let end = Utf8.indexOf(text, '>'_rune, offset + 1)
        if end == Swag.U64.Max
        {
            appendPrintLiteral(out, text[offset to])
            break
        }

        let tag = text[offset + 1 until end]
        offset = end + 1
        switch tag
        {
        case "b", "/b", "i", "/i", "s", "/s", "sup", "/sup", "sub", "/sub":
            deref out += text[end - tag.count - 1 until offset]

        case "c", "m":
            deref out += "<code>"

        case "/c", "/m":
            deref out += "</code>"

        case "h":
            deref out += "<mark>"

        case "/h":
            deref out += "</mark>"

        case "a":
            deref out += "<span class=\"link\">"

        case "p1", "p3":
            deref out += "<span class=\"label\">"

        case "/a", "/p", "/p1", "/p3":
            deref out += "</span>"

        case "lb", "lu", "lc":

            // The protocol stores a placeholder star in these marker spans.
            let close = Utf8.indexOf(text, "</", offset)
            if close != Swag.U64.Max
            {
                deref out += tag == "lb" ? "•" : tag == "lu" ? "[ ]" : "[x]"
                offset    = close
            }

        case "t":
            let close = Utf8.indexOf(text, "</t>", offset)
            offset = close == Swag.U64.Max ? text.count : close + 4

        case "img":
            let altEnd = Utf8.indexOf(text, "</img><src>", offset)
            if altEnd != Swag.U64.Max
            {
                let sourceStart = altEnd + 11
                let sourceEnd   = Utf8.indexOf(text, "</src>", sourceStart)
                if sourceEnd != Swag.U64.Max
                {
                    let alt    = text[offset until altEnd]
                    let source = text[sourceStart until sourceEnd]
                    if Utf8.startsWith(source, "data:")
                    {
                        deref out += "<img src=\""
                        appendPrintLiteral(out, source)
                        deref out += "\" alt=\""
                        appendPrintLiteral(out, alt)
                        deref out += "\">"
                    }
                    else
                    {
                        deref out += "<span class=\"caption\">"
                        appendPrintLiteral(out, alt)
                        deref out += "</span>"
                    }

                    offset = sourceEnd + 6
                }
            }
        }
    }
}

private func appendPrintTable(out: *String, source: string) fail
{
    let lines = Tokenize.splitLines(source)
    deref out += "<table>"
    for line, index in lines where index != 1
    {
        try Print.checkCancelled()
        let cells = parseTableCells(line)
        if cells.count > 64
        {
            fail Errors.OverflowError{}
        }

        deref out += "<tr>"
        for ref cell in cells
        {
            deref out += index == 0 ? "<th>" : "<td>"
            appendPrintInline(out, renderInline(cell.toString()).toString())
            deref out += index == 0 ? "</th>" : "</td>"
        }

        deref out += "</tr>"
        if out.length > MaxPrintMarkup
        {
            fail Errors.OverflowError{}
        }
    }

    deref out += "</table>"
}

private func appendPrintBlock(out: *String, block: *const Block) fail
{
    let text = block.text.toString()
    let kind = block.kind
    switch #complete kind
    {
    case .Heading1, .Heading2, .Heading3, .Heading4, .Heading5, .Heading6:
        let level = cast(u32, kind) - cast(u32, BlockKind.Heading1) + 1
        deref out += Format.toString("<h%>", level)
        appendPrintInline(out, text)
        deref out += Format.toString("</h%>", level)

    case .Paragraph, .Footnote:
        deref out += "<p>"
        appendPrintInline(out, text)
        deref out += "</p>"

    case .List, .TableOfContents:
        deref out += "<div class=\"lines\">"
        appendPrintInline(out, text, preserveLines: true)
        deref out += "</div>"

    case .Quote, .AlertNote, .AlertTip, .AlertImportant, .AlertWarning, .AlertCaution:
        deref out += "<blockquote>"
        appendPrintInline(out, blockDisplayText(kind, text).toString())
        deref out += "</blockquote>"

    case .Rule:
        deref out += "<hr>"

    case .Code, .Metadata:
        deref out += "<pre class=\"source\">"
        appendPrintInline(out, text, preserveLines: true)
        deref out += "</pre>"

    case .Math:
        deref out += "<pre class=\"source\">"
        appendPrintLiteral(out, text)
        deref out += "</pre>"

    case .Table:
        try appendPrintTable(out, text)

    case .Html:
        deref out += text
    }
}

// Returns owned HTML for an offline print or image renderer. Headings, emphasis, lists, code
// and tables keep their structure. Display math is represented as source. Raw HTML is passed
// through, so callers should use a renderer that disables scripts and external resources.
//
// Input is limited to 1 MiB, 8,192 lines and 16 KiB per line, and the HTML to 8 MiB.
// Exceeding these bounds fails with [[Core.Errors.OverflowError]].
public func projectForPrint(source: string)->String fail
    where ends any HtmlDocument.nodes
{
    if source.count > MaxPrintSource
    {
        fail Errors.OverflowError{}
    }

    let lines = Tokenize.splitLines(source)
    if lines.count > 8192
    {
        fail Errors.OverflowError{}
    }

    var headingBytes, contents: u64
    for line in lines
    {
        if line.count > 16 * 1024
        {
            fail Errors.OverflowError{}
        }

        let heading = parseHeading(line)
        if heading.level
        {
            headingBytes += heading.text.count + 16
        }

        if Utf8.compare(Latin1.trim(line), "[TOC]", .Latin1NoCase) == 0
        {
            contents += 1
        }
    }

    if headingBytes * contents > MaxPrintMarkup / 2
    {
        fail Errors.OverflowError{}
    }

    try Print.checkCancelled()
    let blocks = parseBlocks(source)
    var output = String.from(PrintStyles)
    for ref block in blocks
    {
        try Print.checkCancelled()
        try appendPrintBlock(ref output, block)
        if output.length > MaxPrintMarkup
        {
            fail Errors.OverflowError{}
        }
    }

    return output
}
