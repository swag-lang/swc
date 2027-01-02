#global internal
#global namespace Viewers.Docx

using Core

private const PageBreakMarker    = "<span data-docx-page-break=\"true\"></span>"
private const ParagraphTabMarker = "<span data-docx-tab=\"true\"></span>"

enum SectionPageParity
{
    Any
    Odd
    Even
}

struct SectionReferences
{
    headerDefault:      String
    headerEven:         String
    headerFirst:        String
    footerDefault:      String
    footerEven:         String
    footerFirst:        String
    titlePage:          bool
    pageNumberStart:    u64 = 1
    hasPageNumberStart: bool
    pageParity:         SectionPageParity
    layout:             PageLayout
}

// Only Word bookmark names made of ASCII letters, digits and underscores become HTML fragments.
private func bookmarkFragment(name: string)->String
{
    if not name.count or name.count > 40
    {
        return {}
    }

    for byte, index in name
    {
        if byte >= 128 or (not Latin1.isLetterOrDigit(byte) and byte != '_'_u8)
        {
            return {}
        }

        if not index and not Latin1.isLetter(byte) and byte != '_'_u8
        {
            return {}
        }
    }

    return Format.toString("docx-bookmark-%", name)
}

// The bookmark that a `REF`, `PAGEREF` or `NOTEREF` field with the `\h` switch links to, else nothing. The instruction
// stays inert: it is read for that target only.
private func fieldLinkTarget(instruction: string)->String
{
    var words: Array!{String}
    var at = 0_u64
    while at < instruction.count and words.count < 32
    {
        while at < instruction.count and instruction[at] == ' '_u8
        {
            at += 1
        }

        let start = at
        while at < instruction.count and instruction[at] != ' '_u8
        {
            at += 1
        }

        if at > start
        {
            words.add(String.from(instruction[start until at]))
        }
    }

    if not words.count
    {
        return {}
    }

    let kind = words[0].toString()
    if Utf8.compare(kind, "REF", .Latin1NoCase) != 0 and
       Utf8.compare(kind, "PAGEREF", .Latin1NoCase) != 0 and
       Utf8.compare(kind, "NOTEREF", .Latin1NoCase) != 0
    {
        return {}
    }

    var name: String
    var click = false
    for index in 1 until words.count
    {
        let word = words[index].toString()
        if word == "\\h"
        {
            click = true
        }
        else if not name.count and word[0] != '\\'_u8
        {
            name = String.from(word)
        }
    }

    return click ? name : String{}
}

private struct TablePaintState
{
    styleId:       String
    reader:        TablePaintReader
    resolved:      TablePaint
    paragraph:     ParagraphFormat     // The paragraph properties of the table's style.
    tagCloseAt:    u64
    mirrorFrom:    u64      // Where the table starts in the section HTML that is still open.
    bidi:          bool     // `w:bidiVisual`: the first stored column is the rightmost.
    rows:          u64      // Rows opened in the current HTML table, which a page break restarts.
    rowIndex:      u64      // Rows opened since the table began.
    rowCellIndex:  u64
    headerRows:    String
    headerStart:   u64
    headerOpen:    bool
    headerClosed:  bool
    rowHeader:     bool
    resumeNextRow: bool
    ordinal:       u64
    rowProperties: u32
    rowBand:       TableRowBand
    rowQualified:  bool
    rowHeight:     u32     // Twips of the authored minimum height.
    look:          TableLook
    widthCss:      String          // The `w:tblW` and `w:tblInd` of the table as style declarations.
    align:         string = ""     // The declarations that center the table or put it at the right.
    widthSet:      bool
    widthPx:       f64          // The width the table is known to have in pixels, which percentage cells resolve against.
    gridTwips:     u64          // The sum of the `w:gridCol` widths.
    gridColumns:   [63] u32     // The `w:gridCol` widths in twips.
    gridCount:     u64
    gridDone:      bool
    inProperties:  bool
    ready:         bool
    rightCarry:    TableEdgeCarry
    aboveCarry:    [63] TableEdgeCarry
    nextCarry:     [63] TableEdgeCarry
    mergeCarry:    [63] TableEdgeCarry     // The edge a vertically merged cell hands to the cell after it, per column.
}

impl TablePaintState
{
    // The pixel width of `span` grid columns from `column`, fitted to the table's width when it has one in pixels.
    // Zero tells that the saved grid does not cover them.
    mtd const gridWidth(column, span: u64)->f64
    {
        if not .gridCount or column + span > .gridCount
        {
            return 0
        }

        var twips = 0_u64
        for index in column until column + span
        {
            twips += .gridColumns[index]
        }

        let scale = .widthPx > 0 ? .widthPx / (cast(f64, .gridTwips) / 15) : 1.0
        return cast(f64, twips) / 15 * scale
    }
}

// The paragraph that was written last. The next one closes the space between them and shares its box when it touches it.
private struct WrittenParagraph
{
    end:         u64     // Where its markup ends in the section, or zero.
    style:       String
    format:      ParagraphFormat
    afterAt:     u64     // The declaration of its bottom margin, which can be blanked out in place.
    afterCount:  u64
    bottomAt:    u64     // The declaration of its bottom border.
    bottomCount: u64
}

// A paragraph and its formatted runs are assembled before their HTML tags are chosen.
internal struct Reader
{
    document:                 Document
    images:                   Package.ImageCatalog
    numbering:                NumberingCatalog
    footnotes:                FootnoteCatalog
    endnotes:                 EndnoteCatalog
    comments:                 CommentCatalog
    externalRelationships:    Array!{Package.ExternalRelationship}
    sectionLayout:            PageLayout
    sectionLayouts:           Array!{PageLayout}     // The pages of the sections in order, known before the body is read.
    sectionHtml:              String
    bodyBlockEnds:            Array!{u64}
    footnoteContinuation:     FootnoteContinuation
    sectionBreak:             String
    paragraph:                String
    run:                      String
    styles:                   StyleCatalog
    theme:                    Package.OfficeTheme
    paragraphId:              String
    characterId:              String
    directParagraph:          ParagraphFormat
    paragraphFormat:          ParagraphFormat
    baseRun:                  RunFormat
    directRun:                RunFormat
    paragraphReady:           bool
    textPreview:              bool
    inBody:                   bool
    inParagraph:              bool
    inParagraphProperties:    bool
    inRun:                    bool
    inRunProperties:          bool
    inText:                   bool
    inImage:                  bool
    inSectionProperties:      bool
    inCellProperties:         bool
    cellTagOpen:              bool
    cellWidthSet:             bool
    cellWidthTwips:           u32
    cellWidthPct:             u32
    cellAlignmentSet:         bool
    cellColumn:               u8
    cellIndex:                u64
    cellColumnSpan:           u8
    cellTagOffset:            u64
    cellVerticalMerge:        u8
    tableDepth:               u8
    pendingTablePageBreak:    bool
    rowLeadingParagraph:      bool
    paragraphFootnoteStart:   u64
    tableRowColumns:          [8]u8
    tablePaint:               [8] TablePaintState
    tableShapes:              Array!{TableShape}
    defaultTabStop:           s32    = 709
    cellPaint:                TablePaintReader
    cellRuns:                 [8] RunFormat
    skipMergedCell:           bool
    activeMergeRows:          [63]u64
    nextMergeRows:            [63]u64
    activeMergeSpans:         [63]u8
    nextMergeSpans:           [63]u8
    cellStyle:                String
    imageId:                  String
    imageDescription:         String
    imageWidth:               u32
    imageHeight:              u32
    shape:                    AnchoredShape
    sourceText:               string = ""     // The markup being read: the document part, or the content of a text box. The caller keeps it.
    sourceBase:               u64             // Where that markup starts in the document part.
    textBoxDepth:             u32
    pendingDrawings:          Array!{PendingDrawing}     // Drawings anchored in the open paragraph that stand outside its lines.
    paragraphHasDrawing:      bool
    slideTheme:               Pptx.SlideTheme     // The theme as the DrawingML shapes read it.
    charts:                   Array!{Pptx.SlideChart}
    pendingAnchors:           String     // Anchors found between paragraphs, which the next paragraph carries.
    lastBlock:                WrittenParagraph
    drawingGap:               f64             // Pixels between the block before the open paragraph and its text.
    drawingMargin:            f64             // What the bottom margin of that block takes of them.
    inMarkProperties:         bool            // Inside the character properties of a paragraph mark.
    activeComments:           Array!{s32}     // The comments whose range is open.
    headerId:                 String
    footerId:                 String
    currentSectionRefs:       SectionReferences
    sectionReferences:        Array!{SectionReferences}
    sectionIndex:             u32
    sectionPageIndex:         u32
    pageIndex:                u32
    paragraphNumId:           String
    paragraphNumLevel:        u8
    paragraphHasNumId:        bool
    paragraphHasNumLevel:     bool
    paragraphHasText:         bool
    paragraphHeadingSize:     u32
    sectionHasVisibleContent: bool
    inNumberProperties:       bool
    paragraphEndsSection:     bool
    sectionEndPending:        bool
    openListIds:              Array!{String}
    openListLevels:           Array!{u8}
    openListTags:             Array!{String}
    openListTypes:            Array!{String}
    openListMarkerPrefixes:   Array!{String}
    openListMarkerSuffixes:   Array!{String}
    openListMarkerStatics:    Array!{String}
    openListItemNumbers:      Array!{s32}
    closedListIds:            Array!{String}
    closedListLevels:         Array!{u8}
    closedListItemNumbers:    Array!{s32}
    resumeListIds:            Array!{String}
    resumeListLevels:         Array!{u8}
    resumeListTags:           Array!{String}
    resumeListItemNumbers:    Array!{s32}
    numberingLimited:         bool
    paragraphHasNumPr:        bool
    footnoteReferences:       Array!{String}
    footnoteReferenceTargets: Array!{String}
    footnoteReferenceAnchors: Array!{String}
    pageFootnoteIds:          Array!{String}
    pageFootnoteCursor:       u64
    renderedFootnoteIds:      Array!{String}
    pageBreakFootnoteCounts:  Array!{u64}
    footnoteReferenceSerial:  u64
    footnotesLimited:         bool
    endnoteReferences:        Array!{String}
    endnoteReferenceTargets:  Array!{String}
    endnoteReferenceAnchors:  Array!{String}
    endnoteReferenceSerial:   u64
    endnotesLimited:          bool
    commentReferences:        Array!{String}
    commentRangeStarts:       Array!{s32}
    commentRangeEnds:         Array!{s32}
    commentsLimited:          bool
    bookmarkNames:            Array!{String}
    bookmarkReferences:       Array!{String}
    hyperlinkOpen:            bool
    fieldDepth:               u32
    unendedFields:            Array!{u64}     // Where the fields that reach neither a separator nor an end begin.
    fieldInstruction:         [8] String
    fieldResult:              [8] bool     // The field has passed its separator, so the runs are its saved result.
    fieldLink:                [8] bool     // The saved result is a link to the field's bookmark.
    inInstruction:            bool
    sdtDepth:                 u32
    sdtPlaceholder:           [8] bool     // The content control shows its placeholder text.
    placeholderText:          u32          // Content-control placeholders that are open, whose text Word draws gray.
    showMarkup:               bool         // Draws the tracked changes; otherwise the text reads as if every change were accepted.
    authors:                  Array!{String}
    changeStack:              [8] u64     // The revisions whose containers are open: 1 + the change, or 0 for a mark.
    changeDepth:              u32
    changeSkip:               u32        // Elements left of the deleted content that an accepted reading leaves out.
    propertySkip:             u32        // Elements left of the record of old properties, which are not the current ones.
    runChange:                u64        // 1 + the change that altered the properties of the run being read.
    paragraphChange:          u64        // 1 + the change recorded on the paragraph mark.
    rowChange:                u64        // 1 + the change recorded on the table row being read.
    rowStart:                 u64        // Where the markup of the row being read starts.
    pendingMarks:             String     // Markers of the changes that the next paragraph end draws.
    runMarks:                 String     // Markers of the changes that the next run end draws.
    joinHold:                 String     // The text of a paragraph whose mark was deleted, joined to the next paragraph.
    joinHoldText:             bool
    plainSince:               bool     // Text outside any change came since the last change closed.
    equation:                 EquationReader
    alternateDepth:           u32
    alternateSkip:            u32
    alternateTaken:           [8] bool
    alternateImage:           [8] bool
}

// Markup Compatibility extension namespaces whose content this reader treats as the plain content it enhances.
private const UnderstoodExtensions: [9] string = ["w14", "w15", "wp14", "a14", "w16se", "w16cid", "wps", "wpg", "wpc"]

// Whether every namespace prefix of an `mc:Choice` `Requires` attribute names an extension that this reader reads.
private func understandsRequirements(requires: string)->bool
{
    var start = 0_u64
    while start < requires.count
    {
        while start < requires.count and requires[start] == ' '_u8
        {
            start += 1
        }

        var end = start
        while end < requires.count and requires[end] != ' '_u8
        {
            end += 1
        }

        if end > start
        {
            var known = false
            for name in UnderstoodExtensions where requires[start until end] == name
            {
                known = true
            }

            if not known
            {
                return false
            }
        }

        start = end
    }

    return true
}

// The kind of revision that a container (`mark` false) or a mark on a paragraph or row records, for an `ins`, `del`,
// `moveFrom` or `moveTo` element.
private func revisionKind(token: *const Package.Token, mark: bool, kind: *ChangeKind)->bool
{
    if token.isElement("ins")
    {
        deref kind = mark ? ChangeKind.ParagraphInserted : ChangeKind.Insertion
        return true
    }

    if token.isElement("moveTo")
    {
        deref kind = mark ? ChangeKind.ParagraphInserted : ChangeKind.MovedTo
        return true
    }

    if token.isElement("del")
    {
        deref kind = mark ? ChangeKind.ParagraphDeleted : ChangeKind.Deletion
        return true
    }

    if token.isElement("moveFrom")
    {
        deref kind = mark ? ChangeKind.ParagraphDeleted : ChangeKind.MovedFrom
        return true
    }

    return false
}

private impl Reader
{
    // `mc:AlternateContent` holds one object in several renditions. The first `mc:Choice` whose required
    // extensions are read stands for it, else the `mc:Fallback`; the other branches are not read.
    // Returns whether the token belongs to a branch that is skipped.
    mtd skipAlternateBranch(token: *const Package.Token)->bool
    {
        if .alternateSkip
        {
            if token.kind == .Start
            {
                if token.isElement("drawing") or token.isElement("pict") or token.isElement("object")
                {
                    .alternateImage[.alternateDepth - 1] = true
                }

                if not token.empty
                {
                    .alternateSkip += 1
                }
            }
            else if token.kind == .End
            {
                .alternateSkip -= 1
            }

            return true
        }

        if token.kind == .Start and token.isElement("AlternateContent") and not token.empty
        {
            .alternateDepth += 1
            if .alternateDepth <= 8
            {
                .alternateTaken[.alternateDepth - 1] = false
                .alternateImage[.alternateDepth - 1] = false
            }
        }
        else if token.kind == .Start and
                .alternateDepth and
                .alternateDepth <= 8 and
                not token.empty and
                (token.isElement("Choice") or token.isElement("Fallback"))
        {
            let level = .alternateDepth - 1
            if not .alternateTaken[level] and
               (token.isElement("Fallback") or understandsRequirements(token.attribute("Requires") orelse ""))
            {
                .alternateTaken[level] = true
            }
            else
            {
                .alternateSkip = 1
                return true
            }
        }
        else if token.kind == .End and token.isElement("AlternateContent") and .alternateDepth
        {
            // An object whose only renditions need unread extensions is still announced.
            let level = .alternateDepth - 1
            if level < 8 and not .alternateTaken[level] and .alternateImage[level]
            {
                .inImage = true
                .shape   = {}
                .finishImage(0)
            }

            .alternateDepth -= 1
        }

        return false
    }

    // The kind of change that a record of old properties stands for. A record of old character properties inside a
    // paragraph mark describes the paragraph.
    mtd propertyChangeKind(token: *const Package.Token, kind: *ChangeKind)->bool
    {
        if token.isElement("rPrChange")
        {
            deref kind = .inRun ? ChangeKind.RunFormat : ChangeKind.ParagraphFormat
            return true
        }

        if token.isElement("pPrChange") or token.isElement("numberingChange")
        {
            deref kind = .ParagraphFormat
            return true
        }

        if token.isElement("tblPrChange") or
           token.isElement("tblPrExChange") or
           token.isElement("tblGridChange") or
           token.isElement("trPrChange") or
           token.isElement("tcPrChange")
        {
            deref kind = .TableFormat
            return true
        }

        if token.isElement("sectPrChange")
        {
            deref kind = .SectionFormat
            return true
        }

        return false
    }

    // Records a revision and returns 1 + its position among the changes, or 0 when the list is full.
    mtd openChange(token: *const Package.Token, kind: ChangeKind)->u64
    {
        if .document.changes.count >= MaxChanges
        {
            .document.changesLimited = true
            return 0
        }

        let author = token.attribute("author") orelse ""
        var index  = .authors.count
        for name, position in .authors where name.toString() == author
        {
            index = position
            break
        }

        if index == .authors.count
        {
            .authors.add(String.from(author))
        }

        let paragraph = .inParagraph or .tableDepth ? .document.paragraphs + 1 : 0_u64
        .document.changes.add(Change{kind: kind,
                                     id: String.from(token.attribute("id") orelse ""),
                                     author: String.from(author),
                                     date: String.from(token.attribute("date") orelse ""),
                                     authorIndex: cast(u32, index),
                                     paragraph: paragraph,
                                     lastParagraph: paragraph,
                                     inTable: .tableDepth != 0})
        return .document.changes.count
    }

    // The innermost container of content whose revision is open, as 1 + its position, else 0.
    mtd const activeChange()->u64
    {
        var depth = Math.min(cast(u64, .changeDepth), .changeStack.count)
        while depth
        {
            depth -= 1
            if .changeStack[depth]
            {
                return .changeStack[depth]
            }
        }

        return 0
    }

    mtd noteChangeText(text: string)
    {
        let active = .activeChange()
        if active
        {
            .document.changes[active - 1].addText(text)
            .document.changes[active - 1].lastParagraph = .document.paragraphs + 1
        }
        else if not .runChange
        {
            .plainSince = true
        }

        if .runChange and .runChange != active
        {
            .document.changes[.runChange - 1].addText(text)
        }
    }

    // The marker that a change leaves in the text: an anchor that its list entry links to, and a number that links to it.
    mtd changeMarker(change: u64)->String
    {
        let color = .document.changes[change - 1].color()
        return Format.toString("<a id=\"%\"></a><sup class=\"docx-change-mark\" style=\"color:#%\"><a href=\"#docx-change-entry-%\">%</a></sup>",
                               changeAnchor(change - 1),
                               color,
                               change,
                               change)
    }

    // The mark of a paragraph whose paragraph mark was inserted or deleted: a pilcrow in the author's colour.
    mtd paragraphMark(change: u64)->String
    {
        let item = ref .document.changes[change - 1]
        var mark: String
        mark += Format.toString("<a id=\"%\"></a><span style=\"color:#%\">", changeAnchor(change - 1), item.color())
        mark += item.removes() ? "<s>¶</s>" : "<u>¶</u>"
        mark += "</span>"
        return mark
    }

    // Reads the revision marks of an element: containers of inserted, deleted and moved content, marks on paragraphs
    // and table rows, and records of old properties. Returns whether the token is consumed.
    mtd trackChangeToken(token: *const Package.Token)->bool
    {
        if not .inBody
        {
            return false
        }

        // Old properties are not the current ones: they never reach the formatting of the text.
        if .propertySkip
        {
            if token.kind == .Start and not token.empty
            {
                .propertySkip += 1
            }
            else if token.kind == .End
            {
                .propertySkip -= 1
            }

            return true
        }

        // An accepted reading leaves out what a deletion or a move took away.
        if .changeSkip
        {
            if token.kind == .Start and not token.empty
            {
                .changeSkip += 1
            }
            else if token.kind == .End
            {
                .changeSkip -= 1
                if not .changeSkip
                {
                    .closeChange()
                }
            }

            return true
        }

        var kind: ChangeKind
        if token.kind == .Start
        {
            if .propertyChangeKind(token, ref kind)
            {
                let change = .openChange(token, kind)
                if change and .showMarkup
                {
                    if kind == .RunFormat
                    {
                        .runChange = change
                        .runMarks  += .changeMarker(change)
                    }
                    else
                    {
                        .pendingMarks += .changeMarker(change)
                    }
                }

                if not token.empty
                {
                    .propertySkip = 1
                }

                return true
            }

            if .inParagraphProperties
            {
                // A revision inside the numbering properties records a change of the list, not of the paragraph mark.
                if not .inNumberProperties and revisionKind(token, true, ref kind)
                {
                    .paragraphChange = .openChange(token, kind)
                    if not token.empty
                    {
                        .pushChange(0)
                    }

                    return true
                }

                return false
            }

            if .tableDepth and .tableDepth <= 8 and .tablePaint[.tableDepth - 1].rowProperties
            {
                if revisionKind(token, true, ref kind)
                {
                    let rowKind = kind == .ParagraphDeleted ? ChangeKind.RowDeleted : ChangeKind.RowInserted
                    .rowChange = .openChange(token, rowKind)
                    if .rowChange and .showMarkup and .tableDepth == 1
                    {
                        .sectionHtml.insert(.rowStart + 3, Format.toString(" style=\"background-color:#%\"", RowChangeTint))
                    }

                    if not token.empty
                    {
                        .pushChange(0)
                    }

                    return true
                }

                return false
            }

            if .inParagraph and not .inRun
            {
                if revisionKind(token, false, ref kind)
                {
                    let change = .openChange(token, kind)
                    if token.empty
                    {
                        return true
                    }

                    .pushChange(change)
                    if change and not .showMarkup and .document.changes[change - 1].removes()
                    {
                        .changeSkip = 1
                    }
                    else if change and .showMarkup
                    {
                        .paragraph += Format.toString("<a id=\"%\"></a>", changeAnchor(change - 1))
                    }

                    return true
                }
            }
        }
        else if token.kind == .End and .changeDepth and revisionKind(token, false, ref kind)
        {
            .closeChange()
            return true
        }

        return false
    }

    mtd pushChange(change: u64)
    {
        if .changeDepth < .changeStack.count
        {
            .changeStack[.changeDepth] = change
        }

        .changeDepth += 1
    }

    mtd closeChange()
    {
        if .changeDepth
        {
            .changeDepth -= 1
            .plainSince  = false
        }
    }

    // Gives the text of a run the markup of its revision: insertions underlined and deletions struck out in the colour of
    // their author, moved text in green, and text whose properties changed in bold.
    mtd markRun(format: *RunFormat)
    {
        if not .showMarkup
        {
            return
        }

        let active = .activeChange()
        if active
        {
            let change = ref .document.changes[active - 1]
            format.color = String.from(change.color())
            if change.removes()
            {
                format.strike = .On
            }
            else
            {
                format.underline      = .On
                format.underlineStyle = "single"
            }
        }

        if .runChange
        {
            format.color = String.from(.document.changes[.runChange - 1].color())
            format.bold  = .On
        }
    }

    internal mtd readBodyToken(token: *const Package.Token)
    {
        if .skipAlternateBranch(token)
        {
            return
        }

        if .equation.active()
        {
            .readEquationToken(token)
            return
        }

        if .trackChangeToken(token)
        {
            return
        }

        if .inParagraph and
           not .inParagraphProperties and
           not .inRunProperties and
           not .inImage and
           not .skipMergedCell and
           opensEquation(token)
        {
            .directRun = {}
            .runChange = 0
            .characterId.clear()
            .equation.begin(token)
            return
        }

        if .inImage and not .textPreview and .readShapeToken(token)
        {
            return
        }

        if token.kind == .Start
        {
            if .textPreview and
               (token.isElement("footnoteReference") or
                token.isElement("endnoteReference") or
                token.isElement("commentReference"))
            {
                return
            }

            .start(token)
        }
        else if token.kind == .End
        {
            .end(token)
        }
        else if .inBody and .inInstruction
        {
            if .fieldDepth and .fieldDepth <= 8
            {
                let field = .fieldDepth - 1
                if not .fieldResult[field] and .fieldInstruction[field].count < 512
                {
                    .fieldInstruction[field] += token.text
                }
            }
        }
        else if .inBody and .inText and not .inFieldInstruction()
        {
            if Latin1.trim(token.text).count != 0
            {
                .paragraphHasText = true
                .noteChangeText(token.text)
            }

            if .inRun
            {
                Package.appendHtmlEscaped(ref .run, token.text)
            }
            else
            {
                Package.appendHtmlEscaped(ref .paragraph, token.text)
            }
        }
    }

    mtd readSectionType(token: *const Package.Token)
    {
        .sectionBreak = token.attribute("val") orelse "nextPage"
        if .sectionBreak != "nextPage" and
           .sectionBreak != "continuous" and
           .sectionBreak != "evenPage" and
           .sectionBreak != "oddPage"
        {
            .document.sectionLayoutSimplified = true
            .sectionBreak = "nextPage"
        }

        .currentSectionRefs.pageParity = .sectionBreak == "oddPage" ? .Odd :
                                         .sectionBreak == "evenPage" ? .Even : .Any
    }

    mtd readPageNumbering(token: *const Package.Token)
    {
        let rawStart = token.attribute("start") orelse ""
        if rawStart.count
        {
            var startError: Swag.Error
            let start = catch StrConv.toU64(rawStart) into startError orelse 0
            if startError.value() != null or start == 0 or start > 1000000
            {
                .document.sectionLayoutSimplified = true
            }
            else
            {
                .currentSectionRefs.pageNumberStart    = start
                .currentSectionRefs.hasPageNumberStart = true
            }
        }

        let format = token.attribute("fmt") orelse "decimal"
        if format != "decimal"
        {
            .document.sectionLayoutSimplified = true
        }
    }

    mtd startStyledTableRow()
    {
        if not .tableDepth or .tableDepth > 8
        {
            return
        }

        let table = ref .tablePaint[.tableDepth - 1]
        if not table.ready
        {
            let id = table.styleId.count ? table.styleId : .styles.defaultTableId
            if id.count
            {
                if let style = .styles.lookup(id, .Table)
                {
                    table.resolved  = style.table
                    table.paragraph = style.paragraph
                    .document.stylesSimplified = .document.stylesSimplified or style.limited
                }
                else
                {
                    .document.stylesSimplified = true
                }
            }

            table.resolved.overlay(ref table.reader.paint)
            .document.stylesSimplified = .document.stylesSimplified or table.resolved.limited

            // A table without a width of its own is as wide as the columns Word saved for it, up to its container.
            if not table.widthSet and table.gridTwips
            {
                let numbers: Globalization.NumberFormatInfo
                table.widthPx  = cast(f64, table.gridTwips) / 15
                table.widthCss += Format.toString("width:%px;", numbers.format(table.widthPx, 2))
                table.widthCss += "max-width:100%;"
            }

            table.widthCss += table.align
            if table.widthCss.count
            {
                .sectionHtml.insert(table.tagCloseAt, Format.toString(" style=\"%\"", table.widthCss))
            }

            table.ready = true
        }

        table.rows         += 1
        table.rowIndex     += 1
        table.rowCellIndex = 0
        table.rightCarry   = {}
        for column in 63
        {
            table.aboveCarry[column] = table.nextCarry[column]
            table.nextCarry[column]  = {}
        }

        table.rowBand      = .None
        table.rowQualified = false
        table.rowHeight    = 0
        table.rowHeader    = false
    }

    mtd reopenStyledTable()
    {
        let table = ref .tablePaint[0]
        .sectionHtml        += table.widthCss.count ? Format.toString("<table style=\"%\">", table.widthCss) : String.from("<table>")
        .sectionHtml        += table.headerRows
        table.rows          = 0
        table.mirrorFrom    = 0
        table.resumeNextRow = false
        for column in 63
        {
            .activeMergeRows[column]  = 0
            .activeMergeSpans[column] = 0
        }
    }

    mtd captureTableHeaders(end: u64)
    {
        let table = ref .tablePaint[0]
        if table.headerOpen and end > table.headerStart
        {
            if end - table.headerStart <= 128 * 1024
            {
                table.headerRows = .sectionHtml[table.headerStart until end]

                // Repeated rows can link to the original document, but only the original owns its anchors.
                table.headerRows.replace(" id=\"", " data-docx-repeat-id=\"")
            }
            else
            {
                .document.sectionLayoutSimplified = true
            }
        }

        table.headerOpen   = false
        table.headerClosed = true
    }

    mtd closeTablePage(noteEnd: u64)
    {
        .sectionHtml += "</table>"
        if .tablePaint[0].bidi
        {
            .mirrorTable(.tablePaint[0].mirrorFrom)
        }

        .flushSectionWithFootnotes(noteEnd - .pageFootnoteCursor, true)
        .document.html += "<hr>"
    }

    mtd startPageBeforeTableRow(noteEnd: u64)
    {
        let table = ref .tablePaint[0]
        if table.rows == 1 and not table.mirrorFrom
        {
            return
        }

        let oldRowStart = .rowStart
        let rowPrefix   = String.from(.sectionHtml[oldRowStart to])
        let firstHeader = table.headerOpen and table.headerStart == oldRowStart
        .sectionHtml.remove(oldRowStart, rowPrefix.count)
        if table.rows == 1
        {
            // The whole table starts on the next page, so discard the opening tag on this one.
            .sectionHtml.remove(table.mirrorFrom, .sectionHtml.count - table.mirrorFrom)
            .flushSectionWithFootnotes(noteEnd - .pageFootnoteCursor, true)
            .document.html += "<hr>"
        }
        else
        {
            if table.headerOpen and not firstHeader
            {
                .captureTableHeaders(oldRowStart)
            }

            .closeTablePage(noteEnd)
        }

        .reopenStyledTable()
        .rowStart    = .sectionHtml.count
        .sectionHtml += rowPrefix
        table.rows   = 1
        if firstHeader
        {
            table.headerStart = .rowStart
        }

        for column in 63 where .nextMergeRows[column]
        {
            if .nextMergeRows[column] >= oldRowStart
            {
                .nextMergeRows[column] = .rowStart + (.nextMergeRows[column] - oldRowStart)
            }
            else
            {
                .nextMergeRows[column]          = 0
                .nextMergeSpans[column]         = 0
                .document.tableMergesSimplified = true
            }
        }
    }

    // The left and right sides of a cell, its borders and its padding, change places when its table is mirrored.
    mtd mirroredCell(cell: string)->String
    {
        var result = String.from(cell)
        let close  = Utf8.indexOf(cell, ">")
        if close == Swag.U64.Max
        {
            return result
        }

        var tag = String.from(cell[0 until close])
        tag.replace("border-left:", "border-@@:")
        tag.replace("border-right:", "border-left:")
        tag.replace("border-@@:", "border-right:")
        let at = Utf8.indexOf(tag, "padding:")
        if at != Swag.U64.Max
        {
            let valuesAt  = at + 8
            let valuesEnd = valuesAt + Utf8.indexOf(tag[valuesAt to], ";")
            let values    = tag[valuesAt until valuesEnd]
            let first     = Utf8.indexOf(values, " ")
            let second    = first == Swag.U64.Max ? Swag.U64.Max : first + 1 + Utf8.indexOf(values[first + 1 to], " ")
            let third     = second == Swag.U64.Max ? Swag.U64.Max : second + 1 + Utf8.indexOf(values[second + 1 to], " ")
            if third != Swag.U64.Max
            {
                var swapped = String.from(tag[0 until valuesAt])
                swapped += values[0 until first]
                swapped += " "
                swapped += values[third + 1 to]
                swapped += " "
                swapped += values[second + 1 until third]
                swapped += " "
                swapped += values[first + 1 until second]
                swapped += tag[valuesEnd to]
                tag     = swapped
            }
        }

        result = tag
        result += cell[close to]
        return result
    }

    // Writer mirrors a right-to-left table: the cells of every row keep their widths and spans but run from the
    // right edge. The HTML table lays its cells out from the left, so each row of the table is written reversed.
    mtd mirrorTable(from: u64)
    {
        let html      = .sectionHtml.toString()
        var result    = String.from(html[0 until from])
        var cells: Array!{u64}
        var tables    = 0
        var rowBody   = 0_u64
        var cellStart = 0_u64
        var copied    = from
        var at        = from
        while at < html.count
        {
            if html[at] != '<'_u8
            {
                at += 1
                continue
            }

            let rest = html[at to]
            if Utf8.startsWith(rest, "<table")
            {
                tables += 1
            }
            else if Utf8.startsWith(rest, "</table>")
            {
                tables -= 1
            }
            else if tables == 1
            {
                if Utf8.startsWith(rest, "<tr>")
                {
                    rowBody = at + 4
                    cells.clear()
                }
                else if Utf8.startsWith(rest, "<td")
                {
                    cellStart = at
                }
                else if Utf8.startsWith(rest, "</td>")
                {
                    cells.add(cellStart)
                    cells.add(at + 5)
                }
                else if Utf8.startsWith(rest, "</tr>") and
                        cells.count and
                        cells[0] == rowBody and
                        cells[cells.count - 1] == at
                {
                    result += html[copied until rowBody]
                    var index = cells.count
                    while index
                    {
                        index  -= 2
                        result += .mirroredCell(html[cells[index] until cells[index + 1]])
                    }

                    copied = at
                }
            }

            at += 1
        }

        result       += html[copied to]
        .sectionHtml = result
    }

    mtd closeCellTag()
    {
        if not .cellTagOpen
        {
            return
        }

        if .cellVerticalMerge == 2
        {
            if .tableDepth and .tableDepth <= 8
            {
                // The cell after a continued cell shares its edge with the merged cell above, not with the cell before.
                let last = cast(u64, .cellColumn) + cast(u64, .cellColumnSpan) - 1
                .tablePaint[.tableDepth - 1].rightCarry = last < 63 ? .tablePaint[.tableDepth - 1].mergeCarry[last] : TableEdgeCarry{}
            }

            let firstColumn = cast(u32, .cellColumn)
            let columnEnd   = firstColumn + cast(u32, .cellColumnSpan)
            if .tableDepth == 1 and
               .cellColumnSpan and
               columnEnd <= 63 and
               .activeMergeRows[firstColumn]
            {
                let origin  = .activeMergeRows[firstColumn]
                let oldSpan = .activeMergeSpans[firstColumn]
                var valid   = true
                for column in firstColumn until columnEnd
                {
                    if .activeMergeRows[column] != origin or .activeMergeSpans[column] != oldSpan
                    {
                        valid = false
                    }
                }

                if valid
                {
                    let span        = oldSpan + 1
                    let start       = .cellTagOffset
                    let digitOffset = origin + 13
                    .sectionHtml.remove(start, .sectionHtml.count - start)
                    let oldDigits = Format.toString("%", oldSpan).count
                    let newDigits = Format.toString("%", span)
                    .sectionHtml.remove(digitOffset, oldDigits)
                    .sectionHtml.insert(digitOffset, newDigits)
                    let offsetChange = newDigits.count - oldDigits
                    .rowStart += offsetChange
                    for index in 63
                    {
                        if .activeMergeRows[index] > digitOffset
                        {
                            .activeMergeRows[index] += offsetChange
                        }

                        if .nextMergeRows[index] > digitOffset
                        {
                            .nextMergeRows[index] += offsetChange
                        }
                    }

                    for column in firstColumn until columnEnd
                    {
                        .nextMergeRows[column]  = origin
                        .nextMergeSpans[column] = span
                    }

                    .cellTagOpen    = false
                    .skipMergedCell = true
                    if .tableDepth and .tableDepth <= 8
                    {
                        .tableRowColumns[.tableDepth - 1] += .cellColumnSpan
                    }

                    return
                }
            }

            .document.tableMergesSimplified = true
        }
        else if .cellVerticalMerge == 1
        {
            let firstColumn = cast(u32, .cellColumn)
            let columnEnd   = firstColumn + cast(u32, .cellColumnSpan)
            if .tableDepth == 1 and .cellColumnSpan and columnEnd <= 63
            {
                .sectionHtml.insert(.cellTagOffset + 3, " rowspan=\"1\"")
                for column in firstColumn until columnEnd
                {
                    .nextMergeRows[column]  = .cellTagOffset
                    .nextMergeSpans[column] = 1
                }
            }
            else
            {
                .document.tableMergesSimplified = true
            }
        }
        else if .cellVerticalMerge == 3
        {
            .document.tableMergesSimplified = true
        }

        if .tableDepth and .tableDepth <= 8
        {
            let table       = ref .tablePaint[.tableDepth - 1]
            var rows        = 0_u64
            var cells       = 0_u64
            var deferRight  = false
            var deferBottom = false
            var lastRow     = false
            var lastCell    = false
            var merged      = false
            var rowTop      = 0_s32
            var rowColumns  = 0_u64
            if table.ordinal < .tableShapes.count
            {
                let shape = ref .tableShapes[table.ordinal]
                rows = shape.rows.count
                if table.rowIndex and table.rowIndex <= rows
                {
                    let row = ref shape.rows[table.rowIndex - 1]
                    cells  = row.cells.count
                    rowTop = row.topMargin
                    for shape in row.cells
                    {
                        rowColumns += shape.span
                    }

                    if .cellIndex < cells
                    {
                        deferRight  = row.cells[.cellIndex].deferRight
                        deferBottom = row.cells[.cellIndex].deferBottom
                        lastRow     = row.cells[.cellIndex].lastRow
                        lastCell    = row.cells[.cellIndex].lastCell
                        merged      = row.cells[.cellIndex].merged
                    }
                }
            }

            let position = table.resolved.cellPosition(table.look,
                                                       table.rowIndex - 1,
                                                       rows,
                                                       .cellColumn,
                                                       .cellIndex,
                                                       cells,
                                                       table.rowBand,
                                                       table.rowQualified)
            .cellRuns[.tableDepth - 1] = table.resolved.cellRun(position)
            let above = .cellColumn < 63 ? table.aboveCarry[.cellColumn] : TableEdgeCarry{}
            let edges = table.resolved.appendCellCss(ref .cellStyle,
                                                     ref .cellPaint.paint,
                                                     table.rows > 1,
                                                     .cellColumn > 0,
                                                     position,
                                                     table.rightCarry,
                                                     above,
                                                     deferRight,
                                                     deferBottom,
                                                     lastRow,
                                                     lastCell,
                                                     merged)

            // Each side of the padding is the cell's margin, else the table's, else Writer's default.
            let padding: [4] f32 = [table.resolved.cellPadding(ref .cellPaint.paint, 0),
                                    table.resolved.cellPadding(ref .cellPaint.paint, 1),
                                    table.resolved.cellPadding(ref .cellPaint.paint, 2),
                                    table.resolved.cellPadding(ref .cellPaint.paint, 3)]

            // Every cell of a row takes the largest top margin that one of its cells declares, as in Writer.
            let top  = Math.max(padding[0], cast(f32, rowTop) / 15)
            let padX = cast(f64, padding[1] + padding[3])
            let padY = cast(f64, top + padding[2])
            let numbers: Globalization.NumberFormatInfo
            if top != 0 or padding[1] != 7.2_f32 or padding[2] != 0 or padding[3] != 7.2_f32
            {
                // The document's stylesheet carries Writer's default; only another padding is written on the cell.
                .cellStyle += Format.toString("padding:%px %px %px %px;",
                                              numbers.format(cast(f64, top), 2),
                                              numbers.format(cast(f64, padding[3]), 2),
                                              numbers.format(cast(f64, padding[2]), 2),
                                              numbers.format(cast(f64, padding[1]), 2))
            }

            // Writer lays a table out on its saved grid, whatever the cells prefer, and fits the grid to a table
            // that has a width. Cells fall back to their own widths where the grid does not cover them.
            var cellPx = table.gridWidth(cast(u64, .cellColumn), cast(u64, .cellColumnSpan))
            if not cellPx
            {
                cellPx = cast(f64, .cellWidthTwips) / 15
                if .cellWidthPct
                {
                    // Writer ignores the percentages of a table without a grid and shares its width equally between
                    // the columns of the row. A table without a width of its own takes the width of the text.
                    let basis = table.widthPx > 0 ? table.widthPx : (table.widthSet ? 0.0 : .textWidthPx())
                    cellPx = rowColumns ? basis * cast(f64, .cellColumnSpan) / cast(f64, rowColumns) : 0.0
                    if not cellPx
                    {
                        .document.stylesSimplified = true
                    }
                }
            }

            if cellPx > 0
            {
                // The reading canvas adds the padding and the painted borders to a cell's width.
                .cellStyle += Format.toString("width:%px;", numbers.format(Math.max(cellPx - padX - cast(f64, edges.borderX), 0), 2))
            }

            table.rightCarry = edges.right
            if .cellVerticalMerge == 1
            {
                for column in .cellColumn until Math.min(cast(u64, .cellColumn) + cast(u64, .cellColumnSpan), 63)
                {
                    table.mergeCarry[column] = edges.right
                }
            }

            if deferBottom
            {
                table.nextCarry[.cellColumn] = edges.bottom
            }

            if table.rowHeight
            {
                // The reading canvas adds the padding to a cell's height.
                .cellStyle += Format.toString("min-height:%px;", numbers.format(Math.max(cast(f64, table.rowHeight) / 15 - padY, 0), 2))
            }

            .document.stylesSimplified = .document.stylesSimplified or .cellPaint.paint.limited
        }
        else if .cellWidthTwips or .cellWidthPct
        {
            // Without a table to measure it, a percentage is left to the canvas.
            let numbers: Globalization.NumberFormatInfo
            if .cellWidthPct
            {
                .document.stylesSimplified = true
            }
            else
            {
                .cellStyle += Format.toString("width:%px;", numbers.format(cast(f64, .cellWidthTwips) / 15, 2))
            }
        }

        if not .cellStyle.isEmpty()
        {
            .sectionHtml += " style=\""
            Package.appendHtmlEscaped(ref .sectionHtml, .cellStyle.toString())
            .sectionHtml += "\""
        }

        .sectionHtml += ">"
        .cellTagOpen = false
        if .tableDepth and .tableDepth <= 8
        {
            .tableRowColumns[.tableDepth - 1] += .cellColumnSpan
        }
    }

    // The width of the text area of the section being read in pixels, or zero when its page is not declared.
    mtd const textWidthPx()->f64
    {
        let layout = .sectionIndex < .sectionLayouts.count ? .sectionLayouts[.sectionIndex] : .sectionLayout
        if layout.width <= 0
        {
            return 0
        }

        let left  = layout.marginMask & 8 ? layout.marginLeft : 1440
        let right = layout.marginMask & 2 ? layout.marginRight : 1440
        return cast(f64, Math.max(layout.width - left - right, 0)) / 15
    }

    mtd flushSection() => .flushSectionWithFootnotes(.pageFootnoteIds.count - .pageFootnoteCursor)

    mtd const footnoteNumber(id: string)->u64
    {
        for reference, index in .footnoteReferences
        {
            if Utf8.compare(reference.toString(), id) == 0
            {
                return index + 1
            }
        }

        return 0
    }

    mtd flushSectionWithFootnotes(noteCount: u64, keepSectionEnd = false)
    {
        .closeLists()
        .lastBlock = {}
        let freshNotes = .collectPageFootnotes(noteCount)
        if not .footnoteContinuation.parts.isEmpty() and
           not .footnoteContinuation.matches(ref .sectionLayout, .document.usePaperColors)
        {
            .drainFootnoteContinuation()
            if .sectionHtml.count or freshNotes.count
            {
                .document.html += "<hr>"
            }
        }

        if .sectionHtml.count or freshNotes.count or not .footnoteContinuation.parts.isEmpty()
        {
            .recordBodyBlock()
            .writeFootnoteRegion(freshNotes.toSlice(), keepSectionEnd)
        }

        .document.pageWidth    = .sectionLayout.width
        .document.pageHeight   = .sectionLayout.height
        .document.marginTop    = .sectionLayout.marginTop
        .document.marginRight  = .sectionLayout.marginRight
        .document.marginBottom = .sectionLayout.marginBottom
        .document.marginLeft   = .sectionLayout.marginLeft
        .document.marginMask   = .sectionLayout.marginMask
        .sectionHtml.clear()
        .bodyBlockEnds.clear()
        .sectionHasVisibleContent = false
        if .paragraphEndsSection and .sectionBreak != "continuous" and not keepSectionEnd
        {
            .document.html += "<hr>"
        }

        if not keepSectionEnd
        {
            .sectionBreak         = "nextPage"
            .paragraphEndsSection = false
        }
    }

    mtd writeFootnoteRegion(freshNotes: [..] const PageFootnote, carryPastBreak: bool)
    {
        var notes = .footnoteContinuation.notes
        for ref note in freshNotes
        {
            notes.add(deref note)
        }

        var plan = planFootnotePages(.sectionHtml,
                                     .bodyBlockEnds.toSlice(),
                                     notes.toSlice(),
                                     ref .sectionLayout,
                                     .document.usePaperColors,
                                     .footnotes.continuationRule(),
                                     ref .footnoteContinuation,
                                     carryPastBreak)
        if plan.pages.isEmpty()
        {
            if not .footnoteContinuation.parts.isEmpty()
            {
                .drainFootnoteContinuation()
                if .sectionHtml.count or freshNotes.count
                {
                    .document.html += "<hr>"
                }
            }

            var footnotes: String
            for ref note in freshNotes
            {
                if footnotes.isEmpty()
                {
                    footnotes += "<aside class=\"docx-footnotes\"><hr>"
                }

                footnotes += Format.toString("<div id=\"docx-footnote-%\">%</div>", note.id, note.html)
            }

            if footnotes.count
            {
                footnotes += "</aside>"
            }

            if .sectionHtml.count or footnotes.count
            {
                .writeReadingPage(.sectionHtml, footnotes)
            }

            return
        }

        .writeFootnotePages(.sectionHtml, notes.toSlice(), ref plan)
        .footnoteContinuation = {}
        let next = plan.pages.back().noteEnd
        if next < plan.parts.count
        {
            let firstNote = plan.parts[next].note
            .footnoteContinuation.layout = .sectionLayout
            .footnoteContinuation.paper  = .document.usePaperColors
            .footnoteContinuation.rules  = plan.rules
            for index in firstNote until notes.count
            {
                .footnoteContinuation.notes.add(#move notes[index])
            }

            for index in next until plan.parts.count
            {
                plan.parts[index].note -= firstNote
                .footnoteContinuation.parts.add(#move plan.parts[index])
                .footnoteContinuation.heights.add(plan.heights[index])
            }
        }
    }

    mtd writeFootnotePages(body: string, notes: [..] const PageFootnote, plan: *const FootnotePagePlan)
    {
        let separator = .footnotes.continuationRule()
        for page, index in plan.pages
        {
            if index
            {
                .document.html += "<hr>"
            }

            let footnotes = page.noteStart < page.noteEnd ?
                            renderPageFootnotes(notes, plan.parts[page.noteStart until page.noteEnd], separator) : String{}
            .writeReadingPage(body[page.bodyStart until page.bodyEnd], footnotes)
        }

        .document.footnotesSimplified = .document.footnotesSimplified or plan.oversized
    }

    mtd drainFootnoteContinuation()
    {
        let layout = .sectionLayout
        .sectionLayout = .footnoteContinuation.layout
        let plan = .footnoteContinuation.drain()
        .writeFootnotePages("", .footnoteContinuation.notes.toSlice(), ref plan)
        .footnoteContinuation = {}
        .sectionLayout        = layout
    }

    mtd writeReadingPage(body, footnotes: string)
    {
        .pageIndex        += 1
        .sectionPageIndex += 1
        let pageStyle = .sectionLayout.css(true)
        .document.html += ReadingPageOpen
        .document.html += " style=\"position:relative;"
        Package.appendHtmlEscaped(ref .document.html, pageStyle)
        .document.html += "\">"
        .document.html += Format.toString("<!--swagscope:docx-header:%:%:%-->", .sectionIndex, .sectionPageIndex, .pageIndex)
        .document.html += "<div class=\"docx-page-body\" style=\"width:100%;box-sizing:border-box;flex:1 0 auto;\">"
        if Utf8.contains(body, "{{SWAGSCOPE_MARGIN_TOP}}")
        {
            var positioned = String.from(body)
            let numbers: Globalization.NumberFormatInfo
            let top        = .sectionLayout.marginMask & 1 ? .sectionLayout.marginTop : 1440
            positioned.replace("{{SWAGSCOPE_MARGIN_TOP}}", Format.toString("%px", numbers.format(cast(f64, top) / 15, 2)))
            .document.html += positioned
        }
        else
        {
            .document.html += body
        }

        // A page holds the drawings that its text runs beside.
        .document.html += Utf8.contains(body, "float:") ? "<div style=\"clear:both;\"></div></div>" : "</div>"
        .document.html += footnotes
        .document.html += Format.toString("<!--swagscope:docx-footer:%:%:%-->", .sectionIndex, .sectionPageIndex, .pageIndex)
        .document.html += "</div>"
    }

    mtd collectPageFootnotes(noteCount: u64)->Array!{PageFootnote}
    {
        var result: #returntype
        let count = Math.min(noteCount, .pageFootnoteIds.count - .pageFootnoteCursor)
        for index in 0 until count
        {
            discard index
            let id = .pageFootnoteIds[.pageFootnoteCursor]
            .pageFootnoteCursor += 1

            var rendered = false
            for existing in .renderedFootnoteIds where Utf8.compare(existing.toString(), id.toString()) == 0
            {
                rendered = true
            }

            if rendered
            {
                continue
            }

            let note = .footnotes.lookup(id.toString())
            if not note.found
            {
                .document.footnotesSimplified = true
                continue
            }

            .renderedFootnoteIds.add(id)
            if note.limited or .footnotesLimited
            {
                .document.footnotesSimplified = true
            }

            var noteHtml: String
            let number        = .footnoteNumber(id.toString())
            let displayNumber = number ? Format.toString("%", number) : id
            let paragraphAt   = Utf8.indexOf(note.html.toString(), "<p")
            let tagEndOffset  = paragraphAt == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(note.html[paragraphAt to], ">")
            if tagEndOffset == Swag.U64.Max
            {
                noteHtml += "<sup>"
                Package.appendHtmlEscaped(ref noteHtml, displayNumber.toString())
                noteHtml += "</sup>&nbsp;"
                noteHtml += note.html
            }
            else
            {
                let tagEnd = paragraphAt + tagEndOffset
                noteHtml += note.html[0 until tagEnd + 1]
                noteHtml += "<sup>"
                Package.appendHtmlEscaped(ref noteHtml, displayNumber.toString())
                noteHtml += "</sup>&nbsp;"
                noteHtml += note.html[tagEnd + 1 to]
            }

            let lastParagraphClose = Utf8.lastIndexOf(noteHtml.toString(), "</p>")
            let returnPlaceholder  = Format.toString("<!--swagscope:docx-footnote-returns:%-->", id)
            if lastParagraphClose == Swag.U64.Max
            {
                noteHtml += returnPlaceholder
            }
            else
            {
                noteHtml.insert(lastParagraphClose, returnPlaceholder)
            }

            result.add({id, #move noteHtml})
        }

        return result
    }

    // Writes the links that lead from each note back to its references, which are known once the body is read.
    internal mtd resolveFootnoteReturns()
    {
        if .footnoteReferences.isEmpty()
        {
            return
        }

        var returns: HashTable!{String, String}
        for id in .footnoteReferences
        {
            var markup: String
            var returnNumber = 0_u32
            for target, index in .footnoteReferenceTargets
            {
                if Utf8.compare(target.toString(), id.toString()) != 0
                {
                    continue
                }

                returnNumber += 1
                let returnText = Format.toString(texts().ui_FootnoteReturn, returnNumber)
                markup += Format.toString("<sup style=\"font-size:8pt;margin-left:4px;\"><a href=\"#%\" title=\"%\" aria-label=\"%\">&#8617;</a></sup>",
                                          .footnoteReferenceAnchors[index],
                                          returnText,
                                          returnText)
            }

            returns.add(id, markup)
        }

        const Marker = "<!--swagscope:docx-footnote-returns:"
        let source = .document.html.toString()
        var at     = Utf8.indexOf(source, Marker)
        if at == Swag.U64.Max
        {
            return
        }

        var result: String
        result.reserve(source.count + source.count / 16)
        var copied = 0_u64
        while at != Swag.U64.Max
        {
            let start = at + Marker.count
            let close = Utf8.indexOf(source, "-->", start)
            if close == Swag.U64.Max
            {
                break
            }

            if let markup = returns.tryFind(String.from(source[start until close]))
            {
                result.append(source[copied until at])
                result.append(markup.value)
                copied = close + 3
            }

            at = Utf8.indexOf(source, Marker, start)
        }

        result.append(source[copied to])
        .document.html = #move result
    }

    mtd appendInline(value: string)
    {
        if .inRun
        {
            .run += value
        }
        else
        {
            .paragraph += value
        }
    }

    mtd appendPageBreak()
    {
        if .textBoxDepth
        {
            return
        }

        if .inRun and (.run.count or .runMarks.count)
        {
            .appendRunFragment()
        }

        .pageBreakFootnoteCounts.add(.pageFootnoteIds.count)
        .paragraph += PageBreakMarker
    }

    // A tab to the center or the right end of the text, whatever the tab stops say.
    mtd readMarginTab(token: *const Package.Token)
    {
        let alignment = token.attribute("alignment") orelse "left"
        let width     = .textWidthPx()
        if alignment == "left" or width <= 0 or .tableDepth or .textBoxDepth
        {
            .document.stylesSimplified = .document.stylesSimplified or alignment != "left"
        }
        else
        {
            .prepareParagraph()
            let full = cast(s32, Math.round(width * 15))
            var stop = TabStop{alignment == "center" ? full / 2 : full, alignment, token.attribute("leader") orelse "none"}
            .paragraphFormat.setTabStop(ref stop)
        }

        .appendInline(ParagraphTabMarker)
    }

    mtd readFootnoteReference(token: *const Package.Token)
    {
        let rawId     = token.attribute("id") orelse ""
        var idError: Swag.Error
        let numericId = catch StrConv.toS32(rawId) into idError orelse 0
        if rawId.count == 0 or idError.value() != null or numericId <= 0
        {
            .appendInline(texts().ui_FootnoteOmitted)
            .document.footnotesSimplified = true
            return
        }

        let id   = Format.toString("%", numericId)
        let note = .footnotes.lookup(id.toString())
        if not note.found
        {
            .appendInline("<sup>")
            .appendInline(id.toString())
            .appendInline("</sup>")
            .appendInline(texts().ui_FootnoteOmitted)
            .document.footnotesSimplified = true
            return
        }

        if note.limited or .footnotesLimited
        {
            .document.footnotesSimplified = true
        }

        var pageKnown = false
        for index in .pageFootnoteCursor until .pageFootnoteIds.count
        {
            if Utf8.compare(.pageFootnoteIds[index].toString(), id.toString()) == 0
            {
                pageKnown = true
            }
        }

        if not pageKnown
        {
            .pageFootnoteIds.add(id)
        }

        var known = false
        for reference in .footnoteReferences where Utf8.compare(reference.toString(), id.toString()) == 0
        {
            known = true
        }

        var referenceOmitted = false
        if not known and .footnoteReferences.count < 4096
        {
            .footnoteReferences.add(id)
        }
        else if not known
        {
            .document.footnotesSimplified = true
            referenceOmitted = true
        }

        if .footnoteReferenceSerial >= 4096 or referenceOmitted
        {
            .appendInline("<sup>")
            .appendInline(id.toString())
            .appendInline("</sup>")
            .document.footnotesSimplified = true
            return
        }

        let displayNumber = .footnoteNumber(id.toString())
        .footnoteReferenceSerial += 1
        let anchor      = Format.toString("docx-footnote-ref-%", .footnoteReferenceSerial)
        let displayText = displayNumber ? Format.toString("%", displayNumber) : id
        .footnoteReferenceTargets.add(id)
        .footnoteReferenceAnchors.add(anchor)
        .appendInline(Format.toString("<sup id=\"%\"><a href=\"#docx-footnote-%\">", anchor, id))
        .appendInline(displayText.toString())
        .appendInline("</a></sup>")
    }

    mtd readEndnoteReference(token: *const Package.Token)
    {
        let rawId     = token.attribute("id") orelse ""
        var idError: Swag.Error
        let numericId = catch StrConv.toS32(rawId) into idError orelse 0
        if rawId.count == 0 or idError.value() != null or numericId <= 0
        {
            .appendInline(texts().ui_EndnoteOmitted)
            .document.endnotesSimplified = true
            return
        }

        let id   = Format.toString("%", numericId)
        let note = .endnotes.lookup(id.toString())
        if not note.found
        {
            .appendInline("<sup>")
            .appendInline(id.toString())
            .appendInline("</sup>")
            .appendInline(texts().ui_EndnoteOmitted)
            .document.endnotesSimplified = true
            return
        }

        if note.limited or .endnotesLimited
        {
            .document.endnotesSimplified = true
        }

        var known = false
        for reference in .endnoteReferences where Utf8.compare(reference.toString(), id.toString()) == 0
        {
            known = true
        }

        var referenceOmitted = false
        if not known and .endnoteReferences.count < 4096
        {
            .endnoteReferences.add(id)
        }
        else if not known
        {
            .document.endnotesSimplified = true
            referenceOmitted = true
        }

        if .endnoteReferenceSerial >= 4096 or referenceOmitted
        {
            .appendInline("<sup>")
            .appendInline(id.toString())
            .appendInline("</sup>")
            .document.endnotesSimplified = true
            return
        }

        .endnoteReferenceSerial += 1
        let anchor = Format.toString("docx-endnote-ref-%", .endnoteReferenceSerial)
        .endnoteReferenceTargets.add(id)
        .endnoteReferenceAnchors.add(anchor)
        .appendInline(Format.toString("<sup id=\"%\"><a href=\"#docx-endnote-%\">", anchor, id))
        .appendInline(id.toString())
        .appendInline("</a></sup>")
    }

    mtd readCommentReference(token: *const Package.Token)
    {
        let rawId     = token.attribute("id") orelse ""
        var idError: Swag.Error
        let numericId = catch StrConv.toS32(rawId) into idError orelse -1
        if rawId.count == 0 or idError.value() != null or numericId < 0
        {
            .appendInline(texts().ui_CommentOmitted)
            .document.commentsSimplified = true
            return
        }

        let id      = Format.toString("%", numericId)
        let comment = .comments.lookup(id.toString())
        if not comment.found
        {
            .appendInline(texts().ui_CommentOmitted)
            .document.commentsSimplified = true
            return
        }

        // A reply is listed under the comment it answers, whose mark leads to both.
        if comment.parent.isEmpty()
        {
            .appendInline(Format.toString("<sup class=\"docx-comment-reference\"><a href=\"#docx-comment-%\">", id))
            .appendInline(id.toString())
            .appendInline("</a>")
            .appendInline("</sup>")
        }

        if comment.limited or .commentsLimited
        {
            .document.commentsSimplified = true
        }

        for reference in .commentReferences where reference == id
        {
            return
        }

        if .commentReferences.count >= 4096
        {
            return
        }

        .commentReferences.add(id)
    }

    // Places an anchor in the text, or keeps it for the next paragraph when it stands between two.
    mtd appendAnchor(anchor: string)
    {
        if .inParagraph
        {
            .appendInline(anchor)
        }
        else
        {
            .pendingAnchors += anchor
        }
    }

    // Writes the text of the open run so far, whose comment ranges end here.
    mtd splitRun()
    {
        if .inRun and .run.count
        {
            .appendRunFragment()
        }
    }

    mtd readCommentRange(token: *const Package.Token, start: bool)
    {
        let rawId     = token.attribute("id") orelse ""
        var idError: Swag.Error
        let numericId = catch StrConv.toS32(rawId) into idError orelse -1
        if rawId.count == 0 or idError.value() != null or numericId < 0
        {
            .document.commentsSimplified = true
            return
        }

        if start
        {
            for value in .commentRangeStarts where value == numericId
            {
                .document.commentsSimplified = true
                return
            }

            if .commentRangeStarts.count >= 4096
            {
                .document.commentsSimplified = true
                return
            }

            .splitRun()
            .commentRangeStarts.add(numericId)
            if .comments.lookup(token.attribute("id") orelse "").parent.isEmpty()
            {
                // A reply covers the range of the comment it answers.
                .activeComments.add(numericId)
            }

            .appendAnchor(Format.toString("<a id=\"docx-comment-range-%\"></a>", numericId))
            return
        }

        var foundStart = false
        for value in .commentRangeStarts where value == numericId
        {
            foundStart = true
        }

        if not foundStart
        {
            .document.commentsSimplified = true
            return
        }

        for value in .commentRangeEnds where value == numericId
        {
            .document.commentsSimplified = true
            return
        }

        .splitRun()
        .commentRangeEnds.add(numericId)
        for active, index in .activeComments where active == numericId
        {
            .activeComments.removeAt(index)
            break
        }
    }

    mtd readBookmark(token: *const Package.Token)
    {
        let name     = token.attribute("name") orelse ""
        let fragment = bookmarkFragment(name)
        if fragment.isEmpty()
        {
            .document.linksSimplified = true
            return
        }

        for bookmark in .bookmarkNames where Utf8.compare(bookmark.toString(), name) == 0
        {
            .document.linksSimplified = true
            return
        }

        if .bookmarkNames.count >= 4096
        {
            .document.linksSimplified = true
            return
        }

        .bookmarkNames.add(name)
        .appendAnchor(Format.toString("<a id=\"%\"></a>", fragment))
    }

    mtd startHyperlink(token: *const Package.Token)
    {
        if token.empty
        {
            return
        }

        if .hyperlinkOpen
        {
            .document.linksSimplified = true
            .appendInline(texts().ui_LinkOmitted)
            return
        }

        let relationshipId = token.attribute("r:id")
        if relationshipId
        {
            for relationship in .externalRelationships
                where Utf8.compare(relationship.id.toString(), relationshipId) == 0 and
                      Utf8.endsWith(relationship.kind.toString(), "/hyperlink")
            {
                var target: String
                Package.appendHtmlEscaped(ref target, relationship.target.toString())
                .appendInline(Format.toString("<a href=\"%\" rel=\"noopener noreferrer\">", target))
                .hyperlinkOpen = true
                return
            }

            .document.linksSimplified = true
            .appendInline(texts().ui_LinkOmitted)
            return
        }

        discard .openBookmarkLink(token.attribute("anchor") orelse "")
    }

    // Opens a link to a bookmark of the document, or names the omission when the bookmark cannot be a fragment.
    mtd openBookmarkLink(name: string)->bool
    {
        let fragment = bookmarkFragment(name)
        if fragment.isEmpty() or .hyperlinkOpen
        {
            .document.linksSimplified = true
            .appendInline(texts().ui_LinkOmitted)
            return false
        }

        .hyperlinkOpen = true
        var known = false
        for reference in .bookmarkReferences where Utf8.compare(reference.toString(), name) == 0
        {
            known = true
        }

        if not known and .bookmarkReferences.count < 4096
        {
            .bookmarkReferences.add(name)
        }
        else if not known
        {
            .document.linksSimplified = true
        }

        .appendInline(Format.toString("<a href=\"#%\">", fragment))
        return true
    }

    // Text between a field's begin and its separator is part of the instruction, such as a nested field's result.
    mtd const inFieldInstruction()->bool
    {
        let count = Math.min(.fieldDepth, 8)
        for index in count where not .fieldResult[index]
        {
            return true
        }

        return false
    }

    // Finds the complex fields of `source` that are still in their instruction when it ends.
    internal func findUnendedFields(source: string)->Array!{u64}
    {
        var open:      Array!{u64}
        var separated: Array!{bool}
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        for
        {
            scan.skipToTag("fldChar")
            if not scan.next(ref token)
            {
                break
            }

            if token.kind != .Start or not token.isElement("fldChar")
            {
                continue
            }

            let kind = token.attribute("fldCharType") orelse ""
            if kind == "begin"
            {
                open.add(token.nameStart)
                separated.add(false)
            }
            else if kind == "separate" and not separated.isEmpty()
            {
                separated[separated.count - 1] = true
            }
            else if kind == "end" and not open.isEmpty()
            {
                discard open.popBack()
                discard separated.popBack()
            }
        }

        var result: #returntype
        for offset, index in open where not separated[index]
        {
            result.add(offset)
        }

        return result
    }

    mtd startField(instruction: string, result: bool)
    {
        if .fieldDepth >= 8
        {
            .fieldDepth += 1
            return
        }

        let field = .fieldDepth
        .fieldDepth              += 1
        .fieldInstruction[field] = String.from(instruction)
        .fieldResult[field]      = result
        .fieldLink[field]        = false
        if result
        {
            .linkField(field)
        }
    }

    // The saved result of a cross-reference with the `\h` switch is a link, as it is in Word.
    mtd linkField(field: u32)
    {
        let target = fieldLinkTarget(.fieldInstruction[field].toString())
        if target.count and not .hyperlinkOpen
        {
            .finishRun()
            .fieldLink[field] = .openBookmarkLink(target.toString())
        }
    }

    mtd finishField()
    {
        if not .fieldDepth
        {
            return
        }

        .fieldDepth -= 1
        if .fieldDepth >= 8
        {
            return
        }

        let field = .fieldDepth
        .finishRun()
        if .fieldLink[field]
        {
            .finishHyperlink()
        }
        else if not .fieldResult[field] and .inParagraph
        {
            .document.fieldsSimplified = true
            .paragraph += texts().ui_FieldNoResult
        }
    }

    mtd finishHyperlink()
    {
        if not .hyperlinkOpen
        {
            return
        }

        .appendInline("</a>")
        .hyperlinkOpen = false
    }

    internal mtd endnotesHtml()->String
    {
        if not .endnoteReferences.count
        {
            return {}
        }

        var result: String = "<section class=\"docx-endnotes\"><h2>"
        result += texts().ui_EndnotesTitle
        result += "</h2>"
        for id in .endnoteReferences
        {
            let note = .endnotes.lookup(id.toString())
            if not note.found
            {
                .document.endnotesSimplified = true
                continue
            }

            if note.limited or .endnotesLimited
            {
                .document.endnotesSimplified = true
            }

            result += Format.toString("<div id=\"docx-endnote-%\"><sup>", id)
            Package.appendHtmlEscaped(ref result, id.toString())
            result += "</sup>"
            result += note.html
            var returnNumber = 0_u32
            for target, index in .endnoteReferenceTargets
            {
                if Utf8.compare(target.toString(), id.toString()) != 0
                {
                    continue
                }

                returnNumber += 1
                result       += Format.toString("<p><a href=\"#%\">", .endnoteReferenceAnchors[index])
                result       += Format.toString(texts().ui_EndnoteReturn, returnNumber)
                result       += "</a></p>"
            }

            result += "</div>"
        }

        result += "</section>"
        return result
    }

    // Writes a comment, or a reply below it. The block of a comment stays open for its replies.
    mtd appendComment(output: *String, id: string, comment: *const CommentResult, reply: bool)
    {
        deref output += Format.toString("<div id=\"docx-comment-%\"", id)
        deref output += reply ? " style=\"margin-left:24px;\">" : ">"
        deref output += "<p class=\"docx-comment-author\"><strong>"
        Package.appendHtmlEscaped(output, comment.author.toString())
        deref output += "</strong>"
        if not comment.date.isEmpty()
        {
            deref output += " · "
            Package.appendHtmlEscaped(output, comment.date.toString())
        }

        if comment.resolved
        {
            deref output += " · "
            deref output += texts().ui_CommentResolved
        }

        deref output += "</p>"
        deref output += comment.html
        deref output += reply ? "</div>" : ""
        if comment.limited or .commentsLimited
        {
            .document.commentsSimplified = true
        }
    }

    internal mtd commentsHtml()->String
    {
        if not .commentReferences.count
        {
            return {}
        }

        var result: String = "<section class=\"docx-comments\"><h2>"
        result += texts().ui_CommentsTitle
        result += "</h2>"
        var rendered = false
        for id in .commentReferences
        {
            let comment = .comments.lookup(id.toString())
            if not comment.found or not comment.parent.isEmpty()
            {
                continue
            }

            rendered = true
            .appendComment(ref result, id.toString(), ref comment, false)
            for reply in .comments.replies(id.toString())
            {
                let answer = .comments.lookup(reply.toString())
                .appendComment(ref result, reply.toString(), ref answer, true)
            }

            let numericId = catch StrConv.toS32(id.toString()) orelse -1
            for start in .commentRangeStarts where start == numericId
            {
                result += Format.toString("<p><a href=\"#docx-comment-range-%\">", id)
                result += texts().ui_CommentReturn
                result += "</a></p>"
                break
            }

            result += "</div>"
        }

        if not rendered
        {
            return {}
        }

        result += "</section>"
        return result
    }

    // Reads one token of an open formula. Revisions, bookmarks and note references inside it keep their usual meaning.
    mtd readEquationToken(token: *const Package.Token)
    {
        if .equation.inContent()
        {
            var kind: ChangeKind
            if token.kind == .Start and not token.empty and revisionKind(token, false, ref kind)
            {
                let change = .openChange(token, kind)
                .pushChange(change)
                discard .equation.read(token)
                if change and not .showMarkup and .document.changes[change - 1].removes()
                {
                    .equation.leaveOut()
                }
                else if change and .showMarkup
                {
                    let removed = .document.changes[change - 1].removes()
                    .document.usePaperColors = true
                    .equation.mark(Format.toString("color:#%;text-decoration:%", .document.changes[change - 1].color(), removed ? "line-through" : "underline"))
                    .paragraph += Format.toString("<a id=\"%\"></a>", changeAnchor(change - 1))
                }

                return
            }

            if token.kind == .End and .changeDepth and revisionKind(token, false, ref kind)
            {
                .closeChange()
            }
            else if token.kind == .Start and
                    (token.isElement("bookmarkStart") or
                     token.isElement("commentRangeStart") or
                     token.isElement("commentRangeEnd") or
                     (not .textPreview and
                      (token.isElement("footnoteReference") or
                       token.isElement("endnoteReference") or
                       token.isElement("commentReference"))))
            {
                .start(token)
                if token.empty
                {
                    return
                }
            }
            else if token.kind == .Text and .equation.inText()
            {
                .paragraphHasText = .paragraphHasText or Latin1.trim(token.text).count != 0
                .noteChangeText(token.text)
            }
        }
        else if .equation.inProperties() and token.kind == .Start and token.isElement("sz")
        {
            // The formula takes the size its runs state.
            .setRunProperty(token)
        }

        if not .equation.read(token)
        {
            return
        }

        .document.equationsSimplified = .document.equationsSimplified or .equation.limited
        .document.usePaperColors      = .document.usePaperColors or .equation.colored
        if .inFieldInstruction()
        {
            return
        }

        if .inRun
        {
            .run += .equation.html()
            return
        }

        .inRun = true
        .run   += .equation.html()
        .finishRun()
    }

    // Whether the reading leaves out the row that ends: an accepted reading of a deleted row of the outermost table that
    // no cell of a later row merges into.
    mtd deletesRow()->bool
    {
        if .showMarkup or
           not .rowChange or
           .tableDepth != 1 or
           .document.changes[.rowChange - 1].kind != .RowDeleted
        {
            return false
        }

        for index in 63 where .nextMergeSpans[index] != 0
        {
            return false
        }

        return true
    }

    mtd beginParagraph()
    {
        .paragraphFootnoteStart = .pageFootnoteIds.count
        .inParagraph = true
        .paragraphId.clear()
        .paragraphNumId.clear()
        .paragraphNumLevel    = 0
        .paragraphHasNumId    = false
        .paragraphHasNumLevel = false
        .paragraphHasText     = false
        .paragraphHeadingSize = 0
        .paragraphHasNumPr    = false
        .paragraphHasDrawing  = false
        .directParagraph      = {}
        .paragraphReady       = false
        .paragraphChange      = 0
    }

    // A paragraph whose mark was deleted is read on into the next one; when no paragraph follows, its text stands alone.
    mtd flushJoinHold()
    {
        if .joinHold.isEmpty() and not .joinHoldText
        {
            return
        }

        .beginParagraph()
        .paragraph = #move .joinHold
        .joinHold.clear()
        .finishParagraph()
    }

    mtd prepareParagraph()
    {
        if .paragraphReady
        {
            return
        }

        .paragraphFormat = .styles.defaultParagraph
        .baseRun         = .styles.defaultRun
        if .tableDepth and .tableDepth <= 8
        {
            .baseRun.applyStyle(ref .cellRuns[.tableDepth - 1])
        }

        if .styles.loaded
        {
            if .baseRun.bold == .Inherit
            {
                .baseRun.bold = .Off
            }

            if .baseRun.italic == .Inherit
            {
                .baseRun.italic = .Off
            }
        }

        // The style of a table gives its paragraphs the spacing that their own style leaves open.
        if .tableDepth and .tableDepth <= 8
        {
            .paragraphFormat.overlay(ref .tablePaint[.tableDepth - 1].paragraph)
        }

        let id = .paragraphId.isEmpty() ? .styles.defaultParagraphId : .paragraphId
        if not id.isEmpty()
        {
            if let style = .styles.lookup(id, .Paragraph)
            {
                .paragraphFormat.overlay(ref style.paragraph)
                .baseRun.applyStyle(ref style.run)
                if style.limited
                {
                    .document.stylesSimplified = true
                }
            }
            else
            {
                if .styles.loaded
                {
                    .document.stylesSimplified = true
                }

                // Minimal producers sometimes omit the style part but retain built-in heading IDs.
                let value = id.toString()
                if Utf8.startsWith(value, "Heading") and
                   value.count == 8 and
                   value[7] >= '1'_u8 and
                   value[7] <= '6'_u8
                {
                    .paragraphFormat.outline = cast(s32, value[7] - '1'_u8)
                }
            }
        }

        .paragraphFormat.overlay(ref .directParagraph)
        if .paragraphFormat.limited or .baseRun.limited
        {
            .document.stylesSimplified = true
        }

        .paragraphReady = true
    }

    mtd finishRun()
    {
        if not .inRun
        {
            return
        }

        .appendRunFragment()
        .runChange       = 0
        .inRun           = false
        .inRunProperties = false
        .inText          = false
    }

    mtd appendRunFragment()
    {
        .prepareParagraph()
        var format = .baseRun
        if not .characterId.isEmpty()
        {
            if let style = .styles.lookup(.characterId, .Character)
            {
                format.applyStyle(ref style.run)
                if style.limited
                {
                    .document.stylesSimplified = true
                }
            }
            else
            {
                .document.stylesSimplified = true
            }
        }

        format.overlay(ref .directRun)
        if format.limited
        {
            .document.stylesSimplified = true
        }

        if .placeholderText and (format.color.isEmpty() or format.color == "auto")
        {
            format.color = "808080"
        }

        .markRun(ref format)
        if not format.color.isEmpty() or not format.highlight.isEmpty() or not format.shade.isEmpty()
        {
            .document.usePaperColors = true
        }

        // The mark of a note is already raised, and its style asks for it again.
        if Utf8.contains(.run, "<sup")
        {
            format.script = .Baseline
            format.raise  = 0
        }

        format.resolveComplex(ref .theme)
        let commented = .activeComments.count and .run.count
        if commented
        {
            // Text under several comments is darker, and a highlight of its own stays.
            .document.usePaperColors = true
            format.shade = .activeComments.count > 1 ? "F6D98B" : "FFEFC2"
            .paragraph   += "<span class=\"docx-comment-range\">"
        }

        format.appendHtml(ref .paragraph, .run)
        if commented
        {
            .paragraph += "</span>"
        }

        if not .runMarks.isEmpty()
        {
            .paragraph += .runMarks
            .runMarks.clear()
        }

        .run.clear()
        if .paragraphFormat.heading() and not .paragraphHeadingSize and format.size
        {
            .paragraphHeadingSize = format.size
        }
    }

    mtd finishParagraph()
    {
        if not .inParagraph
        {
            return
        }

        .finishRun()
        if .showMarkup
        {
            // A paragraph mark that was inserted or deleted shows as a pilcrow, with the markers of property changes.
            if .paragraphChange
            {
                .pendingMarks += .paragraphMark(.paragraphChange)
            }

            .paragraph += .pendingMarks
            .pendingMarks.clear()
        }
        else
        {
            // An accepted deletion of the paragraph mark joins the paragraph to the next one, whose properties it takes.
            if not .joinHold.isEmpty() or .joinHoldText
            {
                var joined = #move .joinHold
                joined            += .paragraph
                .paragraph        = #move joined
                .paragraphHasText = .paragraphHasText or .joinHoldText
                .joinHold.clear()
                .joinHoldText = false
            }

            if .paragraphChange and
               .document.changes[.paragraphChange - 1].kind == .ParagraphDeleted and
               not .tableDepth and
               not .paragraphEndsSection and
               not .textPreview
            {
                .joinHold     = #move .paragraph
                .joinHoldText = .paragraphHasText
                .paragraph.clear()
                .paragraphHasText      = false
                .inParagraph           = false
                .inParagraphProperties = false
                return
            }
        }

        .prepareParagraph()
        let isList  = not .paragraphNumId.isEmpty()
        let touches = .lastBlock.end != 0 and .lastBlock.end == .sectionHtml.count
        var listStyle: ListStyle
        if isList
        {
            listStyle = .numbering.lookup(.paragraphNumId.toString(), .paragraphNumLevel)
            if listStyle.limited or .numberingLimited
            {
                .document.stylesSimplified = true
            }
        }
        else if .paragraphHasNumPr
        {
            .document.stylesSimplified = true
        }

        // A leading break belongs before the row or list marker that owns the paragraph.
        let leadingBreak = Utf8.startsWith(.paragraph, PageBreakMarker) and .pageBreakFootnoteCounts.count == 1
        let pageBefore   = .paragraphFormat.pageBefore == .On
        if .tableDepth == 1 and
           .rowLeadingParagraph and
           (leadingBreak or pageBefore)
        {
            .startPageBeforeTableRow(leadingBreak ? .pageBreakFootnoteCounts[0] : .paragraphFootnoteStart)
            if leadingBreak
            {
                .paragraph.remove(0, PageBreakMarker.count)
                .pageBreakFootnoteCounts.clear()
            }
        }
        else if not .tableDepth and (leadingBreak or pageBefore)
        {
            if .sectionHasVisibleContent
            {
                let noteEnd       = leadingBreak ? .pageBreakFootnoteCounts[0] : .paragraphFootnoteStart
                let pageFootnotes = noteEnd - .pageFootnoteCursor
                if isList
                {
                    .rememberListContinuation()
                }

                .closeLists()
                .flushSectionWithFootnotes(pageFootnotes, true)
                .document.html += "<hr>"
                if isList
                {
                    .openListContinuation()
                }
            }
            else if pageBefore and
                    .paragraphFootnoteStart == .pageFootnoteCursor and
                    .footnoteContinuation.parts.isEmpty()
            {
                .closeLists()
                .sectionHtml += "<hr>"
            }

            if leadingBreak
            {
                .paragraph.remove(0, PageBreakMarker.count)
                .pageBreakFootnoteCounts.clear()
            }
        }

        if pageBefore and .tableDepth and (.tableDepth != 1 or not .rowLeadingParagraph)
        {
            .pendingTablePageBreak = true
            .document.sectionLayoutSimplified = true
        }

        .rowLeadingParagraph = false

        if isList
        {
            while .openListLevels.count and .openListLevels[.openListLevels.count - 1] > .paragraphNumLevel
            {
                .closeListLevel()
            }

            if .openListLevels.count and
               .openListLevels[.openListLevels.count - 1] == .paragraphNumLevel and
               .openListIds[.openListIds.count - 1] == .paragraphNumId
            {
                .sectionHtml += "</li><li>"
                if listStyle.tag == "ol"
                {
                    .openListItemNumbers[.openListItemNumbers.count - 1] += 1
                }

                if not listStyle.markerPrefix.isEmpty() or
                   not listStyle.markerSuffix.isEmpty() or
                   not listStyle.markerStatic.isEmpty()
                {
                    .appendListMarker(.openListTypes[.openListTypes.count - 1],
                                      .openListMarkerPrefixes[.openListMarkerPrefixes.count - 1],
                                      .openListMarkerSuffixes[.openListMarkerSuffixes.count - 1],
                                      .openListMarkerStatics[.openListMarkerStatics.count - 1],
                                      .openListItemNumbers[.openListItemNumbers.count - 1])
                }
            }
            else
            {
                if .openListLevels.count and .openListLevels[.openListLevels.count - 1] == .paragraphNumLevel
                {
                    .closeListLevel()
                }

                if .openListLevels.count and .paragraphNumLevel > .openListLevels[.openListLevels.count - 1] + 1
                {
                    .document.stylesSimplified = true
                    .closeLists()
                }

                .sectionHtml += "<"
                .sectionHtml += listStyle.tag
                if not listStyle.type.isEmpty()
                {
                    .sectionHtml += " type=\""
                    .sectionHtml += listStyle.type
                    .sectionHtml += "\""
                }

                if not listStyle.markerPrefix.isEmpty() or
                   not listStyle.markerSuffix.isEmpty() or
                   not listStyle.markerStatic.isEmpty()
                {
                    .sectionHtml += " style=\"list-style:none;padding-left:2em;\""
                }

                var itemStart = listStyle.start
                if listStyle.tag == "ol"
                {
                    for closedId, index in .closedListIds
                    {
                        if closedId.toString() == .paragraphNumId.toString() and .closedListLevels[index] == .paragraphNumLevel
                        {
                            itemStart = .closedListItemNumbers[index] + 1
                            break
                        }
                    }
                }

                if listStyle.tag == "ol" and itemStart != 1
                {
                    .sectionHtml += Format.toString(" start=\"%\"", itemStart)
                }

                .sectionHtml += ">"
                .sectionHtml += "<li>"
                if not listStyle.markerPrefix.isEmpty() or
                   not listStyle.markerSuffix.isEmpty() or
                   not listStyle.markerStatic.isEmpty()
                {
                    .appendListMarker(listStyle.type, listStyle.markerPrefix, listStyle.markerSuffix, listStyle.markerStatic, itemStart)
                }

                .openListIds.add(.paragraphNumId)
                .openListLevels.add(.paragraphNumLevel)
                .openListTags.add(listStyle.tag)
                .openListTypes.add(listStyle.type)
                .openListMarkerPrefixes.add(listStyle.markerPrefix)
                .openListMarkerSuffixes.add(listStyle.markerSuffix)
                .openListMarkerStatics.add(listStyle.markerStatic)
                .openListItemNumbers.add(listStyle.tag == "ol" ? itemStart : 0)
            }
        }
        else
        {
            .closeLists()
        }

        var tag: string = "p"
        switch .paragraphFormat.heading()
        {
        case 1: tag = "h1"
        case 2: tag = "h2"
        case 3: tag = "h3"
        case 4: tag = "h4"
        case 5: tag = "h5"
        case 6: tag = "h6"
        }

        var css = .paragraphFormat.css()
        if tag != "p"
        {
            // HTML headings have browser-default sizes that Word paragraphs do not.
            // Match the first authored run size when available, otherwise inherit body size.
            if .paragraphHeadingSize
            {
                let numbers: Globalization.NumberFormatInfo
                css += Format.toString("font-size:%pt;", numbers.format(cast(f64, .paragraphHeadingSize) / 2, 1))
            }
            else
            {
                css += "font-size:inherit;"
            }

            if Utf8.contains(.paragraph, ParagraphTabMarker)
            {
                css += "text-align:left;"
            }
        }

        css += .joinLastParagraph(touches)

        if not .paragraphHasText
        {
            // Empty Word paragraphs still occupy a line. Keep their height so title
            // pages and deliberately spaced sections do not collapse into the next text.
            css += "min-height:1em;"
        }

        if not .pendingAnchors.isEmpty() and (not .paragraphEndsSection or .paragraphHasText)
        {
            .paragraph.insert(0, .pendingAnchors)
            .pendingAnchors.clear()
        }

        var breakAt = Utf8.indexOf(.paragraph.toSlice(), PageBreakMarker)
        if breakAt != Swag.U64.Max and .tableDepth
        {
            // A complete outer row keeps its cells together, including nested tables.
            if .tableDepth != 1 or .pageBreakFootnoteCounts.count != 1 or .pendingTablePageBreak
            {
                .document.sectionLayoutSimplified = true
            }

            .pendingTablePageBreak = true
            .paragraph.replace(PageBreakMarker, "")
            .pageBreakFootnoteCounts.clear()
            breakAt = Swag.U64.Max
        }
        else if breakAt != Swag.U64.Max and
                isList and
                (not .openListLevels.count or
                 .openListLevels[.openListLevels.count - 1] != .paragraphNumLevel or
                 .openListIds[.openListIds.count - 1] != .paragraphNumId)
        {
            // Continue a list when the current HTML list is well formed, even if Word
            // starts it at a nested numbering level without explicit ancestor items.
            .paragraph.replace(PageBreakMarker, "<hr>")
            .document.sectionLayoutSimplified = true
            .pageBreakFootnoteCounts.clear()
            breakAt = Swag.U64.Max
        }

        if .paragraphEndsSection and
           not .paragraphHasText and
           not .paragraphHasDrawing and
           not isList
        {
            // Word stores the next section's properties on its final paragraph. An
            // empty carrier paragraph must not become a blank page of its own.
            .paragraph.clear()
        }
        else if breakAt == Swag.U64.Max
        {
            .appendParagraphFragment(tag, css, .paragraph)
        }
        else
        {
            var at             = 0_u64
            var breakIndex     = 0_u64
            var priorFootnotes = .pageFootnoteCursor
            let resumeList     = isList
            while breakAt != Swag.U64.Max
            {
                let end  = at + breakAt
                let next = end + PageBreakMarker.count
                if end > at
                {
                    .appendParagraphFragment(tag, css, .paragraph[at until end])
                }

                let pageFootnotes = .pageBreakFootnoteCounts[breakIndex] - priorFootnotes
                if resumeList
                {
                    .rememberListContinuation()
                    .closeLists()
                }

                .flushSectionWithFootnotes(pageFootnotes, true)
                .document.html += "<hr>"
                if resumeList and next < .paragraph.count
                {
                    .openListContinuation()
                }

                priorFootnotes = .pageBreakFootnoteCounts[breakIndex]
                breakIndex     += 1
                at             = next
                if at == .paragraph.count
                {
                    break
                }

                breakAt = Utf8.indexOf(.paragraph[at to], PageBreakMarker)
            }

            if at < .paragraph.count
            {
                .appendParagraphFragment(tag, css, .paragraph[at to])
            }

            .pageBreakFootnoteCounts.clear()
        }

        .paragraph.clear()
        .document.paragraphs      += 1
        .sectionHasVisibleContent = .sectionHasVisibleContent or .paragraphHasText or .paragraphHasDrawing or isList
        .paragraphHasText         = false
        if isList
        {
            .paragraphNumId.clear()
        }

        .inParagraph = false
        .inParagraphProperties = false
        if .paragraphEndsSection
        {
            .flushSection()
            if .sectionEndPending
            {
                .openSection()
            }
        }
    }

    // Closes the space to the paragraph before, which `touches` this one, when both ask for that, and joins their boxes.
    // Returns the declarations that this takes on the open paragraph.
    mtd joinLastParagraph(touches: bool)->String
    {
        // Overwrites a declaration in place, so that no recorded offset moves.
        func blank(html: *String, at, count: u64, value: string)
        {
            if count >= value.count
            {
                let slice = html.toSlice()
                for index in count
                {
                    slice[at + index] = index < value.count ? value[index] : ' '_u8
                }
            }
        }

        var result: String
        let last   = ref .lastBlock
        let format = ref .paragraphFormat
        .drawingMargin = 0
        .drawingGap    = .sectionHtml.isEmpty() ? 0.0 : cast(f64, Math.max(format.before, 0)) / 15
        if not touches
        {
            return result
        }

        var after  = Math.max(last.format.after, 0)
        var before = Math.max(format.before, 0)
        if last.style == .paragraphId and (last.format.contextual == .On or format.contextual == .On)
        {
            if last.format.contextual == .On and after
            {
                blank(ref .sectionHtml, last.afterAt, last.afterCount, "margin-bottom:0;")
                after = 0
            }

            if format.contextual == .On and before
            {
                result += "margin-top:0;"
                before = 0
            }
        }

        .drawingGap    = cast(f64, Math.max(after, before)) / 15
        .drawingMargin = cast(f64, after) / 15
        if format.sharesBox(ref last.format)
        {
            // One box surrounds both paragraphs, and the space between them is inside it.
            let numbers: Globalization.NumberFormatInfo
            blank(ref .sectionHtml, last.afterAt, last.afterCount, "margin-bottom:0;")
            blank(ref .sectionHtml, last.bottomAt, last.bottomCount, "")
            .drawingMargin = 0
            result         += Format.toString("margin-top:0;padding-top:%pt;", numbers.format(cast(f64, Math.max(after, before)) / 20, 2))
            let between = ref format.borders[cast(u32, ParagraphSide.Between)]
            result += between.set and between.style != "none" ? Format.toString("border-top:%pt % %;", numbers.format(cast(f64, between.size) / 8, 2), between.style, between.color) :
                      String.from("border-top:none;")
        }

        return result
    }

    mtd appendParagraphFragment(tag: string, css: String, content: string)
    {
        let firstTab = Utf8.indexOf(content, ParagraphTabMarker)

        // A tab of a paragraph or heading stays a tab character: the HTML engine places it on the ruler, which
        // measures the text before it.
        var tabbedCss:     String
        var tabbedContent: String
        if firstTab != Swag.U64.Max
        {
            // An item of a list starts where the list's padding puts it: 2em of the default size for the lists that draw
            // their own markers, 40 px for the others.
            var shift = 0.0_f64
            for index in .openListMarkerStatics.count
            {
                let own = not .openListMarkerPrefixes[index].isEmpty() or
                          not .openListMarkerSuffixes[index].isEmpty() or
                          not .openListMarkerStatics[index].isEmpty()
                shift += own ? 24.0_f64 : 30.0_f64
            }

            tabbedCss     = css
            tabbedCss     += .paragraphFormat.tabRuler(.defaultTabStop, shift)
            tabbedContent = content
            tabbedContent.replace(ParagraphTabMarker, "\t")
        }

        let blockCss = firstTab == Swag.U64.Max ? css.toString() : tabbedCss.toString()
        .writePendingDrawings(.drawingGap, .drawingMargin)
        let opened = .sectionHtml.count
        .sectionHtml += "<"
        .sectionHtml += tag
        if blockCss.count
        {
            .sectionHtml += " style=\""
            Package.appendHtmlEscaped(ref .sectionHtml, blockCss)
            .sectionHtml += "\""
        }

        .sectionHtml += ">"
        .sectionHtml += firstTab == Swag.U64.Max ? content : tabbedContent.toString()
        .sectionHtml += "</"
        .sectionHtml += tag
        .sectionHtml += ">"
        .lastBlock   = {end: .sectionHtml.count, style: .paragraphId, format: .paragraphFormat}
        if blockCss.count
        {
            // The declarations follow the tag as they are: their characters need no escape.
            let limit   = Utf8.indexOf(.sectionHtml[opened to], "\">")
            let written = .sectionHtml[opened until opened + limit]
            let after   = Utf8.indexOf(written, "margin-bottom:")
            let bottom  = Utf8.indexOf(written, "border-bottom:")
            if after < limit
            {
                .lastBlock.afterAt    = opened + after
                .lastBlock.afterCount = Utf8.indexOf(written, ';'_rune, after) + 1 - after
            }

            if bottom < limit
            {
                .lastBlock.bottomAt    = opened + bottom
                .lastBlock.bottomCount = Utf8.indexOf(written, ';'_rune, bottom) + 1 - bottom
            }
        }

        if not .tableDepth and .openListLevels.isEmpty()
        {
            .recordBodyBlock()
        }
    }

    mtd recordBodyBlock()
    {
        let end = .sectionHtml.count
        if end and
           .bodyBlockEnds.count < MaxFootnoteBodyBlocks and
           (.bodyBlockEnds.isEmpty() or end > .bodyBlockEnds.back())
        {
            .bodyBlockEnds.add(end)
        }
    }

    mtd closeListLevel()
    {
        if not .openListLevels.count
        {
            return
        }

        let closedId     = .openListIds[.openListIds.count - 1]
        let closedLevel  = .openListLevels[.openListLevels.count - 1]
        let closedNumber = .openListItemNumbers[.openListItemNumbers.count - 1]
        var remembered   = false
        for id, index in .closedListIds
        {
            if id.toString() == closedId.toString() and .closedListLevels[index] == closedLevel
            {
                .closedListItemNumbers[index] = closedNumber
                remembered = true
                break
            }
        }

        if not remembered
        {
            .closedListIds.add(closedId)
            .closedListLevels.add(closedLevel)
            .closedListItemNumbers.add(closedNumber)
        }

        .sectionHtml += "</li></"
        .sectionHtml += .openListTags[.openListTags.count - 1]
        .sectionHtml += ">"
        .openListIds.removeAt(.openListIds.count - 1)
        .openListLevels.removeAt(.openListLevels.count - 1)
        .openListTags.removeAt(.openListTags.count - 1)
        .openListTypes.removeAt(.openListTypes.count - 1)
        .openListMarkerPrefixes.removeAt(.openListMarkerPrefixes.count - 1)
        .openListMarkerSuffixes.removeAt(.openListMarkerSuffixes.count - 1)
        .openListMarkerStatics.removeAt(.openListMarkerStatics.count - 1)
        .openListItemNumbers.removeAt(.openListItemNumbers.count - 1)
    }

    mtd appendListMarker(styleType, prefix, suffix, staticText: string, value: s32)
    {
        .sectionHtml += "<span style=\"display:inline-block;min-width:2em;margin-left:-2em;margin-right:.5em;text-align:right;\">"
        if not staticText.count
        {
            .sectionHtml += NumberingCatalog.listMarker(value, styleType, prefix, suffix)
        }
        else
        {
            Package.appendHtmlEscaped(ref .sectionHtml, staticText)
        }

        .sectionHtml += "</span>"
    }

    mtd rememberListContinuation()
    {
        .resumeListIds.clear()
        .resumeListLevels.clear()
        .resumeListTags.clear()
        .resumeListItemNumbers.clear()
        for index in .openListIds.count
        {
            .resumeListIds.add(.openListIds[index])
            .resumeListLevels.add(.openListLevels[index])
            .resumeListTags.add(.openListTags[index])
            .resumeListItemNumbers.add(.openListItemNumbers[index])
        }
    }

    mtd openListContinuation()
    {
        for index in .resumeListIds.count
        {
            let style = .numbering.lookup(.resumeListIds[index].toString(), .resumeListLevels[index])
            .sectionHtml += "<"
            .sectionHtml += style.tag
            if not style.type.isEmpty()
            {
                .sectionHtml += " type=\""
                .sectionHtml += style.type
                .sectionHtml += "\""
            }

            if not style.markerPrefix.isEmpty() or
               not style.markerSuffix.isEmpty() or
               not style.markerStatic.isEmpty()
            {
                .sectionHtml += " style=\"list-style:none;padding-left:2em;\""
            }

            if style.tag == "ol"
            {
                .sectionHtml += Format.toString(" start=\"%\"", .resumeListItemNumbers[index])
            }

            .sectionHtml += "><li style=\"list-style:none;\">"
            .openListIds.add(.resumeListIds[index])
            .openListLevels.add(.resumeListLevels[index])
            .openListTags.add(.resumeListTags[index])
            .openListTypes.add(style.type)
            .openListMarkerPrefixes.add(style.markerPrefix)
            .openListMarkerSuffixes.add(style.markerSuffix)
            .openListMarkerStatics.add(style.markerStatic)
            .openListItemNumbers.add(.resumeListItemNumbers[index])
        }

        .resumeListIds.clear()
        .resumeListLevels.clear()
        .resumeListTags.clear()
        .resumeListItemNumbers.clear()
    }

    mtd closeLists()
    {
        if .openListLevels.isEmpty()
        {
            return
        }

        while .openListLevels.count
        {
            .closeListLevel()
        }

        if not .tableDepth
        {
            .recordBodyBlock()
        }
    }

    mtd setParagraphProperty(token: *const Package.Token)
    {
        if token.isElement("pStyle")
        {
            .paragraphId = token.attribute("val") orelse ""
        }
        else
        {
            .directParagraph.read(token)
        }
    }

    mtd setRunProperty(token: *const Package.Token)
    {
        if token.isElement("rStyle")
        {
            .characterId = token.attribute("val") orelse ""
        }
        else
        {
            .directRun.read(token, ref .theme)
        }
    }

    internal mtd start(token: *const Package.Token)
    {
        if .skipMergedCell
        {
            return
        }

        if not .inBody and token.isElement("background")
        {
            let color = token.attribute("color") orelse "auto"
            if Package.isRgbHex(color)
            {
                .document.paperColor     = color
                .document.usePaperColors = true
            }
            else if color != "auto"
            {
                .document.stylesSimplified = true
            }

            if not token.empty
            {
                .document.stylesSimplified = true
            }
        }

        if token.isElement("body")
        {
            .inBody = true
        }

        if not .inBody
        {
            return
        }

        if token.isElement("sectPr")
        {
            if .inParagraph
            {
                // Word attaches this sectPr to the paragraph that ends the current section.
                .paragraphEndsSection = true
                .sectionBreak         = "nextPage"
            }

            .inSectionProperties = not token.empty
            if token.empty
            {
                .finishSectionProperties()
            }

            return
        }

        if .inSectionProperties
        {
            if token.isElement("headerReference") or token.isElement("footerReference")
            {
                let kind = token.isElement("headerReference") ? "header" : "footer"
                let id   = token.attribute("id") orelse ""
                let type = token.attribute("type") orelse "default"
                if type != "default"
                {
                    if kind == "header"
                    {
                        if type == "even"
                        {
                            .currentSectionRefs.headerEven = id
                        }
                        else if type == "first"
                        {
                            .currentSectionRefs.headerFirst = id
                        }
                    }
                    else if type == "even"
                    {
                        .currentSectionRefs.footerEven = id
                    }
                    else if type == "first"
                    {
                        .currentSectionRefs.footerFirst = id
                    }
                    else
                    {
                        .document.pageElementsSimplified = true
                    }
                }
                else if kind == "header"
                {
                    .currentSectionRefs.headerDefault = id
                    if .headerId.isEmpty()
                    {
                        .headerId = id
                    }
                }
                else
                {
                    .currentSectionRefs.footerDefault = id
                    if .footerId.isEmpty()
                    {
                        .footerId = id
                    }
                }
            }
            else if token.isElement("pgSz")
            {
                if not .sectionLayout.readSize(token)
                {
                    .document.sectionLayoutSimplified = true
                }
            }
            else if token.isElement("pgMar")
            {
                if not .sectionLayout.readMargins(token)
                {
                    .document.sectionLayoutSimplified = true
                }
            }
            else if token.isElement("type")
            {
                .readSectionType(token)
            }
            else if token.isElement("cols")
            {
                let columns = catch StrConv.toS32(token.attribute("num") orelse "1") orelse 0
                if columns != 1 or token.attribute("sep") == "1" or token.attribute("sep") == "true"
                {
                    .document.sectionLayoutSimplified = true
                }
            }
            else if token.isElement("docGrid")
            {
                if not .sectionLayout.readGrid(token)
                {
                    .document.sectionLayoutSimplified = true
                }
            }
            else if token.isElement("pgNumType")
            {
                .readPageNumbering(token)
            }
            else if token.isElement("titlePg")
            {
                .currentSectionRefs.titlePage = token.attribute("val") != "0" and token.attribute("val") != "false"
            }

            return
        }

        if .cellTagOpen and not .inCellProperties and not token.isElement("tcPr")
        {
            .closeCellTag()
        }

        if .skipMergedCell
        {
            return
        }

        if .inImage
        {
            if .textPreview
            {
                return
            }

            if token.isElement("extent") and not .imageWidth and not .imageHeight
            {
                let cx = catch StrConv.toU64(token.attribute("cx") orelse "")
                {
                    return
                }

                let cy = catch StrConv.toU64(token.attribute("cy") orelse "")
                {
                    return
                }

                // A straight line has no width or no height.
                if (cx >= 9525 or cy >= 9525) and cx <= 39_014_400 and cy <= 39_014_400
                {
                    .imageWidth  = cast(u32, (cx + 4762) / 9525)
                    .imageHeight = cast(u32, (cy + 4762) / 9525)
                }
            }
            else if token.isElement("blip")
            {
                let id = token.attribute("r:embed")
                if id
                {
                    .imageId = id
                }
            }
            else if token.isElement("imagedata")
            {
                let id = token.attribute("r:id")
                if id
                {
                    .imageId = id
                }
            }
            else if token.isElement("docPr")
            {
                let description = token.attribute("descr") orelse token.attribute("title") orelse ""
                .imageDescription = description
            }

            return
        }

        if token.isElement("drawing") or token.isElement("pict") or token.isElement("object")
        {
            .inImage = true
            .shape   = {start: Math.max(token.nameStart, 1) - 1, isLegacy: not token.isElement("drawing")}
            if token.empty
            {
                .finishImage(0)
            }

            return
        }

        if token.isElement("tbl")
        {
            .rowLeadingParagraph = false
            .flushJoinHold()
            .closeLists()
            .document.tables += 1
            .sectionHtml     += "<table>"
            if .tableDepth == 0
            {
                for index in 63
                {
                    .activeMergeRows[index]  = 0
                    .nextMergeRows[index]    = 0
                    .activeMergeSpans[index] = 0
                    .nextMergeSpans[index]   = 0
                }
            }

            .tableDepth += 1
            if .tableDepth <= 8
            {
                .tablePaint[.tableDepth - 1] = {tagCloseAt: .sectionHtml.count - 1, mirrorFrom: .sectionHtml.count - 7, ordinal: tableShapeAt(.tableShapes.toSlice(), .sourceBase + token.nameStart)}
            }
        }
        else if token.isElement("tblPr") and .tableDepth and .tableDepth <= 8
        {
            let table = ref .tablePaint[.tableDepth - 1]
            table.inProperties = not token.empty and not table.ready
        }
        else if .tableDepth and .tableDepth <= 8 and .tablePaint[.tableDepth - 1].inProperties
        {
            let table = ref .tablePaint[.tableDepth - 1]
            if token.isElement("tblStyle")
            {
                let id = token.attribute("val") orelse ""
                if id.count <= 256
                {
                    table.styleId = id
                }
                else
                {
                    .document.stylesSimplified = true
                }
            }
            else if token.isElement("tblLook")
            {
                table.look = readTableLook(token)
            }
            else if token.isElement("tblW")
            {
                let width = catch StrConv.toS32(token.attribute("w") orelse "") orelse 0
                let kind  = token.attribute("type") orelse "dxa"
                let numbers: Globalization.NumberFormatInfo
                if kind == "dxa" and width > 0 and width <= 432000
                {
                    table.widthPx  = cast(f64, width) / 15
                    table.widthCss += Format.toString("width:%px;", numbers.format(table.widthPx, 2))
                    table.widthSet = true
                }
                else if kind == "pct" and width > 0 and width <= 50000
                {
                    // A table in the body is a share of the text width of its section.
                    if .tableDepth == 1
                    {
                        table.widthPx = .textWidthPx() * cast(f64, width) / 5000
                    }

                    var percent = numbers.format(cast(f64, width) / 50, 2)
                    percent        += "%"
                    table.widthCss += Format.toString("width:%;", percent)
                    table.widthSet = true
                }
                else if kind != "auto" and kind != "nil"
                {
                    .document.stylesSimplified = true
                }
            }
            else if token.isElement("bidiVisual")
            {
                let state = token.attribute("val") orelse "1"
                table.bidi = state != "0" and state != "false" and state != "off"
            }
            else if token.isElement("tblInd")
            {
                let width = catch StrConv.toS32(token.attribute("w") orelse "") orelse 0
                let kind  = token.attribute("type") orelse "dxa"
                if kind == "dxa" and width != 0 and width >= -43200 and width <= 43200
                {
                    let numbers: Globalization.NumberFormatInfo
                    table.widthCss += Format.toString("margin-left:%px;", numbers.format(cast(f64, width) / 15, 2))
                }
            }
            else if token.isElement("jc")
            {
                // An aligned table has no indent.
                let side = token.attribute("val") orelse ""
                table.align = side == "center" ? "margin-left:auto;margin-right:auto;" : side == "right" or side == "end" ? "margin-left:auto;margin-right:0;" : ""
            }
            else if token.isElement("tblpPr")
            {
                // A table that the text runs around stands in the flow.
                .document.stylesSimplified = true
            }
            else
            {
                discard table.reader.start(token, "tblBorders")
            }
        }
        else if token.isElement("tblGridChange") and .tableDepth and .tableDepth <= 8
        {
            // The saved previous grid is a revision, not the grid in force.
            .tablePaint[.tableDepth - 1].gridDone = true
        }
        else if token.isElement("gridCol") and
                .tableDepth and
                .tableDepth <= 8 and
                not .tablePaint[.tableDepth - 1].gridDone
        {
            // Word writes fractional twips for some measures.
            let measure = catch StrConv.toF64(token.attribute("w") orelse "") orelse 0.0
            let width   = measure > 0 and measure <= 432000 ? cast(u32, Math.round(measure)) : 0_u32
            if width
            {
                let table = ref .tablePaint[.tableDepth - 1]
                table.gridTwips += width
                if table.gridCount < 63
                {
                    table.gridColumns[table.gridCount] = width
                    table.gridCount += 1
                }
            }
        }
        else if token.isElement("trPr") and not token.empty and .tableDepth and .tableDepth <= 8
        {
            .tablePaint[.tableDepth - 1].rowProperties += 1
        }
        else if token.isElement("cnfStyle") and
                .tableDepth and
                .tableDepth <= 8 and
                .tablePaint[.tableDepth - 1].rowProperties == 1
        {
            .tablePaint[.tableDepth - 1].rowBand      = readTableRowBand(token)
            .tablePaint[.tableDepth - 1].rowQualified = true
        }
        else if token.isElement("trHeight") and
                .tableDepth and
                .tableDepth <= 8 and
                .tablePaint[.tableDepth - 1].rowProperties == 1
        {
            // A row of this height is a minimum that its content can exceed; an exact row is shown whole.
            // Word writes fractional twips, such as 832.3828125 for a height in points.
            let measure = catch StrConv.toF64(token.attribute("val") orelse "") orelse 0.0
            let twips   = measure > 0 and measure <= 43200 ? cast(u32, Math.round(measure)) : 0_u32
            if twips > 0 and (token.attribute("hRule") orelse "atLeast") != "auto"
            {
                .tablePaint[.tableDepth - 1].rowHeight = twips
            }
        }
        else if token.isElement("tblHeader") and .tableDepth == 1 and .tablePaint[0].rowProperties == 1
        {
            let value = token.attribute("val") orelse ""
            .tablePaint[0].rowHeader = value != "0" and value != "false" and value != "off"
        }
        else if token.isElement("tr")
        {
            if .tableDepth == 1 and .tablePaint[0].resumeNextRow
            {
                .reopenStyledTable()
            }

            .startStyledTableRow()
            if .tableDepth and .tableDepth <= 8
            {
                .tableRowColumns[.tableDepth - 1] = 0
            }

            if .tableDepth == 1
            {
                .rowLeadingParagraph = true
                for index in 63
                {
                    .nextMergeRows[index]  = 0
                    .nextMergeSpans[index] = 0
                }
            }

            if .tableDepth == 1
            {
                .rowStart = .sectionHtml.count
            }

            .rowChange   = 0
            .sectionHtml += "<tr>"
        }
        else if token.isElement("tc")
        {
            if .tableDepth == 1 and not .tablePaint[0].rowCellIndex and not .tablePaint[0].headerClosed
            {
                let table = ref .tablePaint[0]
                if not table.rowHeader
                {
                    .captureTableHeaders(.rowStart)
                }
                else if not table.headerOpen
                {
                    table.headerOpen  = true
                    table.headerStart = .rowStart
                }
            }

            .sectionHtml   += "<td"
            .cellTagOpen   = true
            .cellTagOffset = .sectionHtml.count - 3
            .cellColumn    = .tableDepth and .tableDepth <= 8 ? .tableRowColumns[.tableDepth - 1] : 63
            .cellIndex     = 0
            if .tableDepth and .tableDepth <= 8
            {
                .cellIndex = .tablePaint[.tableDepth - 1].rowCellIndex
                .tablePaint[.tableDepth - 1].rowCellIndex += 1
            }

            .cellColumnSpan    = 1
            .cellVerticalMerge = 0
            .inCellProperties  = false
            .cellWidthSet      = false
            .cellWidthTwips    = 0
            .cellWidthPct      = 0
            .cellAlignmentSet  = false
            .cellStyle.clear()
            .cellPaint = {}
            if .tableDepth and .tableDepth <= 8
            {
                .cellRuns[.tableDepth - 1] = {}
            }

            if token.empty
            {
                .closeCellTag()
            }
        }
        else if token.isElement("tcPr")
        {
            .inCellProperties = not token.empty
        }
        else if .inCellProperties and .cellPaint.start(token, "tcBorders")
        {
            return
        }
        else if .inCellProperties and token.isElement("gridSpan")
        {
            let span = catch StrConv.toS32(token.attribute("val") orelse "") orelse 0
            if span > 1 and span <= 63
            {
                .sectionHtml    += Format.toString(" colspan=\"%\"", span)
                .cellColumnSpan = cast(u8, span)
            }
            else if span != 1
            {
                .document.stylesSimplified = true
            }
        }
        else if .inCellProperties and token.isElement("vMerge")
        {
            let value = token.attribute("val") orelse "continue"
            if .tableDepth != 1
            {
                .cellVerticalMerge = 3
            }
            else if value == "restart"
            {
                .cellVerticalMerge = 1
            }
            else if value == "continue"
            {
                .cellVerticalMerge = 2
            }
            else
            {
                .cellVerticalMerge = 3
            }
        }
        else if .inCellProperties and token.isElement("tcW")
        {
            // Word writes fractional twips for some measures.
            let width = cast(s32, Math.round(Math.clamp(catch StrConv.toF64(token.attribute("w") orelse "") orelse 0.0, -1.0, 100_000)))
            let kind  = token.attribute("type") orelse "dxa"
            if .cellWidthSet
            {
                .document.stylesSimplified = true
            }
            else if kind == "dxa" and width > 0 and width <= 43200
            {
                .cellWidthTwips = cast(u32, width)
                .cellWidthSet   = true
            }
            else if kind == "pct" and width > 0 and width <= 10000
            {
                .cellWidthPct = cast(u32, width)
                .cellWidthSet = true
            }
            else if kind != "auto"
            {
                .document.stylesSimplified = true
                .cellWidthSet = true
            }
        }
        else if .inCellProperties and token.isElement("vAlign")
        {
            let value = token.attribute("val") orelse "top"
            if .cellAlignmentSet
            {
                .document.stylesSimplified = true
            }
            else if value == "top" or value == "center" or value == "bottom"
            {
                .cellStyle        += Format.toString("vertical-align:%;", value == "center" ? "middle" : value)
                .cellAlignmentSet = true
            }
            else
            {
                .document.stylesSimplified = true
                .cellAlignmentSet = true
            }
        }
        else if token.isElement("p")
        {
            .beginParagraph()
            if token.empty
            {
                .finishParagraph()
            }
        }
        else if .inParagraph and token.isElement("pPr")
        {
            .inParagraphProperties = not token.empty
        }
        else if .inParagraphProperties and token.isElement("numPr")
        {
            .inNumberProperties   = not token.empty
            .paragraphHasNumPr    = not token.empty
            .paragraphHasNumId    = false
            .paragraphHasNumLevel = false
        }
        else if .inNumberProperties and token.isElement("numId")
        {
            let numberId = token.attribute("val") orelse ""
            if numberId == "0"
            {
                .paragraphNumId.clear()
                .paragraphHasNumPr = false
            }
            else
            {
                .paragraphNumId    = numberId
                .paragraphHasNumId = numberId.count != 0
            }
        }
        else if .inNumberProperties and token.isElement("ilvl")
        {
            let level = catch StrConv.toS32(token.attribute("val") orelse "") orelse -1
            if level >= 0 and level <= 8
            {
                .paragraphNumLevel    = cast(u8, level)
                .paragraphHasNumLevel = true
            }
            else
            {
                .document.stylesSimplified = true
            }
        }
        else if .inParagraphProperties and token.isElement("rPr")
        {
            .inMarkProperties = not token.empty
        }
        else if .inParagraphProperties
        {
            // The properties of the paragraph mark are not those of the paragraph.
            if not .inMarkProperties
            {
                .setParagraphProperty(token)
            }
        }
        else if token.isElement("bookmarkStart")
        {
            .readBookmark(token)
        }
        else if token.isElement("commentRangeStart")
        {
            .readCommentRange(token, true)
        }
        else if token.isElement("commentRangeEnd")
        {
            .readCommentRange(token, false)
        }
        else if .inParagraph and token.isElement("hyperlink")
        {
            .startHyperlink(token)
        }
        else if .inParagraph and token.isElement("r")
        {
            .inRun = true
            .prepareParagraph()
            .directRun = {}
            .runChange = 0
            .characterId.clear()
            if token.empty
            {
                .finishRun()
            }
        }
        else if .inRun and token.isElement("rPr")
        {
            .inRunProperties = not token.empty
        }
        else if token.isElement("sdt")
        {
            if .sdtDepth < 8
            {
                .sdtPlaceholder[.sdtDepth] = false
            }

            .sdtDepth += 1
        }
        else if token.isElement("showingPlcHdr") and .sdtDepth and .sdtDepth <= 8
        {
            .sdtPlaceholder[.sdtDepth - 1] = true
        }
        else if token.isElement("sdtContent") and
                .sdtDepth and
                .sdtDepth <= 8 and
                .sdtPlaceholder[.sdtDepth - 1]
        {
            .placeholderText += token.empty ? 0 : 1
        }
        else if .inParagraph and token.isElement("fldChar")
        {
            let kind = token.attribute("fldCharType") orelse ""
            if kind == "begin"
            {
                // Nothing would close the instruction of such a field, which would hide all the text after it.
                if .unendedFields.contains(.sourceBase + token.nameStart)
                {
                    .document.fieldsSimplified = true
                    .finishRun()
                    .paragraph += texts().ui_FieldNoResult
                }
                else
                {
                    .startField("", false)
                }
            }
            else if kind == "separate" and .fieldDepth and .fieldDepth <= 8
            {
                let field = .fieldDepth - 1
                .fieldResult[field] = true
                .linkField(field)
            }
            else if kind == "end"
            {
                .finishField()
            }
        }
        else if .inParagraph and token.isElement("instrText")
        {
            .inInstruction = not token.empty
        }
        else if .inParagraph and token.isElement("fldSimple")
        {
            .startField(token.attribute("instr") orelse "", true)
            if token.empty
            {
                .finishField()
            }
        }
        else if .inParagraph and token.isElement("footnoteReference")
        {
            .readFootnoteReference(token)
        }
        else if .inParagraph and token.isElement("endnoteReference")
        {
            .readEndnoteReference(token)
        }
        else if .inParagraph and token.isElement("commentReference")
        {
            .readCommentReference(token)
        }
        else if .inRunProperties
        {
            .setRunProperty(token)
        }
        else if token.isElement("t") or token.isElement("delText")
        {
            .inText = not token.empty
        }
        else if token.isElement("br")
        {
            if token.attribute("type") == "page"
            {
                .appendPageBreak()
            }
            else
            {
                .appendInline("<br>")
            }
        }
        else if token.isElement("cr")
        {
            .appendInline("<br>")
        }
        else if token.isElement("noBreakHyphen")
        {
            .paragraphHasText = true
            .appendInline("&#8209;")
        }
        else if token.isElement("softHyphen")
        {
            .appendInline("&shy;")
        }
        else if .inRun and token.isElement("sym")
        {
            let code   = catch StrConv.toU32(Format.toString("0x%", token.attribute("char") orelse "")) orelse 0
            let font   = token.attribute("font") orelse ""
            let symbol = symbolText(font, code)
            .paragraphHasText = true
            .document.stylesSimplified = .document.stylesSimplified or symbol.isEmpty()
            // A Wingdings picture without a character is the bullet that the other office readers show.
            let missing: string = Utf8.compare(font, "Wingdings", .Latin1NoCase) == 0 ? "&#8226;" : "&#9633;"
            .appendInline(symbol.isEmpty() ? missing : symbol.toString())
        }
        else if .inRun and token.isElement("ptab")
        {
            .readMarginTab(token)
        }
        else if token.isElement("tab")
        {
            .appendInline(ParagraphTabMarker)
        }
        else if token.isElement("lastRenderedPageBreak")
        {
            // A cached break at the start of an otherwise empty page after a section
            // boundary is stale layout metadata; Word already reset the page there.
            if not .paragraphHasText and not .sectionHasVisibleContent
            {
                return
            }

            // Word commonly records the explicit break again as a cached layout marker.
            // When both occur at the same run position, keep the authored break once.
            if Utf8.endsWith(.paragraph, PageBreakMarker)
            {
                return
            }

            .appendPageBreak()
        }
    }

    mtd finishSectionProperties()
    {
        .inSectionProperties       = false
        .currentSectionRefs.layout = .sectionLayout
        .sectionReferences.add(.currentSectionRefs)
        .currentSectionRefs = {}
        .sectionEndPending  = true
        if not .inParagraph
        {
            .flushSection()
            .openSection()
        }
    }

    // Goes on to the next section on its own page, whose properties the document states only at its end.
    mtd openSection()
    {
        .sectionIndex      += 1
        .sectionPageIndex  = 0
        .sectionEndPending = false
        if .sectionIndex < .sectionLayouts.count
        {
            .sectionLayout = .sectionLayouts[.sectionIndex]
        }
    }

    internal mtd end(token: *const Package.Token)
    {
        if .skipMergedCell
        {
            if token.isElement("tc")
            {
                .rowLeadingParagraph = false
                .skipMergedCell      = false
                .inCellProperties    = false
                .cellTagOpen         = false
            }

            return
        }

        if token.isElement("body")
        {
            .flushJoinHold()
            .closeLists()
            .sectionHtml += .pendingAnchors
            .pendingAnchors.clear()
            .flushSection()
            .inBody = false
            return
        }

        if token.isElement("sectPr")
        {
            .finishSectionProperties()
            return
        }

        if not .inBody
        {
            return
        }

        if .inImage
        {
            if token.isElement("drawing") or token.isElement("pict") or token.isElement("object")
            {
                // The end tag begins two bytes before its name.
                .finishImage(token.nameStart - 2)
            }

            return
        }

        if token.isElement("hyperlink")
        {
            .finishHyperlink()
        }
        else if token.isElement("t") or token.isElement("delText")
        {
            .inText = false
        }
        else if token.isElement("instrText")
        {
            .inInstruction = false
        }
        else if token.isElement("sdtContent") and
                .sdtDepth and
                .sdtDepth <= 8 and
                .sdtPlaceholder[.sdtDepth - 1]
        {
            if .placeholderText
            {
                .placeholderText -= 1
            }
        }
        else if token.isElement("sdt")
        {
            if .sdtDepth
            {
                .sdtDepth -= 1
            }
        }
        else if token.isElement("fldSimple")
        {
            .finishField()
        }
        else if token.isElement("rPr")
        {
            .inRunProperties  = false
            .inMarkProperties = false
        }
        else if token.isElement("r")
        {
            .finishRun()
        }
        else if token.isElement("pPr")
        {
            .inParagraphProperties = false
        }
        else if token.isElement("numPr")
        {
            .inNumberProperties = false
            if not .paragraphHasNumId and not .paragraphHasNumLevel
            {
                .paragraphHasNumPr = false
            }
        }
        else if .tableDepth and .tableDepth <= 8 and .tablePaint[.tableDepth - 1].inProperties
        {
            let table = ref .tablePaint[.tableDepth - 1]
            if token.isElement("tblPr")
            {
                table.inProperties = false
            }
            else
            {
                table.reader.end(token, "tblBorders")
            }
        }
        else if .inCellProperties and token.isElement("tcBorders")
        {
            .cellPaint.end(token, "tcBorders")
        }
        else if token.isElement("trPr") and .tableDepth and .tableDepth <= 8
        {
            let table = ref .tablePaint[.tableDepth - 1]
            if table.rowProperties
            {
                table.rowProperties -= 1
            }
        }
        else if token.isElement("tcPr")
        {
            .inCellProperties = false
            .closeCellTag()
        }
        else if token.isElement("p")
        {
            .finishParagraph()
        }
        else if token.isElement("tc")
        {
            .rowLeadingParagraph = false
            .closeCellTag()
            .closeLists()
            .sectionHtml += "</td>"
        }
        else if token.isElement("tr")
        {
            if .deletesRow()
            {
                // A row whose deletion is accepted is gone, unless a cell of a later row continues a merge from it.
                .sectionHtml.remove(.rowStart, .sectionHtml.count - .rowStart)
            }
            else
            {
                .sectionHtml += "</tr>"
            }

            .rowChange = 0
            if .tableDepth == 1
            {
                for index in 63
                {
                    .activeMergeRows[index]  = .nextMergeRows[index]
                    .activeMergeSpans[index] = .nextMergeSpans[index]
                }
            }

            if .tableDepth == 1 and .pendingTablePageBreak
            {
                if .tablePaint[0].headerOpen
                {
                    .captureTableHeaders(.sectionHtml.count)
                }

                .closeTablePage(.pageFootnoteIds.count)
                .tablePaint[0].resumeNextRow = true
                .pendingTablePageBreak       = false
            }
        }
        else if token.isElement("tbl")
        {
            if .tableDepth == 1 and .tablePaint[0].resumeNextRow
            {
                .tableDepth = 0
                return
            }

            .sectionHtml += "</table>"
            if .tableDepth and .tableDepth <= 8 and .tablePaint[.tableDepth - 1].bidi
            {
                .mirrorTable(.tablePaint[.tableDepth - 1].mirrorFrom)
            }

            if .tableDepth
            {
                .tableDepth -= 1
                if not .tableDepth
                {
                    .recordBodyBlock()
                }
            }
        }
    }
}
