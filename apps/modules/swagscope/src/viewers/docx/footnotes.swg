#global internal
#global namespace Viewers.Docx

using Core

private struct Footnote
{
    id:      String
    html:    String
    limited: bool
}

struct FootnoteResult
{
    html:    String
    found:   bool
    limited: bool
}

struct FootnoteCatalog
{
    private notes: Array!{Footnote}
    private continuationSeparator: String
}

private struct FootnoteReader
{
    catalog:                  FootnoteCatalog
    paragraph:                String
    run:                      String
    currentHtml:              String
    currentId:                String
    currentType:              String
    paragraphStyle:           String
    paragraphTabs:            ParagraphFormat     // The tab stops the paragraph's style and properties declare.
    paragraphHasTab:          bool
    defaultTabStop:           s32 = 709     // The distance between the default tab stops past the ruler, in twips.
    runStyle:                 String
    paragraphRunCss:          String
    paragraphBold:            bool
    paragraphItalic:          bool
    paragraphUnderline:       bool
    paragraphStrike:          bool
    paragraphComplexBold:     bool
    paragraphComplexItalic:   bool
    styles:                   StyleCatalog
    externalRelationships:    [..] const Package.ExternalRelationship
    inFootnote:               bool
    inHyperlink:              bool
    inParagraph:              bool
    inParagraphProperties:    bool
    inParagraphRunProperties: bool
    inText:                   bool
    inRun:                    bool
    inRunProperties:          bool
    bold:                     bool
    italic:                   bool
    underline:                bool
    strike:                   bool
    complexBold:              bool
    complexItalic:            bool
    skipFootnote:             bool
    limited:                  bool
    hasSeparatorText:         bool
    hasContinuationLine:      bool
    equation:                 EquationReader
}

private impl FootnoteReader
{
    mtd applyParagraphStyle(style: *const ResolvedStyle)
    {
        .paragraphStyle += style.paragraph.css()
        .paragraphTabs.overlay(ref style.paragraph)
        .paragraphRunCss    += style.run.css()
        .paragraphBold      = style.run.bold == .On
        .paragraphItalic    = style.run.italic == .On
        .paragraphUnderline = style.run.underline == .On
        .paragraphStrike    = style.run.strike == .On
        .limited            = .limited or style.limited or style.run.limited or style.paragraph.limited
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

    mtd finishRun()
    {
        if not .inRun
        {
            return
        }

        if not .runStyle.isEmpty()
        {
            .paragraph += "<span style=\""
            Package.appendHtmlEscaped(ref .paragraph, .runStyle.toString())
            .paragraph += "\">"
        }

        if .bold
        {
            .paragraph += "<b>"
        }

        if .italic
        {
            .paragraph += "<i>"
        }

        if .underline
        {
            .paragraph += "<u>"
        }

        if .strike
        {
            .paragraph += "<s>"
        }

        .paragraph += .run
        if .strike
        {
            .paragraph += "</s>"
        }

        if .underline
        {
            .paragraph += "</u>"
        }

        if .italic
        {
            .paragraph += "</i>"
        }

        if .bold
        {
            .paragraph += "</b>"
        }

        if not .runStyle.isEmpty()
        {
            .paragraph += "</span>"
            .runStyle.clear()
        }

        .run.clear()
        .bold            = false
        .italic          = false
        .underline       = false
        .strike          = false
        .inRun           = false
        .inRunProperties = false
    }

    mtd finishParagraph()
    {
        if not .inParagraph
        {
            return
        }

        .finishRun()
        .currentHtml += "<p"
        var css = String.from(.paragraphStyle)
        css += .paragraphRunCss
        css += "margin:0 0 2pt;"
        if .paragraphHasTab
        {
            css += .paragraphTabs.tabRuler(.defaultTabStop)
        }

        .currentHtml += " style=\""
        Package.appendHtmlEscaped(ref .currentHtml, css.toString())
        .currentHtml += "\""
        .currentHtml += ">"
        .currentHtml += .paragraph
        .currentHtml += "</p>"
        .paragraph.clear()
        .paragraphStyle.clear()
        .paragraphRunCss.clear()
        .paragraphTabs      = {}
        .paragraphHasTab    = false
        .paragraphBold      = false
        .paragraphItalic    = false
        .paragraphUnderline = false
        .paragraphStrike    = false
        .inParagraph        = false
    }

    mtd externalHyperlink(id: string)->String
    {
        for relationship in .externalRelationships
        {
            if relationship.id == id and Utf8.endsWith(relationship.kind.toString(), "/hyperlink")
            {
                return relationship.target
            }
        }

        return {}
    }

    mtd readRunProperty(token: *const Package.Token)
    {
        let value = token.attribute("val") orelse ""
        if token.isElement("sz")
        {
            let size = catch StrConv.toU32(value) orelse 0
            if size < 1 or size > 800
            {
                .limited = true
                return
            }

            let numbers: Globalization.NumberFormatInfo
            .runStyle += "font-size:"
            .runStyle += numbers.format(cast(f64, size) / 2, 1)
            .runStyle += "pt;"
        }
        else if token.isElement("color")
        {
            if value == "auto"
            {
                .runStyle += "color:inherit;"
            }
            else if Package.isRgbHex(value)
            {
                .runStyle += Format.toString("color:#%;", value)
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("rFonts")
        {
            let name = token.attribute("ascii") orelse token.attribute("hAnsi") orelse token.attribute("eastAsia") orelse ""
            if name.count == 0 or name.count > 256
            {
                .limited = true
                return
            }

            for byte in name where byte < 128 and
                                   not Latin1.isLetterOrDigit(byte) and
                                   byte != ' '_u8 and
                                   byte != '-'_u8 and
                                   byte != '.'_u8
            {
                .limited = true
                return
            }

            .runStyle += "font-family:'"
            Package.appendHtmlEscaped(ref .runStyle, name)
            .runStyle += "';"
        }
    }

    mtd readParagraphRunProperty(token: *const Package.Token)
    {
        let value   = token.attribute("val") orelse ""
        let enabled = value != "0" and value != "false" and value != "off" and value != "none"
        if token.isElement("b")
        {
            .paragraphBold = enabled
        }
        else if token.isElement("i")
        {
            .paragraphItalic = enabled
        }
        else if token.isElement("strike")
        {
            .paragraphStrike = enabled
        }
        else if token.isElement("bCs")
        {
            .paragraphComplexBold = enabled
        }
        else if token.isElement("iCs")
        {
            .paragraphComplexItalic = enabled
        }
        else if token.isElement("u")
        {
            .paragraphUnderline = enabled and value != "none"
            if enabled and value.count and value != "single"
            {
                .limited = true
            }
        }
        else if token.isElement("sz")
        {
            let size = catch StrConv.toU32(value) orelse 0
            if size < 1 or size > 800
            {
                .limited = true
            }
            else
            {
                let numbers: Globalization.NumberFormatInfo
                .paragraphRunCss += "font-size:"
                .paragraphRunCss += numbers.format(cast(f64, size) / 2, 1)
                .paragraphRunCss += "pt;"
            }
        }
        else if token.isElement("color")
        {
            if value == "auto"
            {
                .paragraphRunCss += "color:inherit;"
            }
            else if Package.isRgbHex(value)
            {
                .paragraphRunCss += Format.toString("color:#%;", value)
            }
            else
            {
                .limited = true
            }
        }
        else if token.isElement("rFonts")
        {
            let name = token.attribute("ascii") orelse token.attribute("hAnsi") orelse token.attribute("eastAsia") orelse ""
            var safe = name.count > 0 and name.count <= 256
            for byte in name where byte < 128 and
                                   not Latin1.isLetterOrDigit(byte) and
                                   byte != ' '_u8 and
                                   byte != '-'_u8 and
                                   byte != '.'_u8
            {
                safe = false
            }

            if safe
            {
                .paragraphRunCss += "font-family:'"
                Package.appendHtmlEscaped(ref .paragraphRunCss, name)
                .paragraphRunCss += "';"
            }
            else
            {
                .limited = true
            }
        }
        else if not token.isElement("lang") and not token.isElement("autoSpaceDE")
        {
            .limited = true
        }
    }

    mtd finishFootnote() fail
    {
        if not .inFootnote
        {
            return
        }

        .finishParagraph()
        if not .skipFootnote
        {
            for ref note in .catalog.notes where note.id == .currentId
            {
                fail Errors.InvalidFormatError{texts().err_Invalid}
            }

            .catalog.notes.add(Footnote{.currentId, #move .currentHtml, .limited})
            if .catalog.notes.count > 4096
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }
        else if .currentType == "continuationSeparator" and .hasSeparatorText
        {
            .catalog.continuationSeparator = .hasContinuationLine ? "<hr>" : ""
            .catalog.continuationSeparator += .currentHtml
        }

        .currentHtml.clear()
        .currentId.clear()
        .currentType.clear()
        .limited             = false
        .skipFootnote        = false
        .inFootnote          = false
        .hasSeparatorText    = false
        .hasContinuationLine = false
    }
}

impl FootnoteCatalog
{
    // Reads bounded footnotes and authored continuation text as escaped prose.
    func parse(source: string)->FootnoteCatalog fail => try FootnoteCatalog.parseWithStyles(source, StyleCatalog{})

    func parseWithStyles(source: string, styles: StyleCatalog)->FootnoteCatalog fail =>
        try FootnoteCatalog.parseWithStyles(source, styles, [])

    func parseWithStyles(source: string, styles: StyleCatalog, externalRelationships: [..] const Package.ExternalRelationship, defaultTabStop = 709_s32)->FootnoteCatalog fail
    {
        var scan    = Package.Scanner.create(source)
        var token: Package.Token
        var reader  = FootnoteReader{styles: styles, externalRelationships: externalRelationships, defaultTabStop: defaultTabStop}
        var sawRoot = false

        while scan.next(ref token)
        {
            if reader.equation.active()
            {
                if reader.equation.read(ref token)
                {
                    reader.appendInline(reader.equation.html())
                    reader.limited = reader.limited or reader.equation.limited
                }

                continue
            }

            if reader.inFootnote and
               reader.inParagraph and
               not reader.inParagraphProperties and
               not reader.inRunProperties and
               opensEquation(ref token)
            {
                reader.equation.begin(ref token)
                continue
            }

            if token.kind == .Start
            {
                if not sawRoot
                {
                    if not token.isElement("footnotes")
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    sawRoot = true
                }

                if token.isElement("footnote")
                {
                    if reader.inFootnote
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    let rawId = token.attribute("id") orelse ""
                    var idError: Swag.Error
                    let id    = catch StrConv.toS32(rawId) into idError orelse 0
                    if rawId.count == 0 or idError.value() != null
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    reader.currentId   = Format.toString("%", id)
                    reader.currentType = token.attribute("type") orelse ""
                    let special = (reader.currentType == "separator" and (id == -1 or id == 0)) or
                                  (reader.currentType == "continuationSeparator" and (id == -1 or id == 0 or id == 1)) or
                                  (reader.currentType == "continuationNotice" and (id == -1 or id == -2))
                    let specialType = reader.currentType == "separator" or
                                      reader.currentType == "continuationSeparator" or
                                      reader.currentType == "continuationNotice"
                    if (id < 0 or id == 0 or specialType) and not special
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    reader.skipFootnote = special
                    reader.limited      = not reader.skipFootnote and not reader.currentType.isEmpty()
                    reader.inFootnote   = not token.empty
                    if token.empty
                    {
                        try reader.finishFootnote()
                    }
                }
                else if reader.inFootnote and token.isElement("pPr")
                {
                    reader.inParagraphProperties = not token.empty
                }
                else if reader.inFootnote and reader.inParagraphProperties and token.isElement("rPr")
                {
                    reader.inParagraphRunProperties = not token.empty
                }
                else if reader.inFootnote and token.isElement("hyperlink")
                {
                    let id     = token.attribute("id") orelse ""
                    let target = reader.externalHyperlink(id)
                    if not target.isEmpty()
                    {
                        reader.paragraph += "<a href=\""
                        Package.appendHtmlEscaped(ref reader.paragraph, target.toString())
                        reader.paragraph   += "\">"
                        reader.inHyperlink = not token.empty
                        if token.empty
                        {
                            reader.paragraph += "</a>"
                        }
                    }
                    else
                    {
                        reader.limited = true
                    }
                }
                else if reader.inFootnote and reader.inParagraphProperties and token.isElement("pStyle")
                {
                    let style = token.attribute("val") orelse ""
                    if let resolved = reader.styles.lookup(style, .Paragraph)
                    {
                        reader.applyParagraphStyle(resolved)
                    }
                    else if style != "FootnoteText" and style != "FootnoteTextChar" and style != "Default"
                    {
                        reader.limited = true
                    }
                }
                else if reader.inFootnote and reader.inParagraphProperties and token.isElement("tab")
                {
                    reader.paragraphTabs.read(ref token)
                }
                else if reader.inFootnote and reader.inParagraphProperties and token.isElement("ind")
                {
                    var indent: ParagraphFormat
                    indent.read(ref token)
                    reader.paragraphStyle += indent.css()
                    reader.paragraphTabs.overlay(ref indent)
                    reader.limited = reader.limited or indent.limited
                }
                else if reader.inFootnote and reader.inParagraphProperties and token.isElement("jc")
                {
                    let value = token.attribute("val") orelse ""
                    if value == "left" or value == "center" or value == "right"
                    {
                        reader.paragraphStyle += Format.toString("text-align:%;", value)
                    }
                    else if value == "both"
                    {
                        reader.paragraphStyle += "text-align:justify;"
                    }
                    else
                    {
                        reader.limited = true
                    }
                }
                else if reader.inFootnote and reader.inParagraphRunProperties
                {
                    reader.readParagraphRunProperty(ref token)
                }
                else if reader.inFootnote and token.isElement("r")
                {
                    reader.inRun         = true
                    reader.bold          = reader.paragraphBold
                    reader.italic        = reader.paragraphItalic
                    reader.underline     = reader.paragraphUnderline
                    reader.strike        = reader.paragraphStrike
                    reader.complexBold   = reader.paragraphComplexBold
                    reader.complexItalic = reader.paragraphComplexItalic
                    if token.empty
                    {
                        reader.finishRun()
                    }
                }
                else if reader.inFootnote and reader.inRun and token.isElement("rPr")
                {
                    reader.inRunProperties = not token.empty
                }
                else if reader.inFootnote and reader.inRunProperties and token.isElement("rStyle")
                {
                    let value = token.attribute("val") orelse ""
                    if value != "FootnoteReference" and
                       value != "Hyperlink" and
                       value != "Smbolodenotaalpie"
                    {
                        reader.limited = true
                    }
                }
                else if reader.inFootnote and
                        reader.inRunProperties and
                        (token.isElement("sz") or token.isElement("color") or token.isElement("rFonts"))
                {
                    reader.readRunProperty(ref token)
                }
                else if reader.inFootnote and
                        reader.inRunProperties and
                        (token.isElement("bCs") or token.isElement("iCs"))
                {
                    let value   = token.attribute("val") orelse ""
                    let enabled = value != "0" and value != "false" and value != "off"
                    if token.isElement("bCs")
                    {
                        reader.complexBold = enabled
                    }
                    else
                    {
                        reader.complexItalic = enabled
                    }
                }
                else if reader.inFootnote and
                        reader.inRunProperties and
                        (token.isElement("b") or
                         token.isElement("i") or
                         token.isElement("u") or
                         token.isElement("strike"))
                {
                    let value   = token.attribute("val") orelse ""
                    let enabled = value != "0" and value != "false" and value != "off" and value != "none"
                    if token.isElement("b")
                    {
                        reader.bold = enabled
                    }
                    else if token.isElement("i")
                    {
                        reader.italic = enabled
                    }
                    else if token.isElement("u")
                    {
                        reader.underline = enabled
                    }
                    else
                    {
                        reader.strike = enabled
                    }

                    if token.isElement("u") and enabled and value.count and value != "single"
                    {
                        reader.limited = true
                    }
                }
                else if reader.inFootnote and token.isElement("p")
                {
                    reader.inParagraph = true
                    reader.paragraphStyle.clear()
                    reader.paragraphRunCss.clear()
                    reader.paragraphBold          = false
                    reader.paragraphItalic        = false
                    reader.paragraphUnderline     = false
                    reader.paragraphStrike        = false
                    reader.paragraphComplexBold   = false
                    reader.paragraphComplexItalic = false
                    if token.empty
                    {
                        reader.finishParagraph()
                    }
                }
                else if reader.inFootnote and token.isElement("t")
                {
                    reader.inText = not token.empty
                }
                else if reader.inFootnote and reader.inParagraph and token.isElement("tab")
                {
                    // The ruler of the note's paragraph places the tab.
                    reader.paragraphHasTab = true
                    reader.appendInline("\t")
                }
                else if reader.inFootnote and reader.inParagraph and token.isElement("br")
                {
                    reader.appendInline("<br>")
                }
                else if reader.inFootnote and
                        reader.currentType == "continuationSeparator" and
                        token.isElement("continuationSeparator")
                {
                    reader.hasContinuationLine = true
                }
                else if reader.inFootnote and reader.inParagraph and token.isElement("noBreakHyphen")
                {
                    reader.appendInline("&#8209;")
                }
                else if reader.inFootnote and token.isElement("proofErr")
                {
                    // Spelling markers have no visible representation in the document.
                }
                else if reader.inFootnote and token.isElement("footnoteRef")
                {
                    // The surrounding viewer renders the note number as a superscript.
                }
                else if reader.inFootnote and token.isElement("autoSpaceDE")
                {
                    // This affects East Asian punctuation spacing; the footnote text remains legible.
                }
                else if reader.inFootnote and
                        reader.inRunProperties and
                        (token.isElement("lang") or token.isElement("autoSpaceDE"))
                {
                    // Language and East Asian spacing metadata does not change the stored text.
                }
                else if reader.inFootnote and
                        (token.isElement("tbl") or
                         token.isElement("drawing") or
                         token.isElement("pict") or
                         token.isElement("fldChar") or
                         token.isElement("instrText") or
                         token.isElement("commentReference"))
                {
                    reader.limited = true
                }
                else if reader.inFootnote and reader.inRunProperties
                {
                    reader.limited = true
                }
            }
            else if token.kind == .Text and reader.inFootnote and reader.inParagraph and reader.inText
            {
                if reader.currentType == "continuationSeparator" and Latin1.trim(token.text).count
                {
                    reader.hasSeparatorText = true
                }

                if reader.inRun
                {
                    if reader.complexBold or reader.complexItalic
                    {
                        for byte in token.text where byte >= 128
                        {
                            reader.limited = true
                        }
                    }

                    Package.appendHtmlEscaped(ref reader.run, token.text)
                }
                else
                {
                    Package.appendHtmlEscaped(ref reader.paragraph, token.text)
                }
            }
            else if token.kind == .End
            {
                if token.isElement("t")
                {
                    reader.inText = false
                }
                else if token.isElement("hyperlink") and reader.inHyperlink
                {
                    reader.paragraph   += "</a>"
                    reader.inHyperlink = false
                }
                else if token.isElement("rPr")
                {
                    reader.inRunProperties = false
                    reader.inParagraphRunProperties = false
                }
                else if token.isElement("pPr")
                {
                    reader.inParagraphProperties = false
                }
                else if token.isElement("r")
                {
                    reader.finishRun()
                }
                else if token.isElement("p")
                {
                    reader.finishParagraph()
                }
                else if token.isElement("footnote")
                {
                    try reader.finishFootnote()
                }
            }
        }

        if scan.damaged or reader.inFootnote or reader.inParagraph or (source.count and not sawRoot)
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return #move reader.catalog
    }

    mtd const lookup(id: string)->FootnoteResult
    {
        for ref note in .notes where note.id == id
        {
            return FootnoteResult{note.html, true, note.limited}
        }

        return {}
    }

    mtd const continuationRule()->string => .continuationSeparator.count ? .continuationSeparator.toString() : "<hr>"
}
