#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Odp

using Core

private struct Inline
{
    run: Docx.RunFormat
}

// The formatting that a drawing object gives its paragraphs at one outline level.
struct TextLevel
{
    run:       Docx.RunFormat
    paragraph: Docx.ParagraphFormat
}

// An open list and the item whose label has yet to be shown.
private struct TextList
{
    ordered:  bool
    style:    u64 = Swag.U64.Max
    pending:  bool
    numbered: bool
    value:    u32
}

// Slide text uses viewport-relative type so authored sizes scale with the fitted canvas.
struct Text
{
    html:          String
    plain:         String
    hasPageNumber: bool
    limited:       bool
    listed:        bool     // The text has a list.
}

func readText(source: string, styles: *const Odf.StyleCatalog, base: Docx.RunFormat, width: f32, readerStyle = false, automaticColor: string = "000000", slideNumber = 0_u64, decimalNumbering = true, alignment: string = "", levels: [..] const TextLevel = [], listStyle: string = "")->Text fail
{
    var result:  Text
    var scan        = Package.Scanner.create(source)
    var token:   Package.Token
    var run         = base
    var stack:   Array!{Inline}
    var text:    String
    var inParagraph = false
    var depth       = 0_u64
    var skip        = Swag.U64.Max
    var lists:   Array!{TextList}
    var numbers: Odf.ListNumbers
    var after       = 0_s32     // The space below the previous paragraph, in twips.
    var paragraphs  = 0_u64
    var opened      = 0_u64
    let toView      = 96 / 72.0_f64 / cast(f64, width) * 100     // Points to hundredths of the canvas width.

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

    // A paragraph without text keeps the height of its line.
    func keepLine(result: *Text, run: Docx.RunFormat, width: f32, opened: u64)
    {
        if result.html.count == opened
        {
            let pixels = cast(f32, run.size ? run.size : 36) / 2 * 4 / 3
            result.html += Format.toString("<span style=\"font-size:%{f4}vw;\">&nbsp;</span>", pixels / width * 100)
        }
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

                    var format: Docx.ParagraphFormat
                    run = base
                    if levels.count
                    {
                        let level = ref levels[Math.min(lists.isEmpty() ? 0_u64 : lists.count - 1, levels.count - 1)]
                        run    = level.run
                        format = level.paragraph
                    }

                    if alignment.count
                    {
                        format.alignment = alignment
                    }

                    let named      = token.attribute("style-name") orelse ""
                    let properties = styles.lookup(named, .Paragraph)
                    properties.applyRun(ref run)
                    format.overlay(ref properties.paragraph)
                    result.limited = result.limited or properties.limited
                    var css:   String
                    var label: String
                    if format.alignment.count
                    {
                        css += Format.toString("text-align:%", format.alignment)
                    }

                    if not readerStyle
                    {
                        if paragraphs
                        {
                            // The line of an empty paragraph counts once another follows it.
                            let close = "</p>"
                            if result.html.count == opened + close.count
                            {
                                result.html.remove(opened, close.count)
                                keepLine(ref result, run, width, opened)
                                result.html += close
                            }
                        }

                        var spot: Odf.LabelPlace
                        spot.left  = cast(f64, format.left) / 20
                        spot.first = cast(f64, format.first) / 20
                        if not lists.isEmpty()
                        {
                            let depth = lists.count - 1
                            let list  = lists.backPtr()
                            var plain: Odf.ListStyle
                            let style = list.style == Swag.U64.Max ? ref plain : ref styles.labels[list.style]
                            let level = style.level(depth)
                            let first = spot.first
                            spot = level.place(spot.left, spot.first, (format.indentMask & 1) != 0, (format.indentMask & 4) != 0)
                            if list.pending
                            {
                                numbers.advance(style, depth, list.value, list.numbered)
                                let mark = style.label(ref numbers, depth)
                                if mark.isEmpty()
                                {
                                    spot.first = first
                                }
                                else
                                {
                                    var look: Docx.RunFormat = level.labelRun(run)
                                    let size = cast(f64, look.size ? look.size : 36) / 2
                                    look.size = 0
                                    if look.color == "auto"
                                    {
                                        look.color = automaticColor
                                    }

                                    var escaped: String
                                    Package.appendHtmlEscaped(ref escaped, mark)
                                    label = Format.toString("<span style=\"display:inline-block;text-indent:0;min-width:%{f4}vw;font-size:%{f4}vw;\">", spot.room * toView, size * toView)
                                    look.appendHtml(ref label, escaped)
                                    label += spot.room > 0 ? "</span>" : "&nbsp;</span>"
                                }
                            }
                            else
                            {
                                spot.first = 0
                            }
                        }

                        // Two paragraphs are as far apart as the larger of the spaces between them.
                        // The first one starts at the top of its frame.
                        let before = paragraphs ? Math.max(Math.max(format.before, 0), after) : 0
                        for name, index in ["margin-top", "margin-left", "margin-right", "text-indent"]
                        {
                            let room = index == 0 ? cast(f64, before) / 20 : index == 1 ? spot.left : index == 2 ? cast(f64, format.right) / 20 : spot.first
                            if Math.abs(room) >= 0.05
                            {
                                css += css.isEmpty() ? "" : ";"
                                css += Format.toString("%:%{f4}vw", name, room * toView)
                            }
                        }

                        after = Math.max(format.after, 0)
                        if run.size and run.size != base.size
                        {
                            // The height of a line follows the paragraph and not the frame.
                            css += Format.toString("%font-size:%{f4}vw", css.isEmpty() ? "" : ";", cast(f64, run.size) / 2 * toView)
                        }

                        if format.line > 0 and format.line != 240 and format.lineRule == "auto"
                        {
                            css += Format.toString("%line-height:%{f4}", css.isEmpty() ? "" : ";", cast(f32, format.line) / 240 * Pptx.SlideLineHeight)
                        }
                        else if format.line > 0 and format.lineRule == "exact"
                        {
                            css += Format.toString("%line-height:%{f4}vw", css.isEmpty() ? "" : ";", cast(f64, format.line) / 20 * toView)
                        }
                    }

                    if not lists.isEmpty()
                    {
                        lists.backPtr().pending = false
                    }

                    result.html += css.isEmpty() ? String.from("<p>") : Format.toString("<p style=\"%\">", css)
                    opened      = result.html.count
                    result.html += label
                    paragraphs  += 1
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

                        for _ in count
                        {
                            text += "\u00A0"
                        }
                    }
                }
                else if token.isElement("list")
                {
                    let name = token.attribute("style-name") orelse ""
                    var list: TextList
                    list.style = name.count ? styles.labelsOf(name) : lists.isEmpty() ? styles.labelsOf(listStyle) : lists.back().style
                    if lists.isEmpty() and token.attribute("continue-numbering") != "true"
                    {
                        numbers = {}
                    }

                    let entry = styles.lists.tryFind(String.from(name))
                    list.ordered = entry and entry.value
                    lists.add(list)
                    result.listed = true
                    if readerStyle
                    {
                        result.html += list.ordered ? "<ol>" : "<ul>"
                    }
                }
                else if token.isElement("list-item")
                {
                    if let list = lists.isEmpty() ? null : lists.backPtr()
                    {
                        let value = catch StrConv.toU32(token.attribute("start-value") orelse "") orelse Swag.U32.Max
                        list.pending  = true
                        list.numbered = value != Swag.U32.Max
                        list.value    = list.numbered ? value : 0
                    }

                    if readerStyle
                    {
                        result.html += "<li>"
                    }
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
                    if readerStyle
                    {
                        result.html += "</li>"
                    }
                }
                else if token.isElement("list") and not lists.isEmpty()
                {
                    let list = lists.popBack()
                    if readerStyle
                    {
                        result.html += list.ordered ? "</ol>" : "</ul>"
                    }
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
