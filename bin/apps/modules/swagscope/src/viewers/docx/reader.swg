#global internal
#global namespace Viewers.Docx

using Core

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

// A paragraph and its formatted runs are assembled before their HTML tags are chosen.
private struct Reader
{
    document:                 Document
    images:                   Package.ImageCatalog
    numbering:                NumberingCatalog
    footnotes:                FootnoteCatalog
    endnotes:                 EndnoteCatalog
    comments:                 CommentCatalog
    externalRelationships:    Array!{Package.ExternalRelationship}
    sectionLayout:            PageLayout
    sectionHtml:              String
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
    cellAlignmentSet:         bool
    cellColumn:               u8
    cellColumnSpan:           u8
    cellTagOffset:            u64
    cellVerticalMerge:        u8
    tableDepth:               u8
    tableRowColumns:          [8]u8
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
    headerId:                 String
    footerId:                 String
    paragraphNumId:           String
    paragraphNumLevel:        u8
    inNumberProperties:       bool
    paragraphEndsSection:     bool
    openListIds:              Array!{String}
    openListLevels:           Array!{u8}
    openListTags:             Array!{String}
    numberingLimited:         bool
    paragraphHasNumPr:        bool
    footnoteReferences:       Array!{String}
    footnoteReferenceTargets: Array!{String}
    footnoteReferenceAnchors: Array!{String}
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
}

private impl Reader
{
    mtd readPageSize(token: *const Package.Token)
    {
        let width  = catch StrConv.toS32(token.attribute("w") orelse "") orelse 0
        let height = catch StrConv.toS32(token.attribute("h") orelse "") orelse 0
        if width < 3600 or width > 43200 or height < 3600 or height > 43200
        {
            .document.sectionLayoutSimplified = true
            return
        }

        .sectionLayout.width  = width
        .sectionLayout.height = height
    }

    mtd readPageMargins(token: *const Package.Token)
    {
        let gutter = catch StrConv.toS32(token.attribute("gutter") orelse "0") orelse -1
        if gutter != 0
        {
            .document.sectionLayoutSimplified = true
        }

        let names: [4] string = ["top", "right", "bottom", "left"]
        for name, index in names
        {
            let value = catch StrConv.toS32(token.attribute(name) orelse "") orelse -1
            if value < 0 or value > 31680
            {
                .document.sectionLayoutSimplified = true
                continue
            }

            switch index
            {
            case 0: .sectionLayout.marginTop = value
            case 1: .sectionLayout.marginRight = value
            case 2: .sectionLayout.marginBottom = value
            case 3: .sectionLayout.marginLeft = value
            }

            .sectionLayout.marginMask |= cast(u8, 1 << index)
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
        else if .sectionBreak == "evenPage" or .sectionBreak == "oddPage"
        {
            // A continuous HTML flow cannot preserve which physical page parity Word starts on.
            .document.sectionLayoutSimplified = true
        }
    }

    mtd closeCellTag()
    {
        if not .cellTagOpen
        {
            return
        }

        if .cellVerticalMerge == 2
        {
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

    mtd flushSection()
    {
        .closeLists()
        if .sectionHtml.count
        {
            .document.html += .sectionHtml
        }

        // HtmlView exposes one flowing page box. Keep the final section's geometry on
        // the document body and disclose that earlier section geometry is a projection.
        if .paragraphEndsSection
        {
            .document.sectionLayoutSimplified = true
        }

        .document.pageWidth    = .sectionLayout.width
        .document.pageHeight   = .sectionLayout.height
        .document.marginTop    = .sectionLayout.marginTop
        .document.marginRight  = .sectionLayout.marginRight
        .document.marginBottom = .sectionLayout.marginBottom
        .document.marginLeft   = .sectionLayout.marginLeft
        .document.marginMask   = .sectionLayout.marginMask
        .sectionHtml.clear()
        if .paragraphEndsSection and .sectionBreak != "continuous"
        {
            .document.html += "<hr>"
        }

        .sectionBreak         = "nextPage"
        .paragraphEndsSection = false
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

        .footnoteReferenceSerial += 1
        let anchor = Format.toString("docx-footnote-ref-%", .footnoteReferenceSerial)
        .footnoteReferenceTargets.add(id)
        .footnoteReferenceAnchors.add(anchor)
        .appendInline(Format.toString("<sup id=\"%\"><a href=\"#docx-footnote-%\">", anchor, id))
        .appendInline(id.toString())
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

        .appendInline(Format.toString("<sup class=\"docx-comment-reference\"><a href=\"#docx-comment-%\">", id))
        .appendInline(id.toString())
        .appendInline("</a>")
        .appendInline("</sup>")
        .document.commentsSimplified = true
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

            .commentRangeStarts.add(numericId)
            .appendInline(Format.toString("<a id=\"docx-comment-range-%\"></a>", numericId))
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

        .commentRangeEnds.add(numericId)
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
        .appendInline(Format.toString("<a id=\"%\"></a>", fragment))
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

        let name     = token.attribute("anchor") orelse ""
        let fragment = bookmarkFragment(name)
        if fragment.isEmpty() or .hyperlinkOpen
        {
            .document.linksSimplified = true
            .appendInline(texts().ui_LinkOmitted)
            return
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

    internal mtd footnotesHtml()->String
    {
        if not .footnoteReferences.count
        {
            return {}
        }

        var result: String = "<section><h2>"
        result += texts().ui_FootnotesTitle
        result += "</h2>"
        for id in .footnoteReferences
        {
            let note = .footnotes.lookup(id.toString())
            if not note.found
            {
                .document.footnotesSimplified = true
                continue
            }

            if note.limited or .footnotesLimited
            {
                .document.footnotesSimplified = true
            }

            result += Format.toString("<div id=\"docx-footnote-%\"><sup>", id)
            Package.appendHtmlEscaped(ref result, id.toString())
            result += "</sup>"
            result += note.html
            var returnNumber = 0_u32
            for target, index in .footnoteReferenceTargets
            {
                if Utf8.compare(target.toString(), id.toString()) != 0
                {
                    continue
                }

                returnNumber += 1
                result       += Format.toString("<p><a href=\"#%\">", .footnoteReferenceAnchors[index])
                result       += Format.toString(texts().ui_FootnoteReturn, returnNumber)
                result       += "</a></p>"
            }

            result += "</div>"
        }

        result += "</section>"
        return result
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
            if not comment.found
            {
                continue
            }

            rendered = true
            result   += Format.toString("<div id=\"docx-comment-%\"><p class=\"docx-comment-author\"><strong>", id)
            Package.appendHtmlEscaped(ref result, comment.author.toString())
            result += "</strong></p>"
            result += comment.html
            var hasRange  = false
            let numericId = catch StrConv.toS32(id.toString()) orelse -1
            for start in .commentRangeStarts where start == numericId
            {
                hasRange = true
            }

            if hasRange
            {
                result += Format.toString("<p><a href=\"#docx-comment-range-%\">", id)
                result += texts().ui_CommentReturn
                result += "</a></p>"
            }

            result += "</div>"
            if comment.limited or .commentsLimited
            {
                .document.commentsSimplified = true
            }
        }

        if not rendered
        {
            return {}
        }

        result += "</section>"
        return result
    }

    mtd finishImage()
    {
        if not .inImage
        {
            return
        }

        let image = .images.html(.imageId, .imageWidth, .imageHeight, .imageDescription)
        if image.isEmpty()
        {
            .document.omittedImages += 1
            var notice: String
            Package.appendHtmlEscaped(ref notice, texts().ui_ImageOmitted)
            if not .imageDescription.isEmpty()
            {
                notice += ": "
                Package.appendHtmlEscaped(ref notice, .imageDescription)
            }

            .appendInline(notice)
        }
        else
        {
            .appendInline(image)
        }

        .inImage = false
        .imageId.clear()
        .imageDescription.clear()
        .imageWidth  = 0
        .imageHeight = 0
    }

    mtd prepareParagraph()
    {
        if .paragraphReady
        {
            return
        }

        .paragraphFormat = .styles.defaultParagraph
        .baseRun         = .styles.defaultRun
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

        if not format.color.isEmpty() or not format.highlight.isEmpty()
        {
            .document.usePaperColors = true
        }

        format.appendHtml(ref .paragraph, .run)
        .run.clear()
        .inRun  = false
        .inRunProperties = false
        .inText = false
    }

    mtd finishParagraph()
    {
        if not .inParagraph
        {
            return
        }

        .finishRun()
        .prepareParagraph()
        let isList = not .paragraphNumId.isEmpty()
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

        if .paragraphFormat.pageBefore == .On
        {
            .closeLists()
            .sectionHtml += "<hr>"
        }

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

                if listStyle.tag == "ol" and listStyle.start != 1
                {
                    .sectionHtml += Format.toString(" start=\"%\"", listStyle.start)
                }

                .sectionHtml += ">"
                .sectionHtml += "<li>"
                .openListIds.add(.paragraphNumId)
                .openListLevels.add(.paragraphNumLevel)
                .openListTags.add(listStyle.tag)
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

        .sectionHtml += "<"
        .sectionHtml += tag
        let css = .paragraphFormat.css()
        if not css.isEmpty()
        {
            .sectionHtml += " style=\""
            Package.appendHtmlEscaped(ref .sectionHtml, css)
            .sectionHtml += "\""
        }

        .sectionHtml += ">"
        .sectionHtml += .paragraph
        .sectionHtml += "</"
        .sectionHtml += tag
        .sectionHtml += ">"
        .paragraph.clear()
        .document.paragraphs += 1
        if isList
        {
            .paragraphNumId.clear()
        }

        .inParagraph = false
        .inParagraphProperties = false
        if .paragraphEndsSection
        {
            .flushSection()
        }
    }

    mtd closeListLevel()
    {
        if not .openListLevels.count
        {
            return
        }

        .sectionHtml += "</li></"
        .sectionHtml += .openListTags[.openListTags.count - 1]
        .sectionHtml += ">"
        .openListIds.removeAt(.openListIds.count - 1)
        .openListLevels.removeAt(.openListLevels.count - 1)
        .openListTags.removeAt(.openListTags.count - 1)
    }

    mtd closeLists()
    {
        while .openListLevels.count
        {
            .closeListLevel()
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
                .inSectionProperties  = not token.empty
            }
            else
            {
                .inSectionProperties = not token.empty
                if token.empty
                {
                    .flushSection()
                }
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
                    .document.pageElementsSimplified = true
                }
                else if kind == "header"
                {
                    if .headerId.isEmpty()
                    {
                        .headerId = id
                    }
                    else if .headerId != id
                    {
                        .document.pageElementsSimplified = true
                    }
                }
                else
                {
                    if .footerId.isEmpty()
                    {
                        .footerId = id
                    }
                    else if .footerId != id
                    {
                        .document.pageElementsSimplified = true
                    }
                }
            }
            else if token.isElement("pgSz")
            {
                .readPageSize(token)
            }
            else if token.isElement("pgMar")
            {
                .readPageMargins(token)
            }
            else if token.isElement("type")
            {
                .readSectionType(token)
            }
            else if token.isElement("cols") or token.isElement("docGrid")
            {
                .document.sectionLayoutSimplified = true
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
            if token.isElement("extent") and not .imageWidth
            {
                let cx = catch StrConv.toU64(token.attribute("cx") orelse "") { return; }
                let cy = catch StrConv.toU64(token.attribute("cy") orelse "") { return; }
                if cx >= 9525 and cy >= 9525 and cx <= 39_014_400 and cy <= 39_014_400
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

        if token.isElement("drawing") or token.isElement("pict")
        {
            .inImage = true
            if token.empty
            {
                .finishImage()
            }

            return
        }

        if token.isElement("tbl")
        {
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
        }
        else if token.isElement("tr")
        {
            if .tableDepth and .tableDepth <= 8
            {
                .tableRowColumns[.tableDepth - 1] = 0
            }

            if .tableDepth == 1
            {
                for index in 63
                {
                    .nextMergeRows[index]  = 0
                    .nextMergeSpans[index] = 0
                }
            }

            .sectionHtml += "<tr>"
        }
        else if token.isElement("tc")
        {
            .sectionHtml       += "<td"
            .cellTagOpen       = true
            .cellTagOffset     = .sectionHtml.count - 3
            .cellColumn        = .tableDepth and .tableDepth <= 8 ? .tableRowColumns[.tableDepth - 1] : 63
            .cellColumnSpan    = 1
            .cellVerticalMerge = 0
            .inCellProperties  = false
            .cellWidthSet      = false
            .cellAlignmentSet  = false
            .cellStyle.clear()
            if token.empty
            {
                .closeCellTag()
            }
        }
        else if token.isElement("tcPr")
        {
            .inCellProperties = not token.empty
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
            let width = catch StrConv.toS32(token.attribute("w") orelse "") orelse 0
            let kind  = token.attribute("type") orelse "dxa"
            if .cellWidthSet
            {
                .document.stylesSimplified = true
            }
            else if kind == "dxa" and width > 0 and width <= 43200
            {
                let numbers: Globalization.NumberFormatInfo
                .cellStyle    += Format.toString("width:%px;", numbers.format(cast(f64, width) / 15, 2))
                .cellWidthSet = true
            }
            else if kind == "pct" and width > 0 and width <= 10000
            {
                let numbers: Globalization.NumberFormatInfo
                var percent = numbers.format(cast(f64, width) / 50, 2)
                percent       += "%"
                .cellStyle    += Format.toString("width:%;", percent)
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
            .inParagraph = true
            .paragraphId.clear()
            .paragraphNumId.clear()
            .paragraphNumLevel = 0
            .paragraphHasNumPr = false
            .directParagraph   = {}
            .paragraphReady    = false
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
            .inNumberProperties = not token.empty
            .paragraphHasNumPr  = true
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
                .paragraphNumId = numberId
            }
        }
        else if .inNumberProperties and token.isElement("ilvl")
        {
            let level = catch StrConv.toS32(token.attribute("val") orelse "") orelse -1
            if level >= 0 and level <= 8
            {
                .paragraphNumLevel = cast(u8, level)
            }
            else
            {
                .document.stylesSimplified = true
            }
        }
        else if .inParagraphProperties
        {
            .setParagraphProperty(token)
        }
        else if .inParagraph and token.isElement("bookmarkStart")
        {
            .readBookmark(token)
        }
        else if .inParagraph and token.isElement("commentRangeStart")
        {
            .readCommentRange(token, true)
        }
        else if .inParagraph and token.isElement("commentRangeEnd")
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
        else if .inRun and token.isElement("footnoteReference")
        {
            .readFootnoteReference(token)
        }
        else if .inRun and token.isElement("endnoteReference")
        {
            .readEndnoteReference(token)
        }
        else if .inRun and token.isElement("commentReference")
        {
            .readCommentReference(token)
        }
        else if .inRunProperties
        {
            .setRunProperty(token)
        }
        else if token.isElement("t")
        {
            .inText = not token.empty
        }
        else if token.isElement("br")
        {
            if token.attribute("type") == "page"
            {
                .appendInline("<hr>")
            }
            else
            {
                .appendInline("<br>")
            }
        }
        else if token.isElement("tab")
        {
            .appendInline("&emsp;")
        }
    }

    internal mtd end(token: *const Package.Token)
    {
        if .skipMergedCell
        {
            if token.isElement("tc")
            {
                .skipMergedCell   = false
                .inCellProperties = false
                .cellTagOpen      = false
            }

            return
        }

        if token.isElement("body")
        {
            .closeLists()
            .flushSection()
            .inBody = false
            return
        }

        if token.isElement("sectPr")
        {
            .inSectionProperties = false
            if not .inParagraph
            {
                .flushSection()
            }

            return
        }

        if not .inBody
        {
            return
        }

        if .inImage
        {
            if token.isElement("drawing") or token.isElement("pict")
            {
                .finishImage()
            }

            return
        }

        if token.isElement("hyperlink")
        {
            .finishHyperlink()
        }
        else if token.isElement("t")
        {
            .inText = false
        }
        else if token.isElement("rPr")
        {
            .inRunProperties = false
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
            .closeCellTag()
            .sectionHtml += "</td>"
        }
        else if token.isElement("tr")
        {
            .sectionHtml += "</tr>"
            if .tableDepth == 1
            {
                for index in 63
                {
                    .activeMergeRows[index]  = .nextMergeRows[index]
                    .activeMergeSpans[index] = .nextMergeSpans[index]
                }
            }
        }
        else if token.isElement("tbl")
        {
            .sectionHtml += "</table>"
            if .tableDepth
            {
                .tableDepth -= 1
            }
        }
    }
}
