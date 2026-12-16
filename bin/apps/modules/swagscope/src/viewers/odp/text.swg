#global internal
#global namespace Viewers.Odp

using Core

private struct Inline
{
    run: Docx.RunFormat
}

// Slide text uses viewport-relative type so authored sizes scale with the fitted canvas.
struct Text
{
    html:          String
    plain:         String
    hasPageNumber: bool
    limited:       bool
}

func readText(source: string, styles: *const Odf.StyleCatalog, base: Docx.RunFormat, width: f32, readerStyle = false, automaticColor: string = "000000", slideNumber = 0_u64, decimalNumbering = true, alignment: string = "")->Text fail
{
    var result: Text
    var scan        = Package.Scanner.create(source)
    var token:  Package.Token
    var run         = base
    var stack:  Array!{Inline}
    var text:   String
    var inParagraph = false
    var depth       = 0_u64
    var skip        = Swag.U64.Max
    var lists:  Array!{bool}

    func flush(result: *Text, text: *String, run: Docx.RunFormat, width: f32, readerStyle: bool, automaticColor: string)
    {
        if text.isEmpty()
        {
            return
        }

        if run.hidden != .On
        {
            result.plain += deref text
            var escaped: String
            Package.appendHtmlEscaped(ref escaped, deref text)
            let pixels = cast(f32, run.size ? run.size : 36) / 2 * 4 / 3
            if not readerStyle
            {
                result.html += Format.toString("<span style=\"font-size:%{f4}vw;\">", pixels / width * 100)
            }

            var inner = run
            inner.size = 0
            if readerStyle
            {
                inner.family.clear()
                inner.color.clear()
                inner.highlight.clear()
            }
            else if inner.color == "auto"
            {
                inner.color = automaticColor
            }

            inner.appendHtml(ref result.html, escaped)
            if not readerStyle
            {
                result.html += "</span>"
            }
        }

        text.clear()
    }

    while scan.next(ref token)
    {
        if token.kind == .Start
        {
            depth += 1
            if skip == Swag.U64.Max
            {
                if token.isElement("notes") or
                   token.isElement("annotation") or
                   token.isElement("scripts") or
                   token.isElement("binary-data") or
                   token.isElement("event-listeners")
                {
                    skip = depth
                }
                else if token.isElement("p") or token.isElement("h")
                {
                    if inParagraph
                    {
                        fail Errors.InvalidFormatError{texts().err_Invalid}
                    }

                    run = base
                    let properties = styles.lookup(token.attribute("style-name") orelse "", .Paragraph)
                    properties.applyRun(ref run)
                    result.limited = result.limited or properties.limited
                    result.html    += "<p"
                    if not properties.paragraph.alignment.isEmpty()
                    {
                        result.html += Format.toString(" style=\"text-align:%\"", properties.paragraph.alignment)
                    }
                    else if alignment.count
                    {
                        result.html += Format.toString(" style=\"text-align:%\"", alignment)
                    }

                    result.html += ">"
                    inParagraph = true
                }
                else if inParagraph
                {
                    if token.isElement("span")
                    {
                        flush(ref result, ref text, run, width, readerStyle, automaticColor)
                        stack.add(Inline{run})
                        let properties = styles.lookup(token.attribute("style-name") orelse "", .Text)
                        properties.applyRun(ref run)
                        result.limited = result.limited or properties.limited
                    }
                    else if token.isElement("line-break")
                    {
                        flush(ref result, ref text, run, width, readerStyle, automaticColor)
                        result.html  += "<br>"
                        result.plain += "\n"
                    }
                    else if token.isElement("tab")
                    {
                        text += "\t"
                    }
                    else if slideNumber and token.isElement("page-number")
                    {
                        result.hasPageNumber = true
                        let fixed  = token.attribute("fixed") orelse "false"
                        let format = token.attribute("num-format") orelse (decimalNumbering ? "1" : "")
                        if (fixed == "false" or fixed == "0") and
                           format == "1" and
                           (token.attribute("select-page") orelse "current") == "current" and
                           (token.attribute("page-adjust") orelse "0") == "0"
                        {
                            text += Format.toString("%", slideNumber)
                            skip = depth
                        }
                    }
                    else if token.isElement("s")
                    {
                        let count = catch StrConv.toU32(token.attribute("c") orelse "1") orelse 0
                        if count > 8192
                        {
                            fail Errors.OverflowError{texts().err_TooLarge}
                        }

                        for count
                        {
                            text += "\u00A0"
                        }
                    }
                }
                else if token.isElement("list")
                {
                    let entry   = styles.lists.tryFind(String.from(token.attribute("style-name") orelse ""))
                    let ordered = entry and entry.value
                    lists.add(ordered)
                    result.html += ordered ? "<ol>" : "<ul>"
                }
                else if token.isElement("list-item")
                {
                    result.html += "<li>"
                }
            }
        }
        else if token.kind == .Text and inParagraph and skip == Swag.U64.Max
        {
            text += token.text
        }

        if text.count + result.html.count > 1024 * 1024
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        if token.kind == .End or token.empty
        {
            if skip == depth
            {
                skip = Swag.U64.Max
            }
            else if skip == Swag.U64.Max
            {
                if token.isElement("span") and not stack.isEmpty()
                {
                    flush(ref result, ref text, run, width, readerStyle, automaticColor)
                    run = stack.popBack().run
                }
                else if (token.isElement("p") or token.isElement("h")) and inParagraph
                {
                    flush(ref result, ref text, run, width, readerStyle, automaticColor)
                    result.html  += "</p>"
                    result.plain += "\n"
                    inParagraph  = false
                }
                else if token.isElement("list-item")
                {
                    result.html += "</li>"
                }
                else if token.isElement("list") and not lists.isEmpty()
                {
                    result.html += lists.popBack() ? "</ol>" : "</ul>"
                }
            }

            depth -= 1
        }
    }

    if scan.damaged or inParagraph or not stack.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    return result
}
