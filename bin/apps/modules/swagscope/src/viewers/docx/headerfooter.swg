#global internal
#global namespace Viewers.Docx

using Core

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
    paragraphFormat:       ParagraphFormat
    runFormat:             RunFormat
    styles:                *const StyleCatalog
    inParagraph:           bool
    inParagraphProperties: bool
    inRun:                 bool
    inRunProperties:       bool
    inText:                bool
    inInstruction:         bool
    fieldOpen:             bool
    fieldResult:           bool
    fieldInstruction:      String
    fieldText:             String
    limited:               bool
}

impl HeaderFooterReader
{
    mtd finishField()
    {
        let instruction = Latin1.trim(.fieldInstruction.toString())
        if instruction == "PAGE"
        {
            .appendField("{{SWAGSCOPE_PAGE}}")
        }
        else if instruction == "NUMPAGES"
        {
            .appendField("{{SWAGSCOPE_NUMPAGES}}")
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

    mtd finishParagraph()
    {
        if not .inParagraph
        {
            return
        }

        .html += "<p"
        let hasTabs = .paragraphFormat.tabCount and Utf8.contains(.paragraph, "<span data-docx-header-tab=\"true\"></span>")
        var css     = .paragraphFormat.css()
        if hasTabs
        {
            css += "display:flex;justify-content:space-between;"
        }

        if not css.isEmpty()
        {
            .html += " style=\""
            Package.appendHtmlEscaped(ref .html, css)
            .html += "\""
        }

        .html += ">"
        var content = String.from(.paragraph)
        if hasTabs
        {
            var tabbed: String
            var offset = 0_u64
            let marker = "<span data-docx-header-tab=\"true\"></span>"
            tabbed += "<span>"
            while offset < content.count
            {
                let found = Utf8.indexOf(content[offset to], marker)
                if found == Swag.U64.Max
                {
                    tabbed += content[offset to]
                    tabbed += "</span>"
                    break
                }

                let at = offset + found
                if at > offset
                {
                    tabbed += content[offset until at]
                }

                tabbed += "</span><span>"
                offset = at + marker.count
                if offset == content.count
                {
                    tabbed += "</span>"
                    break
                }
            }

            content = #move tabbed
        }
        else
        {
            content.replace("<span data-docx-header-tab=\"true\"></span>", "&emsp;")
        }

        .html += content
        .html += "</p>"
        .paragraph.clear()
        .inParagraph = false
    }

    // Reads text-only paragraph content without interpreting fields or embedded objects.
    func parse(source: string)->HeaderFooterContent fail
    {
        var styles: StyleCatalog
        return try .parseWithStyles(source, ref styles)
    }

    func parseWithStyles(source: string, styles: *const StyleCatalog)->HeaderFooterContent fail
    {
        var scan   = Package.Scanner.create(source)
        var token: Package.Token
        var reader = HeaderFooterReader{styles}
        var theme  = Package.OfficeTheme.defaults()
        var roots  = 0
        while scan.next(ref token)
        {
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
                    reader.paragraph += "<span data-docx-header-tab=\"true\"></span>"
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
                    reader.inRunProperties = false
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
