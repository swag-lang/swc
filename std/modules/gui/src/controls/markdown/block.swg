#global public
#global namespace Markdown

using Core

internal enum BlockKind
{
    Paragraph
    Heading1
    Heading2
    Heading3
    Heading4
    Heading5
    Heading6
    List
    Quote
    Code
    Table
    Html
    Math
    Rule
    Metadata
    TableOfContents
    Footnote
    AlertNote
    AlertTip
    AlertImportant
    AlertWarning
    AlertCaution
}

internal struct Block
{
    kind:         BlockKind
    text:         String
    sourceOffset: u64
    fenceInfo:    String
}

private func visualHeadingKind(level: u32)->BlockKind
{
    switch level
    {
    case 1:  return .Heading1
    case 2:  return .Heading2
    case 3:  return .Heading3
    case 4:  return .Heading4
    case 5:  return .Heading5
    default: return .Heading6
    }
}

private func appendBlock(blocks: *Array!{Block}, kind: BlockKind, text: #move String)
{
    if text.isEmpty() and (kind < .AlertNote or kind > .AlertCaution)
    {
        return
    }

    blocks.add(Block{kind, #move text})
}

private func alertKind(name: string)->BlockKind
{
    if Utf8.compare(name, "NOTE", .Latin1NoCase) == 0
    {
        return .AlertNote
    }

    if Utf8.compare(name, "TIP", .Latin1NoCase) == 0
    {
        return .AlertTip
    }

    if Utf8.compare(name, "IMPORTANT", .Latin1NoCase) == 0
    {
        return .AlertImportant
    }

    if Utf8.compare(name, "WARNING", .Latin1NoCase) == 0
    {
        return .AlertWarning
    }

    if Utf8.compare(name, "CAUTION", .Latin1NoCase) == 0
    {
        return .AlertCaution
    }

    return .Quote
}

private func alertTitle(kind: BlockKind)->string
{
    switch kind
    {
    case .AlertNote:      return strings().markdown_AlertNote
    case .AlertTip:       return strings().markdown_AlertTip
    case .AlertImportant: return strings().markdown_AlertImportant
    case .AlertWarning:   return strings().markdown_AlertWarning
    case .AlertCaution:   return strings().markdown_AlertCaution
    default:              return ""
    }
}

// Keep parsed alert bodies independent of the current language, including queued stream blocks.
internal func blockDisplayText(kind: BlockKind, body: string)->String
{
    let title = alertTitle(kind)
    if not title.count
    {
        return body
    }

    var result = Format.toString("<b><p1>%</p></b>", title)
    if body.count
    {
        result += "\n"
        result += body
    }

    return result
}

// One live ordinal of the ordered list being rendered, per indentation level.
private struct OrderedCounter
{
    indent: u32
    value:  u64
}

// Reports whether a line opens an HTML block by asking the HTML parser what element the source
// actually creates. Inline phrasing tags stay in Markdown paragraphs and are handled by
// renderInline.
internal func isHtmlBlockStart(line: string)->bool
{
    let trimmed = Latin1.trim(line)
    if not trimmed.count or trimmed[0] != '<'
    {
        return false
    }

    if Utf8.startsWith(trimmed, "<!--")
    {
        return true
    }

    if Utf8.startsWith(trimmed, "</")
    {
        let end = Utf8.indexOf(trimmed, '>'_rune, 2)
        if end != Swag.U64.Max
        {
            return HtmlParser.startsBlock(HtmlDocument.tagFromName(String.from(Latin1.trim(trimmed[2 until end])).toLower().toString()))
        }
    }

    // A fragment: this asks the HTML parser what the line starts, not what document it makes.
    var document = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref document, .Fragment)
    parser.feed(trimmed)
    parser.finish()

    for child in document.children(0)
    {
        let node = document.constNode(child)
        if node.kind != .Element or node.tag == .Unknown
        {
            continue
        }

        if HtmlParser.startsBlock(node.tag)
        {
            return true
        }

        switch node.tag
        {
        case .Html, .Head, .Body, .Base, .Link, .Meta, .Style, .Img, .Picture: return true
        default: continue
        }
    }

    return false
}

// The opening token gives both the width of the opener and the matching closing token.
internal func displayMathDelimiter(line: string)->string
{
    if Utf8.startsWith(line, "$$")
    {
        return "$$"
    }

    return Utf8.startsWith(line, "\\[") ? "\\]" : ""
}

internal func displayMathEnd(line, delimiter: string)->u64
{
    var escaped = false
    for character, index in line
    {
        if not escaped and character == delimiter[0] and Utf8.startsWith(line[index to], delimiter)
        {
            return index
        }

        escaped = character == '\\' and not escaped
    }

    return Swag.U64.Max
}

// A blank line, a heading or a fence cannot be part of a TeX expression, so display math that has
// not closed by then never will: its opener stays literal and the document resumes there.
internal func endsUnclosedMath(line: string)->bool
{
    let trimmed = Latin1.trim(line)
    return not trimmed.count or parseHeading(line).level != 0 or parseFence(line).found
}

// Reports whether a line maps a key, as the first entry of a YAML front matter does.
private func isMetadataEntry(line: string)->bool
{
    if not line.count or line[0] == ' ' or line[0] == '\t'
    {
        return false
    }

    let colon = Utf8.indexOf(line, ':'_rune, 0)
    if colon == Swag.U64.Max or colon == 0
    {
        return false
    }

    if colon + 1 < line.count and line[colon + 1] != ' ' and line[colon + 1] != '\t'
    {
        return false
    }

    if line[0] == '"' or line[0] == '\''
    {
        return true
    }

    for index in colon
    {
        let value = line[index]
        if value < 0x80 and not Latin1.isLetterOrDigit(value) and value != '_' and value != '-' and value != '.'
        {
            return false
        }
    }

    return true
}

// Recognizes a front matter at the head of a document. `---` is also a thematic break, so the
// envelope needs a key right after its opener, comments apart, or no content at all.
//
// `opens` stays true while the lines read so far can still begin one, and `close` is the index of
// the closing line, zero until it is there. A front matter that never closes is ordinary Markdown.
internal func scanFrontMatter(lines: [..] const string)->struct { opens: bool, close: u64 }
{
    if not lines.count or Latin1.trim(lines[0]) != "---"
    {
        return {opens: false, close: 0}
    }

    var hasEntry = false
    for index in 1 until lines.count
    {
        let trimmed = Latin1.trim(lines[index])
        if trimmed == "---" or trimmed == "..."
        {
            let opens = hasEntry or index == 1
            return {opens: opens, close: opens ? index : 0}
        }

        if hasEntry
        {
            continue
        }

        if not trimmed.count
        {
            // A blank line right after the opener leaves a thematic break.
            if index == 1
            {
                return {opens: false, close: 0}
            }

            continue
        }

        if trimmed[0] == '#'
        {
            continue
        }

        if not isMetadataEntry(lines[index])
        {
            // The last line may be the beginning of a key that the next read completes.
            return {opens: index + 1 == lines.count, close: 0}
        }

        hasEntry = true
    }

    return {opens: true, close: 0}
}

internal func parseBlocks(source: string, headingsOnly = false, inheritedReferences: maybe [..] const Reference = null, frontmatter = true)->Array!{Block}
{
    var result:     #returntype
    let lines = Tokenize.splitLines(Utf8.startsWith(source, "\uFEFF") ? source[3 to] : source)
    var index = 0_u64
    var references: Array!{Reference}
    references.add(inheritedReferences)

    for line in lines
    {
        let definition = parseReferenceDefinition(line)
        if definition.found and not definition.footnote
        {
            var reference: Reference
            reference.name   = definition.name
            reference.target = referenceTarget(definition.value)
            references.add(#move reference)
        }
    }

    var metadataClose = 0_u64
    if frontmatter
    {
        metadataClose = scanFrontMatter(lines.toSlice()).close
    }

    if metadataClose
    {
        var metadata: String
        index = 1
        while index < metadataClose
        {
            metadata += richText(lines[index])
            metadata += "\n"
            index    += 1
        }

        index += 1
        if not headingsOnly
        {
            appendBlock(ref result, .Metadata, #move metadata)
        }
    }

    while index < lines.count
    {
        let raw        = lines[index]
        let firstBlock = result.count

        // Keep the source identity even when inline markup changes the displayed text. A
        // streaming window can then preserve the exact visible block across an overlap.
        defer
        {
            var blockIndex = firstBlock
            while blockIndex < result.count
            {
                let kind = result[blockIndex].kind
                if headingsOnly and (kind < .Heading1 or kind > .Heading6)
                {
                    result.removeAtOrdered(blockIndex)
                }
                else
                {
                    if not result[blockIndex].sourceOffset
                    {
                        result[blockIndex].sourceOffset = cast(u64, (raw.buffer - source.buffer))
                    }

                    blockIndex += 1
                }
            }
        }

        let trimmed = Latin1.trim(raw)
        if not trimmed.count
        {
            index += 1
            continue
        }

        let definition = parseReferenceDefinition(raw)
        if definition.found
        {
            if definition.footnote
            {
                var footnote = Format.toString("<p3>%.</p> ", richText(definition.name, true))
                footnote += renderInline(definition.value, references.toSlice())
                appendBlock(ref result, .Footnote, #move footnote)
            }

            index += 1
            continue
        }

        if Utf8.compare(trimmed, "[TOC]", .Latin1NoCase) == 0
        {
            var contents: String
            for line in lines
            {
                let entry = parseHeading(line)
                if not entry.level
                {
                    continue
                }

                for _ in entry.level - 1
                {
                    contents += "  "
                }

                contents += renderInline(entry.text, references.toSlice())
                contents += "\n"
            }

            appendBlock(ref result, .TableOfContents, #move contents)
            index += 1
            continue
        }

        let fence = parseFence(raw)
        if fence.found
        {
            var code: String
            if fence.info.count
            {
                code += Format.toString("<p3>%</p>\n", richText(String.from(fence.info).toUpper().toString()))
            }

            index += 1
            while index < lines.count
            {
                // A closing fence carries no info and is at least as long as its opener, so a
                // longer fence can display a shorter one as content.
                let close = parseFence(lines[index])
                if close.found and
                   close.marker == fence.marker and
                   close.length >= fence.length and
                   not close.info.count
                {
                    index += 1
                    break
                }

                code  += richText(lines[index])
                code  += "\n"
                index += 1
            }

            if not code.isEmpty()
            {
                result.add(Block{kind: .Code, text: #move code, fenceInfo: fence.info})
            }

            continue
        }

        let mathDelimiter = displayMathDelimiter(trimmed)
        if mathDelimiter.count
        {
            var math: String
            var tail: string = ""
            var line         = Latin1.trim(trimmed[mathDelimiter.count to])
            var closed       = false
            while index < lines.count
            {
                let end = displayMathEnd(line, mathDelimiter)
                if math.count
                {
                    math += "\n"
                }

                math  += Latin1.trim(line[until Math.min(end, line.count)])
                index += 1
                if end != Swag.U64.Max
                {
                    closed = true
                    tail   = Latin1.trim(line[end + mathDelimiter.count to])
                    break
                }

                if index < lines.count
                {
                    if endsUnclosedMath(lines[index])
                    {
                        break
                    }

                    line = Latin1.trim(lines[index])
                }
            }

            if closed
            {
                appendBlock(ref result, .Math, #move math)
                if tail.count
                {
                    let offset = cast(u64, tail.buffer - source.buffer)
                    result.add(Block{kind: .Paragraph, text: renderInline(tail, references.toSlice()), sourceOffset: offset})
                }
            }
            else
            {
                let offset = cast(u64, raw.buffer - source.buffer)
                let end    = index < lines.count ? cast(u64, lines[index].buffer - source.buffer) : source.count
                appendBlock(ref result, .Code, richText(source[offset until end]))
            }

            continue
        }

        if isHtmlBlockStart(raw)
        {
            var html:   String
            var hasHtmlContent   = false
            var htmlSourceOffset = cast(u64, (raw.buffer - source.buffer))
            var document         = HtmlDocument.create()
            var parser: HtmlParser
            parser.start(ref document, .Fragment)
            while index < lines.count
            {
                let line = Latin1.trim(lines[index])

                // Typora-style containers may put blank-separated Markdown between HTML rows.
                // Keep those blocks in the native renderer; feeding them to HTML would print
                // their emphasis markers literally and bypass the document typography.
                var markdownContainer = parser.stack.count > 1 and not parser.hasPendingSource()
                for node in parser.stack where node.element != 0
                {
                    let tag = document.constNode(node.element).tag
                    if tag != .Div and tag != .Figure and tag != .Section
                    {
                        markdownContainer = false
                    }

                    // Styled or hidden containers must retain their HTML cascade and visibility.
                    for attribute in document.attributes(node.element) where document.text(attribute.name) != "align"
                    {
                        markdownContainer = false
                    }
                }

                if markdownContainer and
                   index > 0 and
                   not Latin1.trim(lines[index - 1]).count and
                   line.count and
                   line[0] != '<'
                {
                    var reopen: String
                    var close:  String
                    for node in parser.stack where node.element != 0
                    {
                        let element = document.constNode(node.element)
                        let end     = Utf8.indexOf(document.source(), '>'_rune, element.sourceOffset)
                        if end != Swag.U64.Max
                        {
                            reopen += document.source()[element.sourceOffset until end + 1]
                        }

                        close = Format.toString("</%>%", HtmlDocument.tagName(element.tag), close)
                    }

                    if hasHtmlContent
                    {
                        html += close
                        appendBlock(ref result, .Html, #move html)
                        result.backPtr().sourceOffset = htmlSourceOffset
                    }

                    var markdown: String
                    let markdownOffset = cast(u64, (lines[index].buffer - source.buffer))
                    while index < lines.count and
                          Latin1.trim(lines[index]).count and
                          not isHtmlBlockStart(lines[index])
                    {
                        markdown += lines[index]
                        markdown += "\n"
                        index    += 1
                    }

                    var nested = parseBlocks(markdown.toString(), headingsOnly, references.toSlice(), false)
                    for ref block in nested
                    {
                        block.sourceOffset += markdownOffset
                        result.add(#move deref block)
                    }

                    html = #move reopen
                    hasHtmlContent = false
                    if index < lines.count
                    {
                        htmlSourceOffset = cast(u64, (lines[index].buffer - source.buffer))
                    }

                    continue
                }

                // A paired container owns its blank lines; comments may span them too.
                if not (Latin1.trim(lines[index])).count and
                   parser.stack.count == 1 and
                   not parser.hasPendingSource()
                {
                    break
                }

                if not html.isEmpty()
                {
                    html += "\n"
                }

                html += lines[index]
                if line.count and not Utf8.startsWith(line, "</")
                {
                    hasHtmlContent = true
                }

                parser.feed(lines[index])
                parser.feed("\n")
                index += 1
                if not document.childCount(0) and not parser.hasPendingSource()
                {
                    break
                }
            }

            parser.finish()
            if hasHtmlContent and document.childCount(0)
            {
                appendBlock(ref result, .Html, #move html)
                result.backPtr().sourceOffset = htmlSourceOffset
            }

            continue
        }

        let heading = parseHeading(raw)
        if heading.level
        {
            appendBlock(ref result, visualHeadingKind(heading.level), renderInline(heading.text, references.toSlice()))
            index += 1
            continue
        }

        if index + 1 < lines.count
        {
            let setext = setextLevel(lines[index + 1])
            if setext
            {
                appendBlock(ref result, visualHeadingKind(setext), renderInline(trimmed, references.toSlice()))
                index += 2
                continue
            }

            if Utf8.contains(raw, '|'_rune) and isTableSeparator(lines[index + 1])
            {
                var table = String.from(raw)
                table += "\n"
                table += lines[index + 1]
                index += 2
                while index < lines.count and
                      Utf8.contains(lines[index], '|'_rune) and
                      (Latin1.trim(lines[index])).count
                {
                    table += "\n"
                    table += lines[index]
                    index += 1
                }

                appendBlock(ref result, .Table, #move table)
                continue
            }
        }

        if isRule(raw)
        {
            result.add(Block{.Rule, ""})
            index += 1
            continue
        }

        let item = parseListItem(raw)
        if item.found
        {
            var list:     String
            var counters: Array!{OrderedCounter}
            while index < lines.count
            {
                let current = parseListItem(lines[index])
                if not current.found
                {
                    break
                }

                var content  = String.from(current.content)
                var previous = lines[index]
                index += 1
                while index < lines.count
                {
                    let continuation = parseListItem(lines[index])
                    let next         = Latin1.trim(lines[index])
                    if not next.count or
                       continuation.found or
                       continuation.indent < current.contentIndent or
                       parseFence(lines[index]).found
                    {
                        break
                    }

                    content  += hasHardBreak(previous) ? "\n" : " "
                    content  += next
                    previous = lines[index]
                    index    += 1
                }

                for _ in current.indent
                {
                    list += " "
                }

                // Markers remain semantic atoms so wrapping can hang beneath the item text and
                // geometric markers never depend on optional typeface glyphs.
                if Utf8.startsWith(content, "[ ] ")
                {
                    list += "<p1><lu>*</lu></p> "
                    content.remove(0, 4)
                }
                else if Utf8.startsWith(content, "[x] ") or Utf8.startsWith(content, "[X] ")
                {
                    list += "<p1><lc>*</lc></p> "
                    content.remove(0, 4)
                }
                else if current.ordered
                {
                    // Ordinals count from the first written marker and advance by position, so
                    // '1. 1. 1.' renders 1, 2, 3; a level popped by a shallower item restarts.
                    while counters.count and counters.back().indent > current.indent
                    {
                        counters.removeBack()
                    }

                    if counters.count and counters.back().indent == current.indent
                    {
                        counters.backPtr().value += 1
                    }
                    else
                    {
                        var parseErrorOutcome: Swag.Error
                        var parsed: #decltype(expect StrConv.parseU64(current.marker))
                        catch { parsed = try StrConv.parseU64(current.marker) } into parseErrorOutcome
                        let parseError = parseErrorOutcome.value()
                        counters.add(OrderedCounter{current.indent, parseError == null ? parsed.value : 1})
                    }

                    list += Format.toString("<p3><lm>%.</lm></p> ", counters.back().value)
                }
                else
                {
                    while counters.count and counters.back().indent >= current.indent
                    {
                        counters.removeBack()
                    }

                    list += "<p1><lb>*</lb></p> "
                }

                list += renderInline(content.toString(), references.toSlice())
                list += "\n"
            }

            appendBlock(ref result, .List, #move list)
            continue
        }

        if Utf8.startsWith(trimmed, ">")
        {
            var quote:        String
            var quoteKind = BlockKind.Quote
            var firstLine = true
            var hasQuoteLine: bool
            while index < lines.count and Utf8.startsWith(Latin1.trim(lines[index]), ">")
            {
                var content = Latin1.trim(Latin1.trim(lines[index])[1 to])
                if firstLine and Utf8.startsWith(content, "[!")
                {
                    let close = Utf8.indexOf(content, ']'_rune, 2)
                    if close != Swag.U64.Max
                    {
                        quoteKind = alertKind(content[2 until close])
                        if quoteKind != .Quote
                        {
                            content = Latin1.trim(content[close + 1 to])
                        }
                    }
                }

                if hasQuoteLine
                {
                    quote += "\n"
                }

                if content.count
                {
                    quote += renderInline(content, references.toSlice())
                }

                hasQuoteLine = true
                firstLine    = false
                index        += 1
            }

            appendBlock(ref result, quoteKind, #move quote)
            continue
        }

        var paragraph = String.from(trimmed)
        index += 1
        while index < lines.count
        {
            let next = Latin1.trim(lines[index])
            let nextDefinition = parseReferenceDefinition(lines[index])
            if isHtmlBlockStart(lines[index])
            {
                break
            }

            if not next.count or
               parseHeading(lines[index]).level or
               isRule(lines[index]) or
               parseListItem(lines[index]).found or
               Utf8.startsWith(next, ">") or
               Utf8.startsWith(next, "$$") or
               Utf8.startsWith(next, "\\[") or
               Utf8.compare(next, "[TOC]", .Latin1NoCase) == 0 or
               nextDefinition.found or
               parseFence(lines[index]).found
            {
                break
            }

            if index + 1 < lines.count and setextLevel(lines[index + 1])
            {
                break
            }

            paragraph += hasHardBreak(lines[index - 1]) ? "\n" : " "
            paragraph += next
            index     += 1
        }

        appendBlock(ref result, .Paragraph, renderInline(paragraph.toString(), references.toSlice()))
    }

    return result
}
