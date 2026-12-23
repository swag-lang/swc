#global internal
#global namespace Doc

using Core

// Collects the rows of the index that a page carries for its own search box.
//
// A page indexes what it shows and nothing else, so it stays one file that asks nothing of a server.
struct SearchIndex
{
    rows:  String     // Rows in the syntax of a script, each one being `kind|name|anchor|summary`
    count: u64
}

impl SearchIndex
{
    // Smallest index that is worth a search box.
    const MinCount = 8_u64

    // Longest summary, in characters.
    const MaxDetail = 110_u64

    // Adds the declaration of complete name `name`. `kind` is the letter that the script knows it by.
    mtd addSymbol(kind, name: string, summary: string = "", isNamespace: bool = false)
    {
        .open(kind, name)
        .rows.append(isNamespace ? "namespace_" : "")
        appendAnchor(ref .rows, name)
        .rows.append("|")
        if summary.count
        {
            appendQuoted(ref .rows, summarize(summary))
        }

        .rows.append("\",\n")
    }

    // Adds a heading of the page.
    mtd addHeading(title, anchor: string)
    {
        .open("h", title)
        appendQuoted(ref .rows, anchor)
        .rows.append("|\",\n")
    }

    private mtd open(kind, name: string)
    {
        .rows.append("\"")
        .rows.append(kind)
        .rows.append("|")
        appendQuoted(ref .rows, name)
        .rows.append("|")
        .count += 1
    }

    // Adds every heading of `html` that has an anchor.
    //
    // It reads the written page: the anchors are then those of the page, for the headings that a text writes in
    // HTML too.
    mtd addHeadings(html: string)
    {
        const Attribute = " id=\""

        var at = find(html, "<h")
        while at != Swag.U64.Max
        {
            at += 2
            if at + 1 >= html.count or
               html[at] < '1' or
               html[at] > '6' or
               not hasAt(html, at + 1, Attribute)
            {
                at = find(html, "<h", at)
                continue
            }

            let closing    = String.join("</h", cut(html, at, at + 1), ">")
            let first      = at + 1 + Attribute.count
            let anchorStop = find(html, "\"", first)
            let textStart  = anchorStop == Swag.U64.Max ? anchorStop : find(html, ">", anchorStop)
            let textStop   = textStart == Swag.U64.Max ? textStart : find(html, closing, textStart)
            if textStop == Swag.U64.Max
            {
                break
            }

            let title = plainText(cut(html, textStart + 1, textStop))
            let shown = trim(title)
            if shown.count and anchorStop > first
            {
                .addHeading(shown, cut(html, first, anchorStop))
            }

            at = find(html, "<h", textStop)
        }
    }

    // Appends the script of the search box, unless the page is too small for one.
    mtd const appendScript(html: *String, settings: *const Swag.Build.GenDoc)
    {
        if not settings.hasSearch or .count < MinCount
        {
            return
        }

        html.append("<script>\n")
        appendResource(html, #include("search.js"))
        html.append("([\n")
        html.append(.rows)
        html.append("]);\n</script>\n")
    }
}

// Appends the content of a string of a script. The HTML reader looks for the end of the script in it.
private func appendQuoted(rows: *String, text: string)
{
    for c in text
    {
        switch c
        {
        case '"':  rows.append("\\\"")
        case '\\': rows.append("\\\\")
        case '\n', '\r', '\t': rows.append(" ")
        case '<':  rows.append("\\u003C")
        default:   rows.append(c)
        }
    }
}

// Returns the text of a heading, without its tags.
private func plainText(html: string)->String
{
    var result: #returntype
    var isTag = false
    for c in html
    {
        if c == '<'
        {
            isTag = true
        }
        else if not isTag
        {
            result.append(c)
        }
        else if c == '>'
        {
            isTag = false
        }
    }

    const Entities = ["&amp;", "&lt;", "&gt;", "&quot;", "&#39;"]
    const Bytes    = ["&", "<", ">", "\"", "'"]
    for entity, i in Entities
    {
        result = replaceOutsideQuotes(result, entity, Bytes[i])
    }

    return result
}

// Replaces a text where neither an apostrophe nor a double quote is open.
//
// The C++ compiler decodes the headings this way, so `Don't use <` keeps its entity in the index.
private func replaceOutsideQuotes(text, what, by: string)->String
{
    var result: #returntype
    var quote = 0_u8
    var at    = 0_u64
    while at < text.count
    {
        let c = text[at]
        if (c == '\'' or c == '"') and (quote == 0 or quote == c)
        {
            quote = quote == 0 ? c : 0
        }
        else if quote == 0 and hasAt(text, at, what)
        {
            result.append(by)
            at += what.count
            continue
        }

        result.append(c)
        at += 1
    }

    return result
}

// Returns the plain text of a line of Markdown, cut to the width of a row.
func summarize(markdown: string)->String
{
    var result: String
    var at = 0_u64
    while at < markdown.count and (markdown[at] == '#' or markdown[at] == '>' or markdown[at] == '-' or markdown[at] == ' ')
    {
        at += 1
    }

    var wasSpace = false
    while at < markdown.count
    {
        let c      = markdown[at]
        let length = Math.max(sequenceLength(markdown, at), 1)
        if c == '*'
        {
            at += 1
            continue
        }

        if c == '`' or c == '['
        {
            let next = appendDelimited(ref result, markdown, at)
            if next != at
            {
                at       = next
                wasSpace = false
                continue
            }
        }

        let isBlank = c == ' ' or c == '\t' or c == '\r' or c == '\n'
        if not isBlank or not wasSpace
        {
            result.append(isBlank ? " " : cut(markdown, at, at + length))
        }

        wasSpace = isBlank
        at       += length
    }

    return shorten(trim(result))
}

// Appends the text of the code or of the link at `at`, and returns what follows it, or `at` when nothing closes it.
private func appendDelimited(result: *String, markdown: string, at: u64)->u64
{
    // Code can hold what looks like Markdown, and stays as it is.
    if markdown[at] == '`'
    {
        let stop = find(markdown, "`", at + 1)
        if stop == Swag.U64.Max
        {
            return at
        }

        result.append(cut(markdown, at + 1, stop))
        return stop + 1
    }

    let isReference = hasAt(markdown, at, "[[")
    let markSize    = isReference ? 2_u64 : 1
    let stop        = find(markdown, isReference ? "]]" : "]", at)
    if stop == Swag.U64.Max
    {
        return at
    }

    result.append(cut(markdown, at + markSize, stop))
    let next = stop + markSize
    if not hasAt(markdown, next, "(")
    {
        return next
    }

    let target = find(markdown, ")", next)
    return target == Swag.U64.Max ? markdown.count : target + 1
}

private func shorten(text: string)->String
{
    var count = 0_u64
    var at    = 0_u64
    while at < text.count
    {
        if count == SearchIndex.MaxDetail
        {
            return String.join(cut(text, 0, at), "...")
        }

        at    += Math.max(sequenceLength(text, at), 1)
        count += 1
    }

    return text
}
