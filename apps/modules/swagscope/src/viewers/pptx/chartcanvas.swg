#global internal
#global namespace Viewers.Pptx

using Core, Pixel

private const ChartPngLimit = 2 * 1024 * 1024_u64

// Collects one chart frame: its marks as an SVG document that becomes a bitmap and its text as
// absolutely positioned boxes, because HtmlView cannot place or rasterize SVG text.
// Every coordinate is in pixels at the frame's authored size.
struct ChartCanvas
{
    width:     f64
    height:    f64
    pageWidth: f64
    marks:     String
    labels:    String
}

impl ChartCanvas
{
    func create(width, height, pageWidth: f64)->ChartCanvas
    {
        return ChartCanvas{width: width, height: height, pageWidth: Math.max(pageWidth, 1)}
    }

    // Lowercase six-digit hexadecimal of a color's RGB channels.
    func hex(color: u32)->String
    {
        return Format.toString("%{X02}%{X02}%{X02}", (color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF)
    }

    private mtd paint(attribute: string, color: u32)->String
    {
        var result: String = " "
        result += attribute
        result += "=\"#"
        result += ChartCanvas.hex(color)
        result += "\""
        let alpha = color >> 24
        if alpha != 0xFF
        {
            result += " "
            result += attribute
            result += Format.toString("-opacity=\"%{f2}\"", cast(f64, alpha) / 255)
        }

        return result
    }

    mtd fillRect(x, y, width, height: f64, color: u32)
    {
        if width <= 0 or height <= 0 or not color
        {
            return
        }

        .marks += Format.toString("<rect x=\"%{f2}\" y=\"%{f2}\" width=\"%{f2}\" height=\"%{f2}\"%/>", x, y, width, height, .paint("fill", color))
    }

    mtd strokeLine(x1, y1, x2, y2: f64, color: u32, lineWidth: f64, dashes: string = "")
    {
        .marks += Format.toString("<path d=\"M %{f2} %{f2} L %{f2} %{f2}\" fill=\"none\"%", x1, y1, x2, y2, .paint("stroke", color))
        .marks += Format.toString(" stroke-width=\"%{f2}\"%/>", lineWidth, dashes.count == 0 ? "" : Format.toString(" stroke-dasharray=\"%\"", dashes))
    }

    // Adds a path, filled with `fill` when it is not zero and stroked with `stroke` when it is not zero.
    mtd path(data: string, fill, stroke: u32, strokeWidth: f64, round = false)
    {
        .marks += Format.toString("<path d=\"%\"", data)
        .marks += fill ? .paint("fill", fill) : " fill=\"none\""
        if stroke
        {
            .marks += .paint("stroke", stroke)
            .marks += Format.toString(" stroke-width=\"%{f2}\"", strokeWidth)
            if round
            {
                .marks += " stroke-linecap=\"round\" stroke-linejoin=\"round\""
            }
        }

        .marks += "/>"
    }

    // Draws one point marker centered on (x, y); `kind` is a DrawingML marker symbol name.
    mtd marker(kind: string, x, y, size: f64, fill: u32)
    {
        let half = size / 2
        switch kind
        {
        case "square":   .fillRect(x - half, y - half, size, size, fill)
        case "diamond":  .path(Format.toString("M %{f2} %{f2} L %{f2} %{f2} L %{f2} %{f2} L %{f2} %{f2} Z", x, y - half * 1.3, x + half * 1.3, y, x, y + half * 1.3, x - half * 1.3, y), fill, 0, 0)
        case "triangle": .path(Format.toString("M %{f2} %{f2} L %{f2} %{f2} L %{f2} %{f2} Z", x, y - half, x + half, y + half, x - half, y + half), fill, 0, 0)
        case "x":        .path(Format.toString("M %{f2} %{f2} L %{f2} %{f2} M %{f2} %{f2} L %{f2} %{f2}", x - half, y - half, x + half, y + half, x + half, y - half, x - half, y + half), 0, fill, 1.5)
        case "plus":     .path(Format.toString("M %{f2} %{f2} L %{f2} %{f2} M %{f2} %{f2} L %{f2} %{f2}", x - half, y, x + half, y, x, y - half, x, y + half), 0, fill, 1.5)
        case "dash":     .fillRect(x - half, y - size / 6, size, size / 3, fill)
        default:         .marks += Format.toString("<circle cx=\"%{f2}\" cy=\"%{f2}\" r=\"%{f2}\"%/>", x, y, half, .paint("fill", fill))
        }
    }

    // The width of a text run in pixels, estimated from typical sans-serif advances.
    func textWidth(content: string, size: f64)->f64
    {
        var total = 0.0_f64
        for byte in content
        {
            if byte >= 0x80 and byte < 0xC0
            {
                continue
            }

            var advance = 0.5_f64
            if byte >= '0'_u8 and byte <= '9'_u8
            {
                advance = 0.507
            }
            else if byte == ' '_u8
            {
                advance = 0.23
            }
            else if byte == '.'_u8 or
                    byte == ','_u8 or
                    byte == ':'_u8 or
                    byte == ';'_u8 or
                    byte == '\''_u8 or
                    byte == '!'_u8 or
                    byte == '|'_u8
            {
                advance = 0.25
            }
            else if byte == 'i'_u8 or byte == 'l'_u8 or byte == 'j'_u8
            {
                advance = 0.24
            }
            else if byte == 'm'_u8 or byte == 'w'_u8 or byte == 'M'_u8 or byte == 'W'_u8
            {
                advance = 0.78
            }
            else if byte == 'f'_u8 or byte == 't'_u8 or byte == 'r'_u8
            {
                advance = 0.33
            }
            else if byte >= 'A'_u8 and byte <= 'Z'_u8
            {
                advance = 0.6
            }

            total += advance
        }

        return total * size
    }

    // Adds a text box. `align` is 'l', 'c' or 'r'. A single line is vertically centered in the box;
    // with `lines` above one the box wraps at its own width and its text starts at the top.
    mtd text(left, top, boxWidth, boxHeight: f64, content: string, size: f64, color: u32, align: u8 = 'c'_u8, bold = false, lines = 1)
    {
        if content.count == 0
        {
            return
        }

        // The box grows around its anchor so that an estimate that is too narrow never clips the text.
        let needed   = ChartCanvas.textWidth(content, size) * 1.2 + 4
        var boxLeft  = left
        var boxRight = left + boxWidth
        if lines == 1 and needed > boxWidth
        {
            if align == 'c'_u8
            {
                boxLeft  -= (needed - boxWidth) * 0.5
                boxRight += (needed - boxWidth) * 0.5
            }
            else if align == 'r'_u8
            {
                boxLeft -= needed - boxWidth
            }
            else
            {
                boxRight += needed - boxWidth
            }
        }

        let unit         = 100 / .pageWidth
        let lineHeight   = lines > 1 ? size * 1.2 : boxHeight
        var flow: String = lines > 1 ? "normal" : "nowrap"
        if bold
        {
            flow += ";font-weight:700"
        }

        .labels += Format.toString("<div style=\"position:absolute;left:%{f4}vw;top:%{f4}vw;width:%{f4}vw;height:%{f4}vw;line-height:%{f4}vw;font-size:%{f4}vw;color:#%;text-align:%;white-space:%\">",
                                   boxLeft * unit,
                                   top * unit,
                                   (boxRight - boxLeft) * unit,
                                   (lines > 1 ? size * 1.2 * cast(f64, lines) : boxHeight) * unit,
                                   lineHeight * unit,
                                   size * unit,
                                   ChartCanvas.hex(color),
                                   align == 'l'_u8 ? "left" : align == 'r'_u8 ? "right" : "center",
                                   flow)
        Package.appendHtmlEscaped(ref .labels, content)
        .labels += "</div>"
    }

    // Rasterizes the marks and returns the PNG as base64.
    mtd const bitmap()->String fail
    {
        let scale          = .width * .height > 500_000 ? 1.5 : 2.0
        let pixelWidth     = cast(s32, Math.max(Math.round(.width * scale), 1))
        let pixelHeight    = cast(s32, Math.max(Math.round(.height * scale), 1))
        var source: String = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%{f2}\" height=\"%{f2}\" viewBox=\"0 0 %{f2} %{f2}\">", .width, .height, .width, .height)
        source += .marks
        source += "</svg>"
        let drawing = try Svg.Drawing.parse(source)
        let image   = drawing.rasterize(pixelWidth, pixelHeight, 2)
        if not image.isValid()
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        var encoded = try Png.encode(image)
        encoded.makeLinear()
        let bytes = unwrap encoded.toSlice()
        if bytes.count > ChartPngLimit
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        return Base64.encode(bytes)
    }

    // The frame's positioned markup: the bitmap behind its text boxes.
    mtd const markup(encoded: string)->String
    {
        let unit = 100 / .pageWidth
        var result: String = Format.toString("<div style=\"position:absolute;left:0;top:0;width:%{f4}vw;height:%{f4}vw\"><img style=\"position:absolute;left:0;top:0;width:%{f4}vw;max-width:none;height:auto\" alt=\"\" src=\"data:image/png;base64,%\">",
                                             .width * unit,
                                             .height * unit,
                                             .width * unit,
                                             encoded)
        result += .labels
        result += "</div>"
        return result
    }
}
