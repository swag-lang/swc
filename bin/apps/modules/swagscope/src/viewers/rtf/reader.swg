#global internal
#global namespace Viewers.Rtf

using Core

private const MaxOutputBytes = 32 * 1024 * 1024
private const MaxNotes       = 4096

// What a group writes into. Notes, running texts and boxes are read apart from the text that holds them.
private enum FlowKind
{
    Body
    Running     // A header or a footer.
    Note
    Comment
    Box         // The text of a drawn shape.
    Label       // The number that the writer saved beside a list paragraph.
    Capture     // Plain text for the reader itself, such as a field instruction.
}

// One text being read: its finished blocks, its open paragraph and the tables that enclose it.
private struct Flow
{
    kind:      FlowKind
    depth:     u64             // The group whose end closes the flow.
    target:    string = ""     // The control word that opened it.
    index:     u64             // The note, comment or running text it fills.
    html:      String
    paragraph: String
    label:     String
    shown:     CharFormat
    opening:   CharFormat     // The formatting of the first character of the paragraph.
    opened:    bool
    span:      bool
    linked:    bool
    levels:    Array!{TableLevel}
    box:       String     // The style of the block that is open around like-boxed paragraphs.
}

// Formatting and destination visibility, which RTF groups save and restore.
private struct State
{
    char:            CharFormat
    para:            ParagraphFormat
    skip:            bool
    ignorable:       bool
    shapePicture:    bool
    nestedRow:       bool     // Inside `\nesttableprops`, whose row belongs to the deeper table.
    unicodeFallback: u32 = 1
}

private struct Note
{
    html:    String
    number:  s32     // Zero when the document wrote a mark of its own.
    endnote: bool
}

private struct Comment
{
    html:   String
    author: String
}

private struct Field
{
    depth:       u64
    instruction: String
    result:      bool
}

private struct Shape
{
    depth: u64
    kind:  s32
    left:  s32
    right: s32
    fill:  s64 = -1     // Blue, green and red bytes, or -1 for no fill.
    line:  s64 = 0
    name:  String
    shown: bool
}

private enum EdgeTarget
{
    None
    Paragraph
    Cell
    Row
}

struct Reader
{
    bytes:               Array!{u8}
    offset:              u64
    groups:              Array!{State}
    state:               State
    flow:                Flow
    flows:               Array!{Flow}
    fonts:               Array!{Font}
    fontPages:           HashTable!{u32, u32}
    decoder:             Decoder
    ansiCodePage:        u32 = 1252
    colors:              Array!{String}
    styles:              StyleSheet
    lists:               ListCatalog
    defaultFont:         u32 = Swag.U32.Max
    defaultTab:          s32 = 720
    document:            Document
    sawHeader:           bool
    produced:            u64
    highSurrogate:       u32
    imageBytes:          u64
    skipFallbackPicture: bool

    // Tables.
    rows:       [2] RowFormat     // The row being defined, then the one of a nested table.
    rowOpen:    bool     // A `\trowd` waits for its `\row`.
    edgeTarget: EdgeTarget
    edgeSides:  [4] bool
    edgeSlot:   u64
    pendingTab: TabStop

    // Pages.
    paged:        bool
    pageDefaults: Section
    section:      Section
    pageSection:  Section
    pages:        Array!{Page}
    pageOpen:     bool
    sectionStart: bool = true
    sectionBreak: bool
    sawSection:   bool
    runningTexts: Array!{String}

    // Notes, comments, links and shapes.
    notes:         Array!{Note}
    pageNotes:     Array!{u64}
    noteCount:     s32
    endnoteCount:  s32
    noteFormat:    u32
    endnoteFormat: u32
    noteMarked:    bool
    comments:      Array!{Comment}
    commentAuthor: String
    commentRanges: Array!{String}
    fields:        Array!{Field}
    links:         Array!{String}
    shapes:        Array!{Shape}
    bookmarks:     u64
}

// The fragment a bookmark becomes, whatever characters its name holds.
private func bookmarkFragment(name: string)->String
{
    var result: String = "rtf-bookmark-"
    for byte in name[0 until Math.min(name.count, 80)]
    {
        if Latin1.isLetterOrDigit(byte) and byte < 128
        {
            result.append(byte)
        }
        else
        {
            result += Format.toString("_%{X02}", byte)
        }
    }

    return result
}

// Splits a field instruction into its words, where quotes keep spaces together and a backslash protects one character.
private func instructionWords(instruction: string)->Array!{String}
{
    var result: #returntype
    var at = 0_u64
    while at < instruction.count and result.count < 32
    {
        if Latin1.isSpace(instruction[at])
        {
            at += 1
            continue
        }

        let quoted = instruction[at] == '"'_u8
        var word: String
        at += quoted ? 1 : 0
        while at < instruction.count and (quoted ? instruction[at] != '"'_u8 : not Latin1.isSpace(instruction[at]))
        {
            if instruction[at] == '\\'_u8 and at + 1 < instruction.count and quoted
            {
                at += 1
            }

            word.append(instruction[at])
            at += 1
        }

        at += quoted ? 1 : 0
        result.add(word)
    }

    return result
}

impl Reader
{
    mtd read()->Document fail
    {
        if .bytes.count < 6 or .bytes[0] != '{' or .bytes[1] != '\\'
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        while .offset < .bytes.count
        {
            let value = .bytes[.offset]
            if .groups.isEmpty() and .offset != 0
            {
                // Some producers terminate the complete RTF file with a NUL.
                if value == 0 and .offset + 1 == .bytes.count
                {
                    break
                }

                if value != ' ' and value != '\r' and value != '\n'
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                .offset += 1
                continue
            }

            switch value
            {
            case '{':
                if .groups.count >= 128
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }

                .flushLead()
                .groups.add(.state)
                .offset += 1

            case '}':
                if .groups.isEmpty()
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                .flushLead()
                .closeGroup()
                .offset += 1

            case '\\':
                try .control()

            case '\r', '\n':
                .offset += 1

            default:
                let start = .offset
                let page  = .codePage()
                while .offset < .bytes.count and not Scanner.isSyntax(.bytes[.offset])
                {
                    // The second byte of a double-byte character can look like RTF syntax, unless it opens an escape.
                    let next    = .offset + 1 < .bytes.count ? .bytes[.offset + 1] : 0_u8
                    let escaped = next == '\\'_u8 and
                                  .offset + 2 < .bytes.count and
                                  .bytes[.offset + 2] == '\''_u8
                    .offset += next >= 0x40 and not escaped and Decoder.isLead(.bytes[.offset], page) ? 2 : 1
                }

                if .isVisible() and not .state.ignorable
                {
                    .appendCodePageText(.bytes.toSlice()[start until .offset])
                }
            }

            if .produced > MaxOutputBytes
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }

        if not .sawHeader or not .groups.isEmpty() or not .document.paragraphs
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return try .assemble()
    }
}

// Groups, destinations and controls.
private impl Reader
{
    mtd const isVisible()->bool => not .state.skip and not .state.char.hidden

    mtd closeGroup()
    {
        let depth = .groups.count
        if depth == 1
        {
            .finishBody()
        }

        while .flows.count and .flow.depth == depth
        {
            .closeFlow()
        }

        if .fields.count and .fields.backPtr().depth == depth
        {
            .finishField()
        }

        if .shapes.count and .shapes.backPtr().depth == depth
        {
            if not .shapes.backPtr().shown and .shapes.backPtr().kind != 0
            {
                .document.omittedObjects += 1
            }

            .shapes.resize(.shapes.count - 1)
        }

        .state = .groups[depth - 1]
        .groups.resize(depth - 1)
    }

    // Reads the rest of the current group into a text of its own.
    mtd openFlow(kind: FlowKind, target: string, index = 0_u64)
    {
        .flows.add(#move .flow)
        .flow = Flow{kind, depth: .groups.count, target: target, index: index}
        if kind != .Capture
        {
            let page = .state.unicodeFallback
            .state = {unicodeFallback: page}
            .state.char.font = .defaultFont
        }
    }

    mtd closeFlow()
    {
        if .flow.kind != .Capture and .flow.kind != .Label
        {
            .finishParagraph(force: false)
            .closeTables(0)
            .closeBox()
        }

        .closeStyle()
        var closed = #move .flow
        .flow = .flows.popBack()
        switch #complete closed.kind
        {
        case .Body:
            break

        case .Running:
            .runningTexts[closed.index] = #move closed.html

        case .Note:
            .notes[closed.index].html = #move closed.html

        case .Comment:
            .comments[closed.index].html = #move closed.html

        case .Box:
            if .shapes.count and not closed.html.isEmpty()
            {
                .shapes.backPtr().shown = true
                .appendTextBox(closed.html, .shapes.backPtr())
            }

        case .Label:
            .flow.label = #move closed.paragraph

        case .Capture:
            .finishCapture(closed.target, Latin1.trim(closed.paragraph.toString()))
        }
    }

    mtd finishCapture(target, text: string)
    {
        switch target
        {
        case "fldinst" where .fields.count:
            .fields.backPtr().instruction = text

        case "bkmkstart" where .bookmarks < 65536:
            .bookmarks += 1
            .appendAnchor(bookmarkFragment(text))

        case "atnauthor":
            .commentAuthor = text

        case "atrfstart" where .commentRanges.count < MaxNotes:
            .commentRanges.add(text)

        case "atrfend":
            for range, index in .commentRanges where deref range == text
            {
                .commentRanges.removeAt(index)
                break
            }

        case "sn" where .shapes.count:
            .shapes.backPtr().name = text

        case "sv" where .shapes.count:
            let shape = .shapes.backPtr()
            let value = catch StrConv.toS64(text) orelse 0
            switch shape.name.toString()
            {
            case "shapeType":                shape.kind = cast(s32, Math.clamp(value, 0, 65535))
            case "fillColor":                shape.fill = shape.fill == -2 ? -2 : value & 0xFFFFFF
            case "lineColor":                shape.line = shape.line == -1 ? -1 : value & 0xFFFFFF
            case "fFilled" where value == 0: shape.fill = -2
            case "fLine" where value == 0:   shape.line = -1
            }

        case "title":
            .document.properties.title = text

        case "author":
            .document.properties.author = text

        case "generator":
            .document.properties.application = Latin1.trim(Utf8.endsWith(text, ";") ? text[until text.count - 1] : text)
        }
    }

    // Opens the destinations that hold text apart from the page. Returns false when `word` is not one.
    mtd openDestination(word: string)->bool
    {
        switch word
        {
        case "header", "headerr":
            .openRunning(false, .Default)

        case "headerl":
            .openRunning(false, .Even)

        case "headerf":
            .openRunning(false, .First)

        case "footer", "footerr":
            .openRunning(true, .Default)

        case "footerl":
            .openRunning(true, .Even)

        case "footerf":
            .openRunning(true, .First)

        case "footnote":
            .openNote()

        case "annotation":
            .openComment()

        case "listtext", "pntext":
            .openFlow(.Label, "")

        case "shptxt", "dptxbxtext":
            .openFlow(.Box, "")

        case "fldinst", "bkmkstart", "atnauthor", "atrfstart",
             "atrfend", "title", "author", "generator":
            .openFlow(.Capture, word)

        case "sn", "sv" where .shapes.count:
            .openFlow(.Capture, word)

        case "field":
            .fields.add(Field{depth: .groups.count})

        case "fldrslt" where .fields.count:
            .openFieldResult()

        case "shp", "do":
            .shapes.add(Shape{depth: .groups.count})

        case "shprslt", "nonesttables":

            // The shape or the nested row has already been read from its modern form.
            .state.skip = true

        case "nesttableprops":
            .state.nestedRow = true

        default:
            return false
        }

        return true
    }

    mtd openRunning(footer: bool, variant: PageVariant)
    {
        if .runningTexts.count >= MaxNotes
        {
            .state.skip = true
            return
        }

        .paged = true
        .runningTexts.add(String{})
        let entry = cast(u32, .runningTexts.count)
        if footer
        {
            .section.footers[cast(u64, variant)] = entry
        }
        else
        {
            .section.headers[cast(u64, variant)] = entry
        }

        .openFlow(.Running, "", entry - 1)
    }

    mtd openNote()
    {
        if .notes.count >= MaxNotes
        {
            .state.skip = true
            return
        }

        .beginContent()
        let endnote = .noteAhead(.offset)
        var number  = 0_s32
        if .noteMarked
        {
            .endnoteCount += endnote ? 1 : 0
            .noteCount    += endnote ? 0 : 1
            number        = endnote ? .endnoteCount : .noteCount
        }

        .noteMarked = false
        .notes.add(Note{number: number, endnote: endnote})
        if not endnote
        {
            .pageNotes.add(.notes.count - 1)
        }

        .openFlow(.Note, "", .notes.count - 1)
    }

    // Reports whether the note whose content starts at `at` is an endnote.
    mtd const noteAhead(at: u64)->bool => Utf8.startsWith(cast(string, .bytes.toSlice()[Math.min(at, .bytes.count) to]), "\\ftnalt")

    mtd openComment()
    {
        if .comments.count >= MaxNotes
        {
            .state.skip = true
            return
        }

        .comments.add(Comment{author: .commentAuthor})
        .commentAuthor.clear()
        let number = .comments.count
        .appendHtml(Format.toString("<sup id=\"rtf-commentref-%\"><a href=\"#rtf-comment-%\">[%]</a></sup>", number, number, number))
        .openFlow(.Comment, "", number - 1)
    }

    // The mark of a note: a link to the note in the text, and back to the text in the note.
    mtd appendNoteMark()
    {
        if .flow.kind == .Note
        {
            let note = ref .notes[.flow.index]
            if note.number
            {
                let label = formatNumber(note.number, note.endnote ? .endnoteFormat : .noteFormat)
                .appendHtml(Format.toString("<a href=\"#rtf-noteref-%\">%</a>", .flow.index + 1, label))
            }

            return
        }

        // The note follows its mark, and says there whether it is an endnote.
        let ahead   = .bytes.toSlice()[.offset until Math.min(.offset + 512, .bytes.count)]
        let found   = Utf8.indexOf(cast(string, ahead), "\\footnote")
        let endnote = found != Swag.U64.Max and .noteAhead(.offset + found + 9)
        let number  = (endnote ? .endnoteCount : .noteCount) + 1
        let label   = formatNumber(number, endnote ? .endnoteFormat : .noteFormat)
        let target  = .notes.count + 1
        .appendHtml(Format.toString("<a id=\"rtf-noteref-%\" href=\"#rtf-note-%\">%</a>", target, target, label))
        .noteMarked = true
    }

    mtd addLink(target: string)->u32
    {
        if .links.count >= 65536
        {
            return 0
        }

        var escaped: String
        Package.appendHtmlEscaped(ref escaped, target)
        .links.add(escaped)
        return cast(u32, .links.count)
    }

    // The link that a field makes of its result, or 0. The instruction is only read, never run.
    mtd fieldLink(words: [..] const String)->u32
    {
        if words.count < 2
        {
            return 0
        }

        let kind      = words[0].toString()
        let reference = Utf8.compare(kind, "REF", .Latin1NoCase) == 0 or Utf8.compare(kind, "PAGEREF", .Latin1NoCase) == 0
        if reference
        {
            for word in words where deref word == "\\h"
            {
                return .addLink(Format.toString("#%", bookmarkFragment(words[1])))
            }

            return 0
        }

        if Utf8.compare(kind, "HYPERLINK", .Latin1NoCase) != 0
        {
            return 0
        }

        var address, anchor: String
        var index = 1_u64
        while index < words.count
        {
            let word = words[index].toString()
            if word == "\\l" and index + 1 < words.count
            {
                index  += 1
                anchor = words[index]
            }
            else if (word == "\\o" or word == "\\t") and index + 1 < words.count
            {
                index += 1
            }
            else if word.count and word[0] != '\\'_u8 and address.isEmpty()
            {
                address = word
            }

            index += 1
        }

        if address.isEmpty()
        {
            return anchor.isEmpty() ? 0 : .addLink(Format.toString("#%", bookmarkFragment(anchor)))
        }

        for scheme in ["http://", "https://", "mailto:", "ftp://"] where Utf8.startsWith(address, scheme, .Latin1NoCase)
        {
            if not anchor.isEmpty()
            {
                address += "#"
                address += anchor
            }

            return .addLink(address)
        }

        return 0
    }

    // The marker that stands for a page number, else nothing.
    mtd const pageMarker(words: [..] const String)->string
    {
        if not words.count
        {
            return ""
        }

        let kind = words[0].toString()
        if Utf8.compare(kind, "PAGE", .Latin1NoCase) == 0
        {
            return PageNumberMarker
        }

        return Utf8.compare(kind, "NUMPAGES", .Latin1NoCase) == 0 ? PageCountMarker : ""
    }

    mtd openFieldResult()
    {
        let field  = .fields.backPtr()
        let words  = instructionWords(field.instruction.toString())
        let marker = .pageMarker(words.toSlice())
        field.result = true

        // A running text repeats on every page, so the number its writer saved is right for one of them only.
        if marker.count and .flow.kind == .Running
        {
            .appendHtml(marker)
            .state.skip = true
            return
        }

        if let link = .fieldLink(words.toSlice()) where link
        {
            .state.char.link = link
        }
    }

    mtd finishField()
    {
        let field = .fields.popBack()
        if field.result or not .isVisible()
        {
            return
        }

        let words = instructionWords(field.instruction.toString())
        if let marker = .pageMarker(words.toSlice()) where marker.count
        {
            .appendHtml(marker)
            return
        }

        if words.count > 1 and Utf8.compare(words[0], "SYMBOL", .Latin1NoCase) == 0
        {
            var wingdings = false
            for word in words where Utf8.indexOf(word.toString(), "dings", comparisonType: .Latin1NoCase) != Swag.U64.Max
            {
                wingdings = true
            }

            let glyph = symbolRune(catch StrConv.toU32(words[1]) orelse 0, wingdings)
            if glyph
            {
                .appendRune(glyph)
            }
        }
    }

    mtd control() fail
    {
        let start   = .offset + 1
        let control = try Control.parse(.bytes.toSlice(), .offset)
        .offset = control.end
        if control.symbol != '\'' and
           control.symbol != '\\' and
           control.symbol != '{' and
           control.symbol != '}'
        {
            .flushLead()
        }

        if control.symbol
        {
            try .symbol(control.symbol)
            return
        }

        let word      = control.word
        let number    = control.number
        let hasNumber = control.hasNumber
        if .state.ignorable
        {
            // Every optional destination the reader does not name is passed over.
            .state.ignorable = false
            switch word
            {
            case "shppict", "shpinst", "do", "nesttableprops", "annotation",
                 "atnauthor", "atrfstart", "atrfend", "bkmkstart",
                 "fldinst", "listtable", "listoverridetable", "generator":
                break

            default: .state.skip = true
            }
        }

        switch word
        {
        case "bin":
            if not hasNumber or number < 0 or cast(u64, number) > .bytes.count - .offset
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            .offset += cast(u64, number)
            return

        case "rtf":
            if start != 2 or .sawHeader
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            .sawHeader = hasNumber and number >= 1
            return

        case "uc":
            if not hasNumber or number < 0 or number > 16
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            .state.unicodeFallback = cast(u32, number)
            return

        case "u":
            if not hasNumber or number < -32768 or number > 65535
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            .appendUnicodeUnit(cast(u32, number < 0 ? number + 65536 : number))
            .offset = skipUnicodeFallback(.bytes.toSlice(), .offset, .state.unicodeFallback)
            return
        }

        if .state.skip
        {
            return
        }

        if .openDestination(word) or try .readTables(word) or .readBreak(word)
        {
            return
        }

        if .state.char.read(word, number, hasNumber)
        {
            .document.revisions = .document.revisions or .state.char.revision != .None
            return
        }

        if .readParagraph(word, number, hasNumber) or .readEdge(word, number) or .readCell(word, number)
        {
            return
        }

        .readPage(word, number, hasNumber)
        try .readRest(word, number, hasNumber)
    }

    mtd symbol(symbol: u8) fail
    {
        if .state.ignorable and symbol != '*'
        {
            .state.ignorable = false
            .state.skip      = true
        }

        switch symbol
        {
        case '\\', '{', '}':
            if .decoder.lead and .isVisible()
            {
                .appendCodePageText([symbol])
            }
            else
            {
                .appendRune(cast(rune, symbol))
            }

        case '~':
            .appendRune(0xA0)

        case '-':
            .appendRune(0xAD)

        case '_':
            .appendRune(0x2011)

        case '\t':
            .appendText("\t")

        case '*':
            .state.ignorable = true

        case '\'':
            let value = try hexByte(.bytes.toSlice(), .offset)
            .offset += 2
            if .isVisible()
            {
                let bytes = [value]
                .appendCodePageText(bytes)
            }
        }
    }

    // The catalogs that precede the text. Each parser stops on the closing brace of its destination.
    mtd readTables(word: string)->bool fail
    {
        let source = .bytes.toSlice()
        switch word
        {
        case "fonttbl", "colortbl":
            let table = try Catalog.parse(source, .offset, .groups.count, word == "fonttbl", .ansiCodePage)
            .offset = table.end
            .document.simplifiedStyles = .document.simplifiedStyles or table.limited
            if word == "colortbl"
            {
                .colors = table.colors
            }
            else
            {
                .fonts = #move table.fonts
                .fontPages.clear()
                for ref font in .fonts where not .fontPages.tryFind(font.id)
                {
                    .fontPages.add(font.id, font.codePage)
                }
            }

        case "stylesheet":
            .styles = try StyleSheet.parse(source, .offset, .groups.count, .ansiCodePage)
            .offset = .styles.end

        case "listtable":
            try .lists.readTable(source, .offset, .groups.count)
            .offset = .lists.end

        case "listoverridetable":
            try .lists.readOverrides(source, .offset, .groups.count)
            .offset = .lists.end

        case "filetbl", "xmlnstbl", "datastore", "themedata", "colorschememapping", "revtbl",
             "rsidtbl", "pgdsctbl", "latentstyles", "pn", "pntxta", "pntxtb", "xe", "tc",
             "tcn", "rxe", "template", "operator", "subject", "company", "manager", "keywords",
             "doccomm", "hlinkbase", "comment", "category", "docvar", "userprops", "ftnsep",
             "ftnsepc", "ftncn", "aftnsep", "aftnsepc", "aftncn", "revtim", "printim", "buptim":
            break

        case "pict":
            if .state.char.hidden or .flow.kind == .Capture and .flow.target != "sv"
            {
                .state.skip = true
                return true
            }

            try .readPicture()

        case "object", "mmath":
            .document.omittedObjects += 1
            .appendText(texts().ui_ObjectOmitted)

        default:
            return false
        }

        .state.skip = true
        return true
    }

    mtd readPicture() fail
    {
        let picture = try Picture.parse(.bytes.toSlice(), .offset, .groups.count)
        .offset = picture.end

        // The picture of a shape is the value of one of its properties, and belongs to the text around it.
        let inShape = .flow.kind == .Capture
        if inShape
        {
            if .shapes.isEmpty() or .shapes.backPtr().name != "pib"
            {
                return
            }

            .shapes.backPtr().shown = true
        }

        var html: String
        if picture.html.isEmpty() or .imageBytes + picture.encodedBytes > 8 * 1024 * 1024
        {
            .document.omittedObjects += 1
            Package.appendHtmlEscaped(ref html, texts().ui_ImageOmitted)
        }
        else
        {
            html                 = picture.html
            .document.images     += 1
            .imageBytes          += picture.encodedBytes
            .skipFallbackPicture = .state.shapePicture
        }

        if inShape
        {
            // The capture has no formatting of its own, so the picture joins the open paragraph below it.
            let below = .flows.backPtr()
            below.paragraph += html
            .produced       += html.count
            return
        }

        .appendHtml(html)
    }

    // Controls that end a paragraph, a line, a cell or a page, and the characters that have a name.
    mtd readBreak(word: string)->bool
    {
        switch word
        {
        case "par":      .finishParagraph(force: true)
        case "line":     .appendHtml("<br>")
        case "tab":      .appendText("\t")
        case "page":     .breakPage()
        case "sect":     .breakSection()
        case "cell":     .finishCell(1)
        case "nestcell": .finishCell(Math.max(.state.para.nesting, 2))
        case "row":      .finishRow(1)
        case "nestrow":  .finishRow(Math.max(.state.para.nesting, 2))

        case "trowd": .rows[.state.nestedRow ? 1 : 0] = {}
            .rowOpen = .rowOpen or not .state.nestedRow

        case "chftn":     .appendNoteMark()
        case "chpgn":     .appendHtml(PageNumberMarker)
        case "bullet":    .appendRune(0x2022)
        case "emdash":    .appendRune(0x2014)
        case "endash":    .appendRune(0x2013)
        case "emspace":   .appendRune(0x2003)
        case "enspace":   .appendRune(0x2002)
        case "qmspace":   .appendRune(0x2005)
        case "zwj":       .appendRune(0x200D)
        case "zwnj":      .appendRune(0x200C)
        case "lquote":    .appendRune(0x2018)
        case "rquote":    .appendRune(0x2019)
        case "ldblquote": .appendRune(0x201C)
        case "rdblquote": .appendRune(0x201D)
        default:          return false
        }

        return true
    }

    mtd readParagraph(word: string, number: s32, hasNumber: bool)->bool
    {
        let para  = ref .state.para
        let known = hasNumber and number >= -31680 and number <= 31680
        switch word
        {
        case "pard":
            deref para  = {before: 0, after: 0}
            .edgeTarget = .None
            .pendingTab = {}

        case "ql":
            para.alignment = .Left

        case "qc":
            para.alignment = .Center

        case "qr":
            para.alignment = .Right

        case "qj", "qd":
            para.alignment = .Justify

        case "rtlpar":
            para.rightToLeft = true

        case "ltrpar":
            para.rightToLeft = false

        case "sb", "sa", "li", "ri", "fi", "sl":
            if not known
            {
                .document.simplifiedStyles = true
                return true
            }

            switch word
            {
            case "sb":
                para.before = Math.max(number, 0)

            case "sa":
                para.after = Math.max(number, 0)

            case "ri":
                para.right = number

            case "sl":
                para.line = number

            case "li":
                para.left      = number
                para.indentSet = true

            case "fi":
                para.first     = number
                para.indentSet = true
            }

        case "slmult":
            para.multipleLine = number == 1

        case "pagebb":
            para.pageBefore = not hasNumber or number != 0

        case "intbl":
            para.inTable = true

        case "itap":
            para.nesting = cast(u32, Math.clamp(number, 0, 8))

        case "ls":
            para.list = cast(u32, Math.max(number, 0))

        case "ilvl":
            para.level = cast(u32, Math.clamp(number, 0, ListLevels - 1))

        case "outlinelevel":
            para.outline = number

        case "s":
            para.style = cast(u32, Math.max(number, 0))
            if number and not .styles.contains(para.style)
            {
                .document.simplifiedStyles = true
            }

        case "cbpat":
            para.shading = .validColor(number, hasNumber)

        case "tqc":
            .pendingTab.alignment = .Center

        case "tqr":
            .pendingTab.alignment = .Right

        case "tqdec":
            .pendingTab.alignment = .Decimal

        case "tldot", "tlmdot":
            .pendingTab.leader = .Dot

        case "tlhyph":
            .pendingTab.leader = .Hyphen

        case "tlul", "tlth":
            .pendingTab.leader = .Underscore

        case "tx", "tb":
            if known and number > 0
            {
                .pendingTab.position  = number
                .pendingTab.alignment = word == "tb" ? .Bar : .pendingTab.alignment
                para.addTab(.pendingTab)
            }

            .pendingTab = {}

        default:
            return false
        }

        return true
    }

    // Selects an edge, or applies a control to the edges last selected.
    mtd readEdge(word: string, number: s32)->bool
    {
        func select(reader: *Reader, target: EdgeTarget, slot: u64)
        {
            reader.edgeTarget = target
            reader.edgeSides  = [slot == 0, slot == 1, slot == 2, slot == 3]
            reader.edgeSlot   = slot
        }

        switch word
        {
        case "brdrt":
            select(me, .Paragraph, 0)

        case "brdrl":
            select(me, .Paragraph, 1)

        case "brdrb":
            select(me, .Paragraph, 2)

        case "brdrr":
            select(me, .Paragraph, 3)

        case "brdrbtw", "brdrbar":
            .edgeTarget = .None

        case "box":
            .edgeTarget = .Paragraph
            .edgeSides  = [true, true, true, true]

        case "clbrdrt":
            select(me, .Cell, 0)

        case "clbrdrl":
            select(me, .Cell, 1)

        case "clbrdrb":
            select(me, .Cell, 2)

        case "clbrdrr":
            select(me, .Cell, 3)

        case "trbrdrt":
            select(me, .Row, 0)

        case "trbrdrl":
            select(me, .Row, 1)

        case "trbrdrb":
            select(me, .Row, 2)

        case "trbrdrr":
            select(me, .Row, 3)

        case "trbrdrh":
            select(me, .Row, 4)

        case "trbrdrv":
            select(me, .Row, 5)

        default:
            let row   = ref .rows[.state.nestedRow ? 1 : 0]
            var known = false
            if .edgeTarget == .Row
            {
                return editEdge(ref row.edges[.edgeSlot], word, number)
            }

            for slot in 4 where .edgeSides[slot]
            {
                switch .edgeTarget
                {
                case .None, .Row:
                    break

                case .Paragraph:
                    known = editEdge(ref .state.para.edges[slot], word, number)

                case .Cell:
                    known = editEdge(ref row.next.edges[slot], word, number)
                    row.next.declared[slot] = row.next.declared[slot] or known
                }
            }

            return known
        }

        return true
    }

    func editEdge(edge: *Edge, word: string, number: s32)->bool
    {
        switch word
        {
        case "brdrw":  edge.width = cast(u32, Math.clamp(number, 0, 255))
        case "brdrcf": edge.color = cast(u32, Math.max(number, 0))
        case "brsp":   edge.space = cast(u32, Math.clamp(number / 20, 0, 31))
        default:       return edge.readStyle(word)
        }

        return true
    }

    mtd readCell(word: string, number: s32)->bool => .rows[.state.nestedRow ? 1 : 0].read(word, number)

    mtd readPage(word: string, number: s32, hasNumber: bool)
    {
        switch word
        {
        case "sectd":

            // Running texts stay in force until a section replaces them.
            var section = .pageDefaults
            section.headers = .section.headers
            section.footers = .section.footers
            .section        = section
            .sawSection     = true

        case "cols":
            .document.simplifiedColumns = .document.simplifiedColumns or number > 1

        case "deftab" where number > 0 and number <= 31680:
            .defaultTab = number

        case "ftnnar", "ftnnalc", "ftnnauc", "ftnnrlc", "ftnnruc",
             "aftnnar", "aftnnalc", "aftnnauc", "aftnnrlc", "aftnnruc":
            var format = 0_u32
            if Utf8.endsWith(word, "ruc")
            {
                format = 1
            }
            else if Utf8.endsWith(word, "rlc")
            {
                format = 2
            }
            else if Utf8.endsWith(word, "auc")
            {
                format = 3
            }
            else if Utf8.endsWith(word, "alc")
            {
                format = 4
            }

            if word[0] == 'a'_u8
            {
                .endnoteFormat = format
            }
            else
            {
                .noteFormat = format
            }

        case "ftnstart" where number > 0 and number <= 16383:
            .noteCount = number - 1

        case "aftnstart" where number > 0 and number <= 16383:
            .endnoteCount = number - 1

        default:
            if not .section.read(word, number, hasNumber)
            {
                return
            }

            // Geometry stated before the first section is the default of them all.
            if not .sawSection
            {
                discard .pageDefaults.read(word, number, hasNumber)
            }

            .paged = .paged or word == "paperw" or word == "paperh" or word == "pgwsxn" or word == "pghsxn"
        }
    }

    mtd const validColor(number: s32, hasNumber: bool)->u32 => hasNumber and number >= 0 and cast(u64, number) < .colors.count ? cast(u32, number) : Swag.U32.Max

    mtd readRest(word: string, number: s32, hasNumber: bool) fail
    {
        let char = ref .state.char
        switch word
        {
        case "ansicpg" where .groups.count == 1 and hasNumber:
            .ansiCodePage = number == 65001 ? 65001 : cast(u32, Math.max(number, 0))

        case "deff" where hasNumber and number >= 0:
            .defaultFont = cast(u32, number)
            char.font    = .defaultFont

        case "f" where hasNumber and number >= 0:
            char.font = cast(u32, number)

        case "fs":
            if hasNumber and number >= 1 and number <= 800
            {
                char.size = cast(u32, number)
            }
            else
            {
                .document.simplifiedStyles = true
            }

        case "cf", "highlight", "cb", "chcbpat":
            let color = .validColor(number, hasNumber)
            .document.simplifiedStyles = .document.simplifiedStyles or color == Swag.U32.Max
            if word == "cf"
            {
                char.color = color
            }
            else
            {
                char.highlight = color
            }

            if color < .colors.count and not .colors[color].isEmpty()
            {
                .document.paper = true
            }

        case "plain":
            deref char = {font: .defaultFont, link: char.link, author: char.author, revision: char.revision}

        case "cs", "ds", "ts":
            if hasNumber and number != 0 and not .styles.end
            {
                .document.simplifiedStyles = true
            }

        case "shppict":
            .state.shapePicture = true

        case "nonshppict":
            .state.skip = .state.skip or .skipFallbackPicture
            .skipFallbackPicture = false

        case "shpleft" where .shapes.count:
            .shapes.backPtr().left = Math.clamp(number, -31680, 63360)

        case "shpright" where .shapes.count:
            .shapes.backPtr().right = Math.clamp(number, -31680, 63360)

        case "yr" where number > 0 and number <= 9999:
            .document.properties.created = Format.toString("%{04}", number)

        case "mo", "dy" where number > 0 and number <= 31 and not .document.properties.created.isEmpty():
            .document.properties.created += Format.toString("-%{02}", number)
        }
    }
}

// Characters and their formatting.
private impl Reader
{
    mtd const codePage()->u32
    {
        if let fontPage = .fontPages.tryFind(.state.char.font) where fontPage.value
        {
            return fontPage.value
        }

        return .ansiCodePage
    }

    mtd flushLead()
    {
        if .decoder.lead
        {
            var text: String
            .decoder.flush(ref text)
            .appendText(text)
        }
    }

    mtd appendUnicodeUnit(unit: u32)
    {
        if not .isVisible()
        {
            .highSurrogate = 0
            return
        }

        if unit >= 0xD800 and unit <= 0xDBFF
        {
            if .highSurrogate
            {
                .appendRune(0xFFFD)
            }

            .highSurrogate = unit
            return
        }

        if unit >= 0xDC00 and unit <= 0xDFFF and .highSurrogate
        {
            .appendRune(cast(rune, 0x10000 + (.highSurrogate - 0xD800) * 0x400 + unit - 0xDC00))
            .highSurrogate = 0
            return
        }

        if .highSurrogate
        {
            .appendRune(0xFFFD)
        }

        .highSurrogate = 0
        .appendRune(cast(rune, unit >= 0xDC00 and unit <= 0xDFFF ? 0xFFFD : unit))
    }

    mtd appendRune(value: rune)
    {
        if not .isVisible()
        {
            return
        }

        // Writers name the glyphs of a symbol font in the first private-use page.
        let code  = cast(u32, value)
        var shown = value
        if code >= 0xF020 and code <= 0xF0FF
        {
            let glyph = symbolRune(code - 0xF000, .codePage() == WingdingsPage)
            shown = glyph ? glyph : value
        }

        var encoded: String
        encoded.append(shown)
        .appendText(encoded)
    }

    mtd appendCodePageText(bytes: [..] const u8)
    {
        let page = .codePage()
        var text: String
        if page == 65001
        {
            text = Utf8.isValid(cast(string, bytes)) ? String.from(cast(string, bytes)) : Text.decode(bytes, .Windows1252)
        }
        else
        {
            .decoder.append(ref text, bytes, page)
            .document.unsupportedFontCodePage = .decoder.unsupported
        }

        if not text.isEmpty()
        {
            .appendText(text)
        }
    }

    mtd appendText(value: string)
    {
        if not .isVisible()
        {
            return
        }

        .produced += value.count
        if .flow.kind == .Capture
        {
            .flow.paragraph += value
            return
        }

        for byte in value where byte != ' '_u8 and byte != '\t'_u8 and byte != '\r'_u8 and byte != '\n'_u8
        {
            .skipFallbackPicture = false
            break
        }

        .syncStyle()
        if .state.char.smallCaps and not .state.char.caps
        {
            .appendSmallCaps(value)
        }
        else
        {
            Package.appendHtmlEscaped(ref .flow.paragraph, value)
        }
    }

    // Small capitals are capitals at four fifths of the size where the text has a lower-case letter.
    mtd appendSmallCaps(value: string)
    {
        var small = false
        for byte, index in value
        {
            let lower = byte >= 128 or Latin1.isLower(byte)
            if lower != small
            {
                .flow.paragraph += lower ? "<span style=\"font-size:80%;\">" : "</span>"
                small = lower
            }

            Package.appendHtmlEscaped(ref .flow.paragraph, value[index until index + 1])
        }

        if small
        {
            .flow.paragraph += "</span>"
        }
    }

    mtd appendHtml(value: string)
    {
        if not .isVisible() or .flow.kind == .Capture
        {
            return
        }

        .syncStyle()
        .produced       += value.count
        .flow.paragraph += value
    }

    mtd appendAnchor(fragment: string)
    {
        if .state.skip or .flow.kind == .Capture
        {
            return
        }

        .flow.paragraph += Format.toString("<a id=\"%\"></a>", fragment)
    }

    mtd syncStyle()
    {
        if .flow.kind == .Body
        {
            .beginContent()
        }

        .state.char.commented = .flow.kind == .Body and .commentRanges.count != 0
        if not .flow.opened
        {
            .flow.opened  = true
            .flow.opening = .state.char
        }
        else if .flow.shown == .state.char
        {
            return
        }

        .closeStyle()
        .openStyle(.state.char)
        .flow.shown = .state.char
    }

    mtd openStyle(char: CharFormat)
    {
        let from = .flow.paragraph.count
        if char.link
        {
            .flow.paragraph += Format.toString("<a href=\"%\">", .links[char.link - 1])
            .flow.linked    = true
        }

        var format = char
        if format.font == .defaultFont
        {
            // The page already has the default font.
            format.font = Swag.U32.Max
        }

        var css = format.css(.fonts.toSlice(), .colors.toSlice())
        if format.font != Swag.U32.Max and not .fontPages.tryFind(format.font)
        {
            .document.simplifiedStyles = true
        }

        if char.revision != .None
        {
            let color = Docx.authorColor(char.author ? char.author - 1 : 0)
            css += Format.toString("color:#%;text-decoration-line:%;", color, char.revision == .Inserted ? "underline" : "line-through")
        }

        if not css.isEmpty()
        {
            .flow.paragraph += Format.toString("<span style=\"%\">", css)
            .flow.span      = true
        }

        .flow.paragraph += char.bold ? "<b>" : ""
        .flow.paragraph += char.italic ? "<i>" : ""
        .flow.paragraph += char.underline == .Single ? "<u>" : ""
        .flow.paragraph += char.strike ? "<s>" : ""
        .flow.paragraph += char.script == .Super ? "<sup>" : char.script == .Sub ? "<sub>" : ""
        .produced       += .flow.paragraph.count - from
    }

    mtd closeStyle()
    {
        let char = ref .flow.shown
        .flow.paragraph += char.script == .Super ? "</sup>" : char.script == .Sub ? "</sub>" : ""
        .flow.paragraph += char.strike ? "</s>" : ""
        .flow.paragraph += char.underline == .Single ? "</u>" : ""
        .flow.paragraph += char.italic ? "</i>" : ""
        .flow.paragraph += char.bold ? "</b>" : ""
        .flow.paragraph += .flow.span ? "</span>" : ""
        .flow.paragraph += .flow.linked ? "</a>" : ""
        .flow.span      = false
        .flow.linked    = false
        .flow.shown     = {}
    }
}

// Paragraphs, tables and boxes.
private impl Reader
{
    // Where finished blocks go: the innermost open cell, else the text itself.
    mtd target()->*String => .flow.levels.count ? ref .flow.levels.backPtr().cell : ref .flow.html

    mtd write(value: string)
    {
        let output = .target()
        deref output += value
        .produced    += value.count
    }

    // The number of the paragraph, which its list definition counts. The label that the writer saved stands in only
    // where the document has no definition.
    mtd takeLabel(para: *ParagraphFormat)->String
    {
        let saved = #move .flow.label
        .flow.label = {}
        if not para.list
        {
            return saved
        }

        let level = .lists.level(para.list, para.level)
        if not level
        {
            return saved
        }

        if not para.indentSet
        {
            para.left  = level.left
            para.first = level.first
        }

        let label = .lists.advance(para.list, para.level)
        if label.isEmpty()
        {
            return {}
        }

        let page = level.font != Swag.U32.Max ? .fontPages.tryFind(level.font) : null
        var text: String
        for value in label
        {
            let code  = cast(u32, value)
            var shown = value
            if code >= 0xF020 and code <= 0xF0FF
            {
                let glyph = symbolRune(code - 0xF000, page != null and page.value == WingdingsPage)
                shown = glyph ? glyph : value
            }

            text.append(shown)
        }

        // The label follows the text it numbers, without the marks that belong to its words.
        var char = .flow.opening
        char.link      = 0
        char.commented = false
        char.underline = .None
        char.strike    = false
        char.script    = .Normal
        char.highlight = Swag.U32.Max
        let content = #move .flow.paragraph
        .flow.paragraph = {}
        .openStyle(char)
        .flow.shown = char
        Package.appendHtmlEscaped(ref .flow.paragraph, text)
        .closeStyle()
        var result = #move .flow.paragraph
        .flow.paragraph = #move content
        result += level.follow == 0 ? "\t" : level.follow == 1 ? " " : ""
        return result
    }

    mtd finishParagraph(force: bool)
    {
        .closeStyle()
        if .flow.paragraph.isEmpty() and not force
        {
            .flow.opened = false
            return
        }

        if .flow.kind == .Capture or .flow.kind == .Label
        {
            .flow.paragraph += " "
            return
        }

        if .flow.kind == .Body
        {
            .beginContent()
            if .state.para.pageBefore and .flow.levels.isEmpty() and not .flow.html.isEmpty()
            {
                .flushPage()
                .beginContent()
            }
        }

        let inTable = .state.para.inTable or (.rowOpen and .flow.kind == .Body)
        .alignTables(inTable ? Math.max(.state.para.nesting, 1) : 0)
        .writeParagraph(alone: false)
    }

    // Writes the open paragraph. The only paragraph of a cell needs no block of its own unless it is formatted.
    mtd writeParagraph(alone: bool)
    {
        var para    = .state.para
        let label   = .takeLabel(ref para)
        var content = #move .flow.paragraph
        .flow.paragraph = {}
        .flow.opened    = false
        if not label.isEmpty()
        {
            content.insert(0, label)
        }

        .document.paragraphs += 1
        let boxed = para.isBoxed()
        if boxed
        {
            let box = para.boxCss(.colors.toSlice())
            if box != .flow.box
            {
                .closeBox()
                .write(Format.toString("<div style=\"%\">", box))
                .flow.box = box
            }

            // The box carries the indents, so that its rules follow them.
            for index in para.tabCount
            {
                para.tabs[index].position -= para.left
            }

            para.left  = 0
            para.right = 0
        }
        else
        {
            .closeBox()
        }

        var css = para.css(.paged)
        if Utf8.contains(content, '\t'_u8)
        {
            css += para.tabRuler(.defaultTab)
        }

        if Utf8.contains(content, "  ") or Utf8.startsWith(content, " ")
        {
            css += "white-space:pre-wrap;"
        }

        if alone and css.isEmpty() and not boxed
        {
            .write(content)
            return
        }

        var level = para.outline >= 0 ? (para.outline < 9 ? cast(u32, para.outline) + 1 : 0) : .styles.heading(para.style)
        if .flow.kind != .Body or .flow.levels.count or content.isEmpty()
        {
            level = 0
        }

        let tag = level ? Format.toString("h%", Math.min(level, 6)) : String.from("p")
        if css.isEmpty()
        {
            .write(Format.toString("<%>", tag))
        }
        else
        {
            css.removeBack(1)
            .write(Format.toString("<% style=\"%\">", tag, css))
        }

        .write(content.isEmpty() ? "<br>" : content)
        .write(Format.toString("</%>", tag))
    }

    mtd closeBox()
    {
        if not .flow.box.isEmpty()
        {
            .write("</div>")
            .flow.box.clear()
        }
    }

    // Opens or closes tables until `depth` of them enclose the paragraph.
    mtd alignTables(depth: u32)
    {
        .closeTables(depth)
        while .flow.levels.count < depth
        {
            .closeBox()
            .flow.levels.add(TableLevel{})
        }
    }

    mtd closeTables(depth: u32)
    {
        while .flow.levels.count > depth
        {
            .closeBox()
            if not .flow.levels.backPtr().cell.isEmpty() or .flow.levels.backPtr().cells.count
            {
                .closeRow(cast(u32, .flow.levels.count))
            }

            var level = .flow.levels.popBack()
            if level.rows.count
            {
                .document.tables += 1
                .write(renderTable(level.rows.toSlice(), .colors.toSlice()))
            }
        }
    }

    mtd finishCell(depth: u32)
    {
        if .flow.kind == .Capture or .flow.kind == .Label
        {
            return
        }

        if .flow.kind == .Body
        {
            .beginContent()
        }

        // The text before the mark belongs to the cell even when the document leaves out `\intbl`.
        .closeStyle()
        if .flow.levels.count > depth and .state.para.nesting > depth and not .flow.paragraph.isEmpty()
        {
            .writeParagraph(alone: false)
        }

        .alignTables(depth)
        let level = .flow.levels.backPtr()
        if not .flow.paragraph.isEmpty() or level.cell.isEmpty()
        {
            .writeParagraph(alone: level.cell.isEmpty())
        }

        .closeBox()
        let last = .flow.levels.backPtr()
        last.cells.add(#move last.cell)
        last.cell = {}
    }

    mtd finishRow(depth: u32)
    {
        .rowOpen = depth > 1 and .rowOpen
        if .flow.levels.count < depth
        {
            return
        }

        .closeStyle()
        if not .flow.paragraph.isEmpty()
        {
            .writeParagraph(alone: false)
        }

        .closeTables(depth)
        .closeRow(depth)
    }

    mtd closeRow(depth: u32)
    {
        .closeBox()
        let level = .flow.levels.backPtr()
        if not level.cell.isEmpty()
        {
            level.cells.add(#move level.cell)
            level.cell = {}
        }

        if not level.cells.count
        {
            return
        }

        level.rows.add(TableRow{.rows[depth > 1 ? 1 : 0], #move level.cells})
        level.cells = {}
    }

    mtd appendTextBox(html: string, shape: *const Shape)
    {
        func color(value: s64)->String => Format.toString("#%{X02}%{X02}%{X02}", value & 255, (value >> 8) & 255, (value >> 16) & 255)

        var css: String = "box-sizing:border-box;padding:4.8px 9.6px;margin:6px 0;"
        if shape.right - shape.left >= 300
        {
            css += Format.toString("width:%px;", pixels(shape.right - shape.left))
        }

        if shape.line >= 0
        {
            css += Format.toString("border:1px solid %;", color(shape.line))
        }

        if shape.fill >= 0
        {
            css += Format.toString("background-color:%;", color(shape.fill))
            .document.paper = true
        }

        // A box floats beside the paragraph that anchors it; the reading keeps it just before.
        .write(Format.toString("<div style=\"%\">%</div>", css, html))
    }
}

// Pages and the parts that follow the text.
private impl Reader
{
    // Settles the page that the next character of the body stands on.
    mtd beginContent()
    {
        if .flow.kind != .Body
        {
            return
        }

        if .sectionBreak
        {
            .sectionBreak = false
            if .section.opening != .Continuous
            {
                .flushPage()
                .sectionStart = true
                let odd = .pages.count % 2 == 0
                if .paged and (.section.opening == .Odd and not odd or .section.opening == .Even and odd)
                {
                    // The sheet that brings the section to its side carries nothing.
                    var blank = Page{section: .section}
                    blank.section.headers     = [0, 0, 0]
                    blank.section.footers     = [0, 0, 0]
                    blank.section.numberStart = -1
                    .pages.add(#move blank)
                }
            }
        }

        if not .pageOpen
        {
            .pageOpen    = true
            .pageSection = .section
        }
    }

    mtd breakPage()
    {
        if .flow.kind != .Body or not .isVisible()
        {
            return
        }

        .finishParagraph(force: false)
        if .flow.levels.isEmpty()
        {
            .beginContent()
            .flushPage()
        }
    }

    mtd breakSection()
    {
        if .flow.kind != .Body
        {
            return
        }

        .finishParagraph(force: false)
        .closeTables(0)
        .beginContent()
        .sectionBreak = true
    }

    mtd flushPage()
    {
        .closeBox()
        if not .paged
        {
            .flow.html += "<hr>"
            return
        }

        .pages.add(Page{.pageSection, .sectionStart, #move .flow.html, #move .pageNotes})
        .flow.html    = {}
        .pageNotes    = {}
        .pageOpen     = false
        .sectionStart = false
    }

    mtd finishBody()
    {
        while .flows.count
        {
            .closeFlow()
        }

        .finishParagraph(force: false)
        .closeTables(0)
        .closeBox()
    }

    mtd const notesHtml(notes: [..] const u64)->String
    {
        var result: #returntype
        if not notes.count
        {
            return result
        }

        result += "<aside class=\"rtf-notes\"><hr style=\"width:33%;margin-left:0;\">"
        for index in notes
        {
            result += Format.toString("<div id=\"rtf-note-%\">%</div>", index + 1, .notes[index].html)
        }

        result += "</aside>"
        return result
    }

    mtd const commentsHtml()->String
    {
        var result: #returntype
        if not .comments.count
        {
            return result
        }

        result += "<section class=\"rtf-comments\"><hr><p><strong>"
        result += texts().ui_CommentsTitle
        result += "</strong></p>"
        for ref comment, index in .comments
        {
            result += Format.toString("<div id=\"rtf-comment-%\"><p><a href=\"#rtf-commentref-%\">[%]</a> <strong>", index + 1, index + 1, index + 1)
            Package.appendHtmlEscaped(ref result, comment.author)
            result += "</strong></p>"
            result += comment.html
            result += "</div>"
        }

        result += "</section>"
        return result
    }

    // Puts the pages together once their count, the notes and the comments are known.
    mtd assemble()->Document fail
    {
        var trailing: Array!{u64}
        for ref note, index in .notes where note.endnote
        {
            trailing.add(index)
        }

        var tail = .notesHtml(trailing.toSlice())
        tail += .commentsHtml()
        var html: String
        if .paged
        {
            if .pageOpen or .pages.isEmpty()
            {
                .pageSection = .pageOpen ? .pageSection : .section
                .flushPage()
            }

            .pages.backPtr().html += tail
            let total  = Format.toString("%", .pages.count)
            var number = 0_s32
            for ref page, index in .pages
            {
                number = page.first and page.section.numberStart >= 0 ? page.section.numberStart : number + 1
                var sheet: String
                page.append(ref sheet, .runningTexts.toSlice(), .notesHtml(page.notes.toSlice()), number % 2 == 0)
                if Utf8.contains(sheet, "<!--rtf-page")
                {
                    sheet.replace(PageNumberMarker, formatNumber(number, page.section.numbering))
                    sheet.replace(PageCountMarker, total)
                }

                html += index ? "<hr>" : ""
                html += sheet
                .document.pageWidth = Math.max(.document.pageWidth, page.section.width)
                if html.count > MaxOutputBytes
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooLarge}
                }
            }

            .document.pageHeight = .pages[0].section.height
            .document.paper      = true
        }
        else
        {
            html = #move .flow.html
            html += .notesHtml(.pageNotes.toSlice())
            html += tail
            html.replace(PageNumberMarker, "1")
            html.replace(PageCountMarker, "1")
        }

        // A paragraph states its own distances: one that names none has none.
        var source: String = "<html><head><style>p,h1,h2,h3,h4,h5,h6{margin:0}h1,h2,h3,h4,h5,h6{font-size:inherit;font-weight:normal}"
        source += .document.paper ? "a{color:#0563C1}" : ""     // A white sheet stays white in Encre.
        source += "</style></head><body style=\"box-sizing:border-box;"
        source += .paged ? "" : "padding:24px;"
        source += .document.paper ? "background-color:#FFFFFF;color:#202024;" : ""
        source += .paged ? "font-size:12pt;" : ""
        for ref font in .fonts where font.id == .defaultFont
        {
            source += Format.toString("font-family:%;", font.stack())
            break
        }

        source             += "\">"
        source             += html
        source             += "</body></html>"
        .document.html     = #move source
        .document.notes    = .notes.count
        .document.comments = .comments.count
        return #move .document
    }
}
