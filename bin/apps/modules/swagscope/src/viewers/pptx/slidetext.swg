#global internal
#global namespace Viewers.Pptx

using Core

// A safe reading projection of one slide or shape, including bounded raster pictures.
struct SlideText
{
    html:               String
    plainText:          String
    omittedImages:      u64
    requiresSimplified: bool
}

private struct RunStyle
{
    bold:      bool
    italic:    bool
    underline: bool
    strike:    bool
    size:      u32
    color:     String
    family:    String
}

private impl RunStyle
{
    mtd append(paragraph, run: *String, pageWidth: f32, readerStyle: bool)
    {
        if not readerStyle and (.size or not .color.isEmpty() or not .family.isEmpty())
        {
            deref paragraph += "<span style=\""
            if .size
            {
                let pixels = cast(f32, Math.clamp(.size, 100_u32, 40000)) / 100 * 96 / 72
                deref paragraph += Format.toString("font-size:%{f4}vw;", pixels / pageWidth * 100)
            }

            if not .color.isEmpty()
            {
                deref paragraph += Format.toString("color:#%;", .color)
            }

            if not .family.isEmpty()
            {
                deref paragraph += Format.toString("font-family:'%';", .family)
            }

            deref paragraph += "\">"
        }

        if .bold
        {
            deref paragraph += "<b>"
        }

        if .italic
        {
            deref paragraph += "<i>"
        }

        if .underline
        {
            deref paragraph += "<u>"
        }

        if .strike
        {
            deref paragraph += "<s>"
        }

        deref paragraph += deref run
        if .strike
        {
            deref paragraph += "</s>"
        }

        if .underline
        {
            deref paragraph += "</u>"
        }

        if .italic
        {
            deref paragraph += "</i>"
        }

        if .bold
        {
            deref paragraph += "</b>"
        }

        if not readerStyle and (.size or not .color.isEmpty() or not .family.isEmpty())
        {
            deref paragraph += "</span>"
        }

        (deref run).clear()
    }
}

impl SlideText
{
    func parse(source: string, images: *Package.ImageCatalog, theme: *const SlideTheme, pageWidth: f32, readerStyle = false)->SlideText fail
    {
        func readPictureExtent(token: *const Package.Token, width, height: *u32)
        {
            let cx = catch StrConv.toU64(token.attribute("cx") orelse "") { return; }
            let cy = catch StrConv.toU64(token.attribute("cy") orelse "") { return; }
            if cx >= 9525 and cy >= 9525 and cx <= 39_014_400 and cy <= 39_014_400
            {
                deref width  = cast(u32, (cx + 4762) / 9525)
                deref height = cast(u32, (cy + 4762) / 9525)
            }
        }

        var result:              #returntype
        var scan                        = Package.Scanner.create(source)
        var token:               Package.Token
        var inText                      = false
        var inParagraph                 = false
        var inParagraphProperties       = false
        var currentAutoNum              = false
        var currentAutoNumType:  String
        var currentAutoNumValue         = 0_u32
        var previousAutoNum             = false
        var previousAutoNumType: String
        var nextAutoNumValue            = 1_u32
        var bulletFont:           String
        var bulletColor:          String
        var inBulletColor                 = false
        var inRun                       = false
        var runStyle:            RunStyle
        var inRunProperties             = false
        var inRunFill                   = false
        var inRunColor                  = false
        var alignment:           string = ""
        var paragraph:           String
        var run:                 String
        var inPicture                   = false
        var pictureId:           String
        var pictureDescription:  String
        var pictureWidth:        u32
        var pictureHeight:       u32
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("p")
                {
                    inParagraph = true
                    paragraph.clear()
                    alignment      = ""
                    currentAutoNum = false
                    currentAutoNumType.clear()
                    currentAutoNumValue = 0
                    bulletFont.clear()
                    bulletColor.clear()
                }
                else if inParagraph and token.isElement("pPr")
                {
                    inParagraphProperties = not token.empty
                    let value = token.attribute("algn") orelse ""
                    if value == "ctr"
                    {
                        alignment = "center"
                    }
                    else if value == "r"
                    {
                        alignment = "right"
                    }
                    else if value == "just" or value == "dist"
                    {
                        alignment = "justify"
                    }
                }
                else if inParagraphProperties and token.isElement("buFont")
                {
                    bulletFont = String.from(token.attribute("typeface") orelse "")
                }
                else if inParagraphProperties and token.isElement("buClr")
                {
                    inBulletColor = not token.empty
                }
                else if inBulletColor and token.isElement("srgbClr")
                {
                    let value = token.attribute("val") orelse ""
                    if Package.isRgbHex(value)
                    {
                        bulletColor = String.from(value)
                    }
                }
                else if inParagraphProperties and token.isElement("buChar")
                {
                    var value = String.from(token.attribute("char") orelse "•")
                    if bulletFont == "Wingdings" and value == "§"
                    {
                        value = "▪"
                    }

                    if value.count > 0 and value.count <= 8
                    {
                        result.plainText += value
                        result.plainText += " "
                        if not bulletColor.isEmpty()
                        {
                            paragraph += Format.toString("<span style=\"color:#%;\">", bulletColor)
                        }

                        Package.appendHtmlEscaped(ref paragraph, value)
                        if not bulletColor.isEmpty()
                        {
                            paragraph += "</span>"
                        }

                        paragraph += " "
                    }
                }
                else if inParagraphProperties and token.isElement("buAutoNum")
                {
                    let type = token.attribute("type") orelse "arabicPeriod"
                    if type == "arabicPeriod" or
                       type == "arabicParen" or
                       type == "arabicParenR" or
                       type == "arabicPlain"
                    {
                        currentAutoNum     = true
                        currentAutoNumType = String.from(type)
                        if let startAt = token.attribute("startAt")
                        {
                            currentAutoNumValue = catch StrConv.toU32(startAt) orelse 1
                        }
                        else if previousAutoNum and previousAutoNumType == type
                        {
                            currentAutoNumValue = nextAutoNumValue
                        }
                        else
                        {
                            currentAutoNumValue = 1
                        }

                        if currentAutoNumValue == 0 or currentAutoNumValue > 1_000_000
                        {
                            currentAutoNumValue = 1
                        }

                        nextAutoNumValue = currentAutoNumValue + 1
                        let number = Format.toString("%", currentAutoNumValue)
                        var label: String
                        if type == "arabicParen"
                        {
                            label += "("
                        }

                        label += number
                        if type == "arabicPeriod"
                        {
                            label += "."
                        }
                        else if type == "arabicParen" or type == "arabicParenR"
                        {
                            label += ")"
                        }

                        label += " "
                        result.plainText += label
                        Package.appendHtmlEscaped(ref paragraph, label)
                    }
                    else
                    {
                        result.requiresSimplified = true
                        result.plainText += "• "
                        paragraph        += "• "
                    }
                }
                else if inParagraph and token.isElement("r")
                {
                    inRun = true
                    run.clear()
                    runStyle = {}
                }
                else if inRun and token.isElement("rPr")
                {
                    let b = token.attribute("b") orelse "0"
                    let i = token.attribute("i") orelse "0"
                    runStyle.bold      = b == "1" or b == "true" or b == "on"
                    runStyle.italic    = i == "1" or i == "true" or i == "on"
                    runStyle.underline = token.attribute("u") != null and token.attribute("u") != "none"
                    runStyle.strike    = token.attribute("strike") != null and token.attribute("strike") != "noStrike"
                    runStyle.size      = catch StrConv.toU32(token.attribute("sz") orelse "") orelse 0
                    inRunProperties    = not token.empty
                }
                else if inRunProperties and token.isElement("solidFill")
                {
                    inRunFill = not token.empty
                }
                else if inRunProperties and (token.isElement("latin") or token.isElement("cs"))
                {
                    let family = theme.fontFamily(token.attribute("typeface") orelse "")
                    if token.isElement("latin") or runStyle.family.isEmpty()
                    {
                        runStyle.family = family
                    }
                }
                else if inRunFill and (token.isElement("srgbClr") or token.isElement("schemeClr"))
                {
                    let value = token.attribute("val") orelse ""
                    let color = token.isElement("schemeClr") ? theme.color(value) : String.from(value)
                    if Package.isRgbHex(color)
                    {
                        runStyle.color = color
                    }

                    inRunColor = not token.empty
                }
                else if inRunColor and (token.isElement("tint") or token.isElement("shade") or token.isElement("alpha"))
                {
                    let amount = catch StrConv.toU32(token.attribute("val") orelse "") orelse Swag.U32.Max
                    if amount <= 100_000
                    {
                        runStyle.color = theme.transformColor(runStyle.color, amount, token.isElement("tint") or token.isElement("alpha"))
                    }
                }
                else if token.isElement("t")
                {
                    inText = true
                }
                else if token.isElement("br")
                {
                    result.plainText += '\n'_u8
                    if inRun
                    {
                        run += "<br>"
                    }
                    else
                    {
                        paragraph += "<br>"
                    }
                }
                else if token.isElement("pic")
                {
                    inPicture = true
                    pictureId.clear()
                    pictureDescription.clear()
                    pictureWidth  = 0
                    pictureHeight = 0
                }
                else if inPicture and token.isElement("blip")
                {
                    if let id = token.attribute("r:embed") orelse token.attribute("embed")
                    {
                        pictureId = String.from(id)
                    }
                }
                else if inPicture and token.isElement("cNvPr")
                {
                    pictureDescription = token.attribute("descr") orelse token.attribute("title") orelse token.attribute("name") orelse ""
                }
                else if inPicture and token.isElement("ext") and not pictureWidth
                {
                    readPictureExtent(ref token, ref pictureWidth, ref pictureHeight)
                }

                if token.empty and token.isElement("pic")
                {
                    inPicture   = false
                    result.omittedImages += 1
                    result.html += "<p>"
                    Package.appendHtmlEscaped(ref result.html, texts().ui_ImageOmitted)
                    result.html += "</p>"
                }

                if token.empty and token.isElement("t")
                {
                    inText = false
                }

                if token.empty and token.isElement("p")
                {
                    result.html += "<p>&nbsp;</p>"
                    inParagraph = false
                }

                if token.empty and token.isElement("r")
                {
                    runStyle.append(ref paragraph, ref run, pageWidth, readerStyle)
                    inRun = false
                }
            }
            else if token.kind == .End
            {
                if token.isElement("p")
                {
                    result.plainText += '\n'_u8
                    if inRun
                    {
                        runStyle.append(ref paragraph, ref run, pageWidth, readerStyle)
                    }

                    result.html += "<p"
                    if alignment.count
                    {
                        result.html += " style=\"text-align:"
                        result.html += alignment
                        result.html += "\""
                    }

                    result.html         += ">"
                    result.html         += paragraph.isEmpty() ? "&nbsp;" : paragraph
                    result.html         += "</p>"
                    previousAutoNum     = currentAutoNum
                    previousAutoNumType = currentAutoNum ? currentAutoNumType : ""
                    inParagraph         = false
                    inRun               = false
                }
                else if token.isElement("pPr")
                {
                    inParagraphProperties = false
                }
                else if token.isElement("r")
                {
                    runStyle.append(ref paragraph, ref run, pageWidth, readerStyle)
                    inRun = false
                }
                else if token.isElement("rPr")
                {
                    inRunProperties = false
                }
                else if token.isElement("solidFill")
                {
                    inRunFill = false
                }
                else if token.isElement("buClr")
                {
                    inBulletColor = false
                }
                else if token.isElement("srgbClr") or token.isElement("schemeClr")
                {
                    inRunColor = false
                }
                else if token.isElement("t")
                {
                    inText = false
                }
                else if token.isElement("pic")
                {
                    inPicture   = false
                    result.html += "<p>"
                    let image = images.html(pictureId, pictureWidth, pictureHeight, pictureDescription)
                    if image.isEmpty()
                    {
                        result.omittedImages += 1
                        Package.appendHtmlEscaped(ref result.html, texts().ui_ImageOmitted)
                        if not pictureDescription.isEmpty()
                        {
                            result.html += ": "
                            Package.appendHtmlEscaped(ref result.html, pictureDescription)
                        }
                    }
                    else
                    {
                        result.html += image
                    }

                    result.html += "</p>"
                }
            }
            else if inText
            {
                result.plainText += token.text
                if inRun
                {
                    Package.appendHtmlEscaped(ref run, token.text)
                }
                else
                {
                    Package.appendHtmlEscaped(ref paragraph, token.text)
                }
            }

            if result.html.count + paragraph.count + run.count > 32 * 1024 * 1024
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }
}
