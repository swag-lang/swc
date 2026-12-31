#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Docx

using Core

private const HeaderTabMarker = "<span data-docx-header-tab=\"true\"></span>"

// Converts a simple Word header or footer part into readable paragraphs.
struct HeaderFooterContent
{
    html:    String
    limited: bool
}

struct HeaderFooterReader
{
    html:                  String
    paragraph:             String
    marginCenter:          u64 = Swag.U64.Max
    marginRight:           u64 = Swag.U64.Max
    paragraphFormat:       ParagraphFormat
    runFormat:             RunFormat
    #[Swag.View]
    styles:                *const StyleCatalog
    inParagraph:           bool
    inParagraphProperties: bool
    inMarkProperties:      bool     // Inside the character properties of the paragraph mark.
    inRun:                 bool
    inRunProperties:       bool
    inText:                bool
    inInstruction:         bool
    fieldOpen:             bool
    fieldResult:           bool
    fieldInstruction:      String
    fieldText:             String
    defaultTabStop:        s32 = 709     // The distance between the default tab stops past the ruler, in twips.
    limited:               bool
    equation:              EquationReader
}

// Word commonly saves the decimal page number with its formatting switches.
// Keep the cached result for field formats the reader cannot produce.
private func pageFieldMarker(instruction: string)->string
{
    let name = Tokenize.prefixToWhitespace(instruction)
    let page = Utf8.compare(name, "PAGE", .Latin1NoCase) == 0
    if not page and Utf8.compare(name, "NUMPAGES", .Latin1NoCase) != 0
    {
        return ""
    }

    var switches = Latin1.trim(instruction[name.count to])
    while switches.count
    {
        let flag = Tokenize.prefixToWhitespace(switches)
        if flag != "\\*"
        {
            return ""
        }

        let argument = Latin1.trim(switches[flag.count to])
        let format   = Tokenize.prefixToWhitespace(argument)
        if Utf8.compare(format, "Arabic", .Latin1NoCase) != 0 and
           Utf8.compare(format, "MERGEFORMAT", .Latin1NoCase) != 0
        {
            return ""
        }

        switches = Latin1.trim(argument[format.count to])
    }

    return page ? "{{SWAGSCOPE_PAGE}}" : "{{SWAGSCOPE_NUMPAGES}}"
}

impl HeaderFooterReader
{
    mtd finishField()
        where ends .paragraph
    {
        let marker = pageFieldMarker(Latin1.trim(.fieldInstruction.toString()))
        if marker.count
        {
            .appendField(marker)
        }
        else
        {
            .paragraph += .fieldText
            .limited   = true
        }

        .fieldOpen   = false
        .fieldResult = false
        .fieldInstruction.clear()
        .fieldText.clear()
    }

    mtd appendField(value: string)
        where ends .paragraph
    {
        if .inRun
        {
            .runFormat.appendHtml(ref .paragraph, value)
        }
        else
        {
            .paragraph += value
        }
    }

    private mtd readMarginTab(token: *const Package.Token)
    {
        let relativeTo = token.attribute("relativeTo") orelse ""
        let leader     = token.attribute("leader") orelse "none"
        if relativeTo == "margin" and leader == "none"
        {
            switch token.attribute("alignment") orelse ""
            {
            case "center" where .marginCenter == Swag.U64.Max and .marginRight == Swag.U64.Max:
                .marginCenter = .paragraph.count
                return

            case "right" where .marginRight == Swag.U64.Max:
                .marginRight = .paragraph.count
                return
            }
        }

        .paragraph += "&emsp;"
        .limited   = true
    }

    private mtd appendMarginSegment(value, alignment: string)
    {
        var content = String.from(value)
        content.replace(HeaderTabMarker, "&emsp;")
        .html += Format.toString("<span style=\"text-align:%;\">%</span>", alignment, content)
    }

    private mtd appendMarginTabRow()
    {
        let content = .paragraph.toString()
        let right   = Math.min(.marginRight, content.count)
        let center  = Math.min(.marginCenter, right)
        .appendMarginSegment(content[until center], "left")
        .appendMarginSegment(content[center until right], "center")
        .appendMarginSegment(content[right to], "right")
    }

    mtd finishParagraph()
        where ends .html
        where ends .paragraph
    {
        if not .inParagraph
        {
            return
        }

        .html += "<p"
        let hasMarginTabs = .marginCenter != Swag.U64.Max or .marginRight != Swag.U64.Max
        let hasTabs       = .paragraphFormat.tabCount and Utf8.contains(.paragraph, HeaderTabMarker)
        if hasMarginTabs
        {
            // Position against the page's padded content box, including when it narrows.
            .paragraphFormat.indentMask = 0
        }

        var css = .paragraphFormat.css()
        if hasMarginTabs
        {
            css += "display:grid;grid-template-columns:repeat(3,minmax(0,1fr));overflow-wrap:anywhere;"
        }
        else if hasTabs
        {
            css += .paragraphFormat.tabRuler(.defaultTabStop)
        }

        if not css.isEmpty()
        {
            .html += " style=\""
            Package.appendHtmlEscaped(ref .html, css)
            .html += "\""
        }

        .html += ">"
        if hasMarginTabs
        {
            .appendMarginTabRow()
        }
        else if hasTabs
        {
            // The ruler of the paragraph places each tab character.
            .paragraph.replace(HeaderTabMarker, "\t")
            .html += .paragraph
        }
        else
        {
            .paragraph.replace(HeaderTabMarker, "&emsp;")
            .html += .paragraph
        }

        .html += "</p>"
        .paragraph.clear()
        .inParagraph  = false
        .marginCenter = Swag.U64.Max
        .marginRight  = Swag.U64.Max
    }

    // Reads text-only paragraph content without interpreting fields or embedded objects.
    func parse(source: string)->HeaderFooterContent fail
    {
        var styles: StyleCatalog
        return try .parseWithStyles(source, ref styles)
    }

    func parseWithStyles(source: string, styles: *const StyleCatalog, defaultTabStop = 709_s32)->HeaderFooterContent fail
    {
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        var reader = HeaderFooterReader{styles: styles, defaultTabStop: defaultTabStop}
        var theme  = Package.OfficeTheme.defaults()
        var roots  = 0
        while scan.next(ref token)
        {
            if reader.equation.active()
            {
                if reader.equation.read(ref token)
                {
                    reader.appendField(reader.equation.html())
                    reader.limited = reader.limited or reader.equation.limited
                }

                continue
            }

            if reader.inParagraph and
               not reader.inParagraphProperties and
               not reader.inRunProperties and
               opensEquation(ref token)
            {
                reader.equation.begin(ref token)
                continue
            }

            if token.kind == .Start
            {
                if roots == 0
                {
                    if not token.isElement("hdr") and not token.isElement("ftr")
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    roots += 1
                }

                if token.isElement("p")
                {
                    reader.inParagraph     = true
                    reader.paragraphFormat = {}
                    if token.empty
                    {
                        reader.finishParagraph()
                    }
                }
                else if token.isElement("pPr") and reader.inParagraph
                {
                    reader.inParagraphProperties = not token.empty
                }
                else if token.isElement("r") and reader.inParagraph
                {
                    reader.inRun     = true
                    reader.runFormat = {}
                }
                else if token.isElement("rPr") and reader.inRun
                {
                    reader.inRunProperties = not token.empty
                }
                else if reader.inRunProperties
                {
                    reader.runFormat.read(ref token, ref theme)
                }
                else if reader.inParagraphProperties and (reader.inMarkProperties or token.isElement("rPr"))
                {
                    reader.inMarkProperties = reader.inMarkProperties or not token.empty
                }
                else if reader.inParagraphProperties
                {
                    if token.isElement("pStyle")
                    {
                        let id = token.attribute("val") orelse ""
                        if let style = styles.lookup(id, .Paragraph)
                        {
                            reader.paragraphFormat.overlay(ref style.paragraph)
                        }
                        else if styles.loaded
                        {
                            reader.limited = true
                        }
                    }
                    else
                    {
                        reader.paragraphFormat.read(ref token)
                    }
                }
                else if token.isElement("t")
                {
                    reader.inText = not token.empty
                }
                else if token.isElement("instrText")
                {
                    reader.inInstruction = not token.empty
                }
                else if token.isElement("fldChar")
                {
                    let kind = token.attribute("fldCharType") orelse ""
                    if kind == "begin"
                    {
                        reader.fieldOpen   = true
                        reader.fieldResult = false
                        reader.fieldInstruction.clear()
                        reader.fieldText.clear()
                    }
                    else if kind == "separate" and reader.fieldOpen
                    {
                        reader.fieldResult = true
                    }
                    else if kind == "end" and reader.fieldOpen
                    {
                        reader.finishField()
                    }
                    else
                    {
                        reader.limited = true
                    }
                }
                else if token.isElement("fldSimple")
                {
                    let instruction = token.attribute("instr") orelse ""
                    reader.fieldOpen        = not token.empty
                    reader.fieldResult      = not token.empty
                    reader.fieldInstruction = instruction
                    reader.fieldText.clear()
                    if token.empty
                    {
                        reader.finishField()
                    }
                }
                else if token.isElement("tab") and reader.inParagraph
                {
                    reader.paragraph += HeaderTabMarker
                }
                else if token.isElement("ptab") and reader.inParagraph
                {
                    reader.readMarginTab(ref token)
                }
                else if token.isElement("br") and reader.inParagraph
                {
                    reader.paragraph += "<br>"
                }
                else if token.isElement("tbl") or
                        token.isElement("drawing") or
                        token.isElement("pict")
                {
                    reader.limited = true
                }
            }
            else if token.kind == .Text and reader.inParagraph and reader.inInstruction
            {
                reader.fieldInstruction += token.text
            }
            else if token.kind == .Text and reader.inParagraph and reader.inText
            {
                if reader.fieldOpen and reader.fieldResult
                {
                    Package.appendHtmlEscaped(ref reader.fieldText, token.text)
                }
                else if reader.inRun
                {
                    var value: String
                    Package.appendHtmlEscaped(ref value, token.text)
                    reader.runFormat.appendHtml(ref reader.paragraph, value)
                    reader.limited = reader.limited or reader.runFormat.limited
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
                else if token.isElement("instrText")
                {
                    reader.inInstruction = false
                }
                else if token.isElement("pPr")
                {
                    reader.inParagraphProperties = false
                }
                else if token.isElement("rPr")
                {
                    reader.inRunProperties  = false
                    reader.inMarkProperties = false
                }
                else if token.isElement("r")
                {
                    reader.inRun = false
                }
                else if token.isElement("fldSimple") and reader.fieldOpen
                {
                    reader.finishField()
                }
                else if token.isElement("p")
                {
                    reader.finishParagraph()
                }
            }
        }

        if scan.damaged or reader.inParagraph or roots != 1
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return HeaderFooterContent{#move reader.html, reader.limited}
    }
}
