#global internal
#global namespace Viewers.Xlsx

using Core

struct DifferentialStyle
{
    fill:      u32
    fontColor: u32
    bold:      s8 = -1
    italic:    s8 = -1
    strike:    s8 = -1
    underline: s8 = -1
    edges:     [6] CellEdge     // Left, right, top, bottom, inside vertical and inside horizontal.
    format:    NumberFormat
    limited:   bool
}

func readDifferentialStyles(source: string, colors: *const CellColors)->Array!{DifferentialStyle}
{
    var result:  #returntype
    var scan            = Package.Scanner.create(source)
    var token:   Package.Token
    var style:   DifferentialStyle
    var inStyles        = false
    var section: string = ""
    var side            = -1_s32
    while scan.next(ref token) and result.count < 4096
    {
        if token.kind == .Start and token.isElement("dxfs")
        {
            inStyles = not token.empty
        }
        else if inStyles and token.kind == .End and token.isElement("dxfs")
        {
            break
        }
        else if inStyles and token.kind == .Start
        {
            if token.isElement("dxf")
            {
                style   = {}
                section = ""
                side    = -1
                if token.empty
                {
                    result.add(style)
                }
            }
            else if token.isElement("fill") or token.isElement("font") or token.isElement("border")
            {
                if not token.empty
                {
                    section = token.isElement("fill") ? "fill" : token.isElement("font") ? "font" : "border"
                }
            }
            else if token.isElement("numFmt")
            {
                style.format.code = token.attribute("formatCode") orelse ""
            }
            else if section == "fill"
            {
                if token.isElement("bgColor") or (token.isElement("fgColor") and not style.fill)
                {
                    let color = colors.color(ref token, 0)
                    style.fill    = color.argb
                    style.limited = style.limited or not color.valid
                }
                else if token.isElement("gradientFill")
                {
                    style.limited = true
                }
            }
            else if section == "font"
            {
                let enabled: s8 = token.attribute("val") == "0" or token.attribute("val") == "false" ? 0 : 1
                if token.isElement("b")
                {
                    style.bold = enabled
                }
                else if token.isElement("i")
                {
                    style.italic = enabled
                }
                else if token.isElement("strike")
                {
                    style.strike = enabled
                }
                else if token.isElement("u")
                {
                    let kind = token.attribute("val") orelse "single"
                    style.underline = kind == "none" or kind == "0" ? 0 : kind == "double" ? 2 : 1
                    style.limited   = style.limited or (kind != "single" and kind != "double" and kind != "none" and kind != "0")
                }
                else if token.isElement("color")
                {
                    let color = colors.color(ref token, 0)
                    style.fontColor = color.argb
                    style.limited   = style.limited or not color.valid
                }
                else
                {
                    style.limited = true
                }
            }
            else if section == "border"
            {
                if token.isElement("color") and side >= 0
                {
                    let color = colors.color(ref token)
                    style.edges[cast(u32, side)].color = color.argb
                    style.limited = style.limited or not color.valid
                }
                else
                {
                    side = token.isElement("left") ? 0 : token.isElement("right") ? 1 :
                           token.isElement("top") ? 2 : token.isElement("bottom") ? 3 :
                           token.isElement("vertical") ? 4 : token.isElement("horizontal") ? 5 : -1
                    let kind = token.attribute("style") orelse "none"
                    if side >= 0
                    {
                        if not style.edges[cast(u32, side)].readStyle(kind)
                        {
                            style.limited = true
                        }
                    }
                    else if kind != "none"
                    {
                        style.limited = true
                    }

                    if token.empty
                    {
                        side = -1
                    }
                }
            }
        }
        else if inStyles and token.kind == .End
        {
            if token.isElement("dxf")
            {
                result.add(#move style)
            }
            else if token.isElement("fill") or token.isElement("font") or token.isElement("border")
            {
                section = ""
                side    = -1
            }
            else if section == "border" and not token.isElement("color")
            {
                side = -1
            }
        }
    }

    return result
}

impl DifferentialStyle
{
    mtd const applyFont(font: *CellFont)
    {
        let oldStyle = font.familyStyle()
        if .bold >= 0
        {
            font.bold = .bold != 0
        }

        if .italic >= 0
        {
            font.italic = .italic != 0
        }

        if .strike >= 0
        {
            font.strike = .strike != 0
        }

        if .underline >= 0
        {
            font.underline       = .underline != 0
            font.doubleUnderline = .underline == 2
        }

        if .fontColor
        {
            font.color = .fontColor
        }

        if font.familyStyle() != oldStyle
        {
            if let face = font.face
            {
                font.resolveFamily(face.familyName())
            }
        }
    }

    mtd const applyEdges(look: *CellLook)
    {
        for edge, index in .edges where index < look.edges.count and edge.width > 0
        {
            look.edges[index] = edge
        }
    }
}
