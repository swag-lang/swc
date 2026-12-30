#global internal

using Core

// The deepest element nesting the tree keeps. Styling, box building and painting all recurse
// per element depth, so an unbounded depth would let a few hundred kilobytes of nothing but
// `<div>` walk the native stack to overflow; past the bound, new elements are flattened into
// their deepest kept ancestor and the document stays readable.
const HtmlMaxElementDepth = 256_u64

// What ends a run of text: the markup that follows it, or the reference that makes it need
// decoding. Both are looked for in the same pass.
const HtmlTextStops: [2] u8 = ['<'_u8, '&'_u8]

// One element the parser has opened and not yet closed.
//
// The tag travels with the index because the stack is walked several times per source tag — for
// implied closes, for the content of a table, for a stray end tag — and reading it back from the node
// array costs a cache miss into a structure that is two orders of magnitude larger than the
// stack itself.
struct HtmlOpenElement
{
    element: u32
    tag:     HtmlTag
    foreign: bool     // Whether it belongs to a drawing or a formula.
}

// One attribute read from a start tag, as runs of the buffer being parsed.
//
// A tag is read in one pass, but the element it opens only exists once the `>` that ends it is in
// the buffer: what the pass finds waits here rather than in the document.
struct HtmlPendingAttribute
{
    name:         HtmlRange
    value:        HtmlRange
    hasValue:     bool
    hasUpper:     bool
    hasReference: bool
}

// Where a start tag ends, and what its name is.
struct HtmlTagScan
{
    nameStart:   u32
    nameEnd:     u32
    selfClosing: bool
    hasUpper:    bool
    end = Swag.U64.Max
}

// What a source is parsed as.
//
// A document carries the `html`, `head` and `body` elements even when it writes none of them, and
// a page's `body { ... }` rules only mean anything because of that. A fragment is content parsed
// for a place that already exists — the raw HTML block of a Markdown document, for one — where
// those elements would add a page's margins inside somebody else's box.
enum HtmlParserMode
{
    Document
    Fragment
}

// Feeds source bytes into an [[HtmlDocument]], one chunk at a time.
//
// The parser is resumable: `feed` consumes every complete token it can see and keeps the
// unfinished tail, so a document read from disk in fixed-size chunks produces exactly the tree
// the whole file would. `finish` flushes that tail, closing whatever the source left open.
struct HtmlParser
{
    #[Swag.View]
    late document: *HtmlDocument

    stack:   Array!{HtmlOpenElement}
    pending: Array!{HtmlPendingAttribute}
    formats: Array!{HtmlActiveFormat}     // The formatting that applies, open or not, outermost first.

    // Where the tokenizer stands inside the source the document keeps. Text is addressed there
    // rather than copied out of it, so a run of a page's content costs two numbers.
    parseIndex:   u64
    baseOffset:   u64
    rawTag:       HtmlTag
    mode:         HtmlParserMode
    insertion:    HtmlInsertion
    reopened:     u32
    inRawText:    bool
    dropNewline:  bool
    done:         bool
    depthCapped:  bool
    merges:       u32
    fosteredText: bool     // Whether the text that a chunk may have cut goes in front of a table.
    fostering:    bool     // Whether content that a table does not accept goes in front of it.

    // The elements the parsing model implies, whether the source wrote them or not.
    htmlElement = HtmlNoNode
    headElement = HtmlNoNode
    bodyElement = HtmlNoNode
    formElement = HtmlNoNode
}

impl HtmlParser
{
    // Binds a parser to the document it fills, which must outlive it.
    mtd start(document: *HtmlDocument, mode = HtmlParserMode.Document)
        where .document keeps document
        where ends .stack
    {
        if document.nodes.isEmpty()
        {
            // The document node is the parent of everything else.
            document.clear()
        }

        .document = document
        .stack.clear()
        .stack.add({0, HtmlTag.Unknown, false})
        .formats.clear()
        .parseIndex   = 0
        .mode         = mode
        .baseOffset   = 0
        .inRawText    = false
        .dropNewline  = false
        .done         = false
        .depthCapped  = false
        .htmlElement  = HtmlNoNode
        .headElement  = HtmlNoNode
        .bodyElement  = HtmlNoNode
        .formElement  = HtmlNoNode
        .insertion    = mode == .Document ? .BeforeHead : .InBody
        .reopened     = 0
        .fostering    = false
        .merges       = 0
        .fosteredText = false
    }

    // Returns how many bytes to skip when the HTML rules discard the newline that immediately
    // follows a `<pre>` or `<textarea>` start tag. The pending drop is consumed whatever the
    // first content turns out to be, because the rule only ever applies to the very next token.
    mtd eatDroppedNewline(text: string)->u64
    {
        if not .dropNewline
        {
            return 0
        }

        .dropNewline = false
        if text[0] == '\r'
        {
            return text.count > 1 and text[1] == '\n' ? 2 : 1
        }

        return text[0] == '\n' ? 1 : 0
    }

    // Emits the content of an element that carries no markup.
    mtd emitRawText(text: string, offset: u64)
        where ends any HtmlDocument.nodes
    {
        if not text.count
        {
            return
        }

        let eat     = .eatDroppedNewline(text)
        let content = text[eat to]
        if not content.count
        {
            return
        }

        if .rawTag == .PlainText
        {
            .reopenFormats()
        }

        // A title and a text area hold no markup, but the references in them are those of any text.
        let hasReference = (.rawTag == .Title or .rawTag == .TextArea) and Utf8.indexOf(content, '&'_rune) != Swag.U64.Max
        .document.appendText(.current(), .internText(content, hasReference), offset + eat)
    }

    // Reads a tag from just after its `<` (and its `/` for an end tag) to the `>` that ends it.
    //
    // One pass answers everything the tree builder needs: where the name is, whether the source
    // wrote it in mixed case, whether the tag closes itself, and every attribute — kept as runs of
    // the buffer, because the element they belong to does not exist yet. A quoted value is skipped
    // whole by the vectorized search for its closing quote rather than a byte at a time.
    //
    // `end` stays `Swag.U64.Max` when the buffer cuts the tag, and the caller waits for more.
    mtd scanTag(source: string, start: u64)->HtmlTagScan
        where ends .pending
    {
        var result: #returntype
        .pending.clear()

        let count = source.count
        var index = start

        result.nameStart = cast(u32, index)
        while index < count
        {
            let character = source[index]
            if isHtmlSpace(character) or character == '/' or character == '>'
            {
                break
            }

            if Latin1.isUpper(character)
            {
                result.hasUpper = true
            }

            index += 1
        }

        result.nameEnd = cast(u32, index)

        while index < count
        {
            let character = source[index]
            if character == '>'
            {
                result.end = index
                return result
            }

            if character == '/'
            {
                // A `/` closes the tag only where the standard says it does: right before the `>`.
                index += 1
                if index < count and source[index] == '>'
                {
                    result.selfClosing = true
                    result.end         = index
                }

                continue
            }

            if isHtmlSpace(character)
            {
                index += 1
                continue
            }

            var attribute: HtmlPendingAttribute
            let nameStart = index
            if source[index] == '='
            {
                // Without a name before it, the sign starts one.
                index += 1
            }

            while index < count
            {
                let letter = source[index]
                if isHtmlSpace(letter) or letter == '=' or letter == '/' or letter == '>'
                {
                    break
                }

                if Latin1.isUpper(letter)
                {
                    attribute.hasUpper = true
                }

                index += 1
            }

            attribute.name = HtmlRange{cast(u32, nameStart), cast(u32, (index - nameStart))}

            while index < count and isHtmlSpace(source[index])
            {
                index += 1
            }

            if index >= count
            {
                return result
            }

            if source[index] != '='
            {
                .addPending(source, attribute)
                continue
            }

            index += 1
            while index < count and isHtmlSpace(source[index])
            {
                index += 1
            }

            if index >= count
            {
                return result
            }

            let quote = source[index]
            if quote == '"' or quote == '\''
            {
                let valueStart    = index + 1
                var stops: [2] u8 = [quote, '&'_u8]
                var closing       = valueStart
                for
                {
                    let next = Utf8.indexOfAny(source, Swag.makeSlice(ref stops[0], 2), closing)
                    if next == Swag.U64.Max
                    {
                        return result
                    }

                    if source[next] == quote
                    {
                        closing = next
                        break
                    }

                    attribute.hasReference = true
                    closing = next + 1
                }

                attribute.value = HtmlRange{cast(u32, valueStart), cast(u32, (closing - valueStart))}
                index = closing + 1
            }
            else
            {
                let valueStart = index
                while index < count and not isHtmlSpace(source[index]) and source[index] != '>'
                {
                    if source[index] == '&'
                    {
                        attribute.hasReference = true
                    }

                    index += 1
                }

                attribute.value = HtmlRange{cast(u32, valueStart), cast(u32, (index - valueStart))}
            }

            attribute.hasValue = true
            .addPending(source, attribute)
        }

        return result
    }

    // Keeps an attribute of the tag being read, unless the tag already has one with that name.
    private mtd addPending(source: string, attribute: HtmlPendingAttribute)
        where ends .pending
    {
        const MaxCompared = 64_u64
        for other in .pending[until Math.min(.pending.count, MaxCompared)] where other.name.count == attribute.name.count
        {
            if Utf8.compare(source[other.name.start until other.name.start + other.name.count],
                            source[attribute.name.start until attribute.name.start + attribute.name.count],
                            .Latin1NoCase) == 0
            {
                return
            }
        }

        .pending.add(attribute)
    }

    // Hands an element the attributes the tag scan found.
    mtd flushAttributes(element: u32, source: string)
        where ends any HtmlDocument.attributePool
        where ends any HtmlDocument.classPool
    {
        for attribute in .pending
        {
            let raw  = source[attribute.name.start until attribute.name.start + attribute.name.count]
            let name = attribute.hasUpper ? .document.internLower(raw) : HtmlDocument.sourceRange(.sourceStart(raw), attribute.name.count)
            var value: HtmlRange
            if attribute.hasValue
            {
                let text = source[attribute.value.start until attribute.value.start + attribute.value.count]
                value = .internText(text, attribute.hasReference, true)
            }

            .document.addAttribute(element, name, value)
        }
    }

    // Consumes `<`-introduced markup at `index`, returning the position just after it.
    //
    // Returns `Swag.U64.Max` when the token is cut by the end of the buffer and the caller must
    // wait for more source.
    mtd readMarkup(source: string, index: u64)->u64
        where ends .pending
    {
        // Whatever this markup turns out to be, it is the token that follows the previous one,
        // so a pending newline drop expires here.
        .dropNewline  = false
        .fosteredText = false

        let remaining = source[index to]
        if Utf8.startsWith(remaining, "<!--")
        {
            return HtmlParser.commentEnd(source, index + 4)
        }

        // The characters of a drawing or a formula can stand in a section of their own.
        if .inForeign() and Utf8.startsWith(remaining, "<![CDATA[")
        {
            let end = Utf8.indexOf(source, "]]>", index + 9)
            if end != Swag.U64.Max
            {
                .emitText(source[index + 9 until end], false, index + 9)
                return end + 3
            }

            return end
        }

        // A conditional-comment style declaration and a doctype both end at the first `>`.
        if Utf8.startsWith(remaining, "<!") or Utf8.startsWith(remaining, "<?")
        {
            let end = Utf8.indexOf(source, '>'_rune, index + 2)
            if end == Swag.U64.Max
            {
                return Swag.U64.Max
            }

            if Utf8.startsWith(remaining, "<!doctype", .Latin1NoCase)
            {
                .document.readDoctype(source[index until end])
            }

            return end + 1
        }

        // Without a name after it, the bracket is a character of the text.
        let first = remaining.count > 1 ? remaining[1] : 0
        if first and first != '/' and not Latin1.isLetter(first)
        {
            .emitText(source[index until index + 1], false, index)
            return index + 1
        }

        // An end tag without a name is a comment.
        if first == '/' and remaining.count > 2 and not Latin1.isLetter(remaining[2])
        {
            let end = Utf8.indexOf(source, '>'_rune, index + 2)
            return end == Swag.U64.Max ? end : end + 1
        }

        var nameStart = index + 1
        let closing   = nameStart < source.count and source[nameStart] == '/'
        if closing
        {
            nameStart += 1
        }

        let scan = .scanTag(source, nameStart)
        if scan.end == Swag.U64.Max
        {
            return Swag.U64.Max
        }

        if scan.nameEnd == scan.nameStart
        {
            return scan.end + 1
        }

        let raw  = source[scan.nameStart until scan.nameEnd]
        var folded: String
        var name = raw
        if scan.hasUpper
        {
            folded = String.toLower(raw)
            name   = folded.toString()
        }

        let tag = HtmlDocument.tagFromName(name)
        if closing
        {
            .closeTag(tag, name, index, scan.end + 1)
        }
        else
        {
            let start = HtmlStartTag{name, source, scan, tag, not scan.hasUpper, index}
            .openTag(ref start)
        }

        return scan.end + 1
    }

    // Returns the position after the comment whose text starts at `start`, or `Swag.U64.Max` when its end is not read yet.
    private func commentEnd(source: string, start: u64)->u64
    {
        if start < source.count and source[start] == '>'
        {
            return start + 1
        }

        if start + 1 < source.count and source[start] == '-' and source[start + 1] == '>'
        {
            return start + 2
        }

        var index = start
        for
        {
            index = Utf8.indexOf(source, "--", index)
            if index == Swag.U64.Max
            {
                return index
            }

            let after = index + 2
            if after < source.count and source[after] == '>'
            {
                return after + 1
            }

            if after + 1 < source.count and source[after] == '!' and source[after + 1] == '>'
            {
                return after + 2
            }

            index += 1
        }
    }

    // Consumes the body of a raw-text element, which ends only at its own end tag.
    mtd readRawText(source: string, index: u64)->u64
        where ends any HtmlDocument.nodes
    {
        if .rawTag == .PlainText
        {
            return Swag.U64.Max
        }

        let closing = Format.toString("</%", HtmlDocument.tagName(.rawTag))
        var search  = index
        var end: u64
        for
        {
            end = Utf8.indexOf(source, closing.toString(), search, .Latin1NoCase)
            if end == Swag.U64.Max
            {
                return Swag.U64.Max
            }

            let delimiter = end + closing.length
            if delimiter >= source.count
            {
                return Swag.U64.Max
            }

            let next = source[delimiter]
            if next == '>' or next == '/' or isHtmlSpace(next)
            {
                break
            }

            search = delimiter
        }

        let close = Utf8.indexOf(source, '>'_rune, end)
        if close == Swag.U64.Max
        {
            return Swag.U64.Max
        }

        .emitRawText(source[index until end], index)
        .inRawText   = false
        .dropNewline = false
        .stack.removeBack()
        return close + 1
    }

    // Returns the position from which the buffer must be kept for the next chunk.
    //
    // Text is safe to emit up to the last byte that cannot start a cut token: an unterminated
    // `<` or a character reference whose `;` may still be coming.
    func safeTextEnd(text: string)->u64
    {
        const MaxEntityLength = 32_u64

        var scan = text.count
        let stop = text.count > MaxEntityLength ? text.count - MaxEntityLength : 0
        while scan > stop
        {
            scan -= 1
            if text[scan] == '&'
            {
                return scan
            }

            if text[scan] == ';'
            {
                break
            }
        }

        return text.count
    }

    // Reports whether text has to wait for what follows it, which decides whether the white space between the parts of
    // a table goes in front of it.
    private mtd const canWait(text: string)->bool
    {
        switch .stack.back().tag
        {
        case .Table, .TBody, .THead, .TFoot, .Tr: return not .fosteredText and HtmlParser.isBlank(text)
        default: return false
        }
    }

    // Returns where a slice of the source starts inside it.
    //
    // Every run the parser hands the document is a stretch of the very bytes the document keeps,
    // so its offset is the difference between the two pointers.
    mtd const sourceStart(text: string)->u64 => cast(u64, (text.buffer - .document.source().buffer))

    // Returns the run `text` occupies, decoding it only when it carries a character reference.
    //
    // This is where a page's text stops being copied: the scan that looked for the `<` ending the
    // run also looked for the `&` that would make it need rewriting, so an entity-free run — which
    // is nearly all of them — becomes two numbers and no bytes at all.
    mtd internText(text: string, hasReference: bool, inAttribute = false)->HtmlRange
    {
        if not hasReference
        {
            return HtmlDocument.sourceRange(.sourceStart(text), text.count)
        }

        return .document.internDecoded(text, inAttribute)
    }

    // Reports whether the parser is holding source it could not finish reading.
    mtd const hasPendingSource()->bool => .parseIndex < .document.source().count

    // Parses everything `chunk` completes, keeping the rest for the next call.
    mtd feed(chunk: string)
        where ends .pending
        where ends .stack
        where ends any HtmlDocument.nodes
    {
        discard .document.appendSource(chunk)
        .parseSource(false)
    }

    // Parses what remains and closes every element the source left open.
    mtd finish()
        where ends .pending
        where ends .stack
        where ends any HtmlDocument.nodes
    {
        .parseSource(true)
        if .inRawText
        {
            .inRawText = false
            .stack.removeBack()
        }

        if .mode == .Document
        {
            .enterBody(.document.source().count)
        }

        while .stack.count > 1
        {
            .stack.removeBack()
        }

        .done = true
    }

    private mtd parseSource(final: bool)
    {
        let source = .document.source()
        var index  = .parseIndex

        while index < source.count
        {
            if .inRawText
            {
                let next = .readRawText(source, index)
                if next == Swag.U64.Max
                {
                    if not final
                    {
                        break
                    }

                    .emitRawText(source[index to], index)
                    .inRawText = false
                    .stack.removeBack()
                    index = source.count
                    break
                }

                index       = next
                .parseIndex = index
                continue
            }

            if source[index] == '<'
            {
                let next = .readMarkup(source, index)
                if next == Swag.U64.Max
                {
                    if not final
                    {
                        break
                    }

                    let rest = source[index to]
                    if rest == "<" or rest == "</"
                    {
                        .emitText(rest, false, index)
                    }

                    index = source.count
                    break
                }

                index       = next
                .parseIndex = index
                continue
            }

            // The run ends at the next `<`, and the same pass reports the `&` that would make it
            // need decoding: a run of a page's text is then read once, not twice.
            var end = index
            var hasReference = false
            for
            {
                let next = Utf8.indexOfAny(source, Swag.makeSlice(ref HtmlTextStops[0], 2), end)
                if next == Swag.U64.Max
                {
                    end = source.count
                    break
                }

                if source[next] == '<'
                {
                    end = next
                    break
                }

                hasReference = true
                end = next + 1
            }

            var text = source[index until end]
            if not final and end == source.count
            {
                var safe = HtmlParser.safeTextEnd(text)
                if .canWait(text[0 until safe])
                {
                    safe = 0
                }

                text = text[0 until safe]
                .emitText(text, hasReference, index)
                index       += safe
                .parseIndex = index
                break
            }

            .emitText(text, hasReference, index)
            index       = end
            .parseIndex = index
        }

        if final
        {
            .parseIndex = source.count
        }
    }
}
