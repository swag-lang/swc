#global internal
#global namespace Viewers.Odp

using Core

private struct DrawPathReader
{
    source: string = ""
    offset: u64
}

private impl DrawPathReader
{
    mtd skipSeparators()
    {
        while .offset < .source.count and (Latin1.isSpace(.source[.offset]) or .source[.offset] == ',')
        {
            .offset += 1
        }
    }

    mtd number()->f64 fail
    {
        .skipSeparators()
        let parsed = try StrConv.parseF64Invariant(.source[.offset to])
        if not parsed.eat or
           parsed.ovf or
           not Math.isFinite(parsed.value) or
           Math.abs(parsed.value) > 1_000_000_000
        {
            fail Errors.InvalidFormatError{}
        }

        .offset += parsed.eat
        return parsed.value
    }
}

// Converts only absolute linear contours; the rendered SVG never contains authored markup.
private func linearPathData(commands, viewBox: string, width, height, padding: f64)->String fail
{
    if commands.count > 32 * 1024 or viewBox.count > 256
    {
        fail Errors.InvalidFormatError{}
    }

    var box = DrawPathReader{source: viewBox}
    let x   = try box.number()
    let y   = try box.number()
    let w   = try box.number()
    let h   = try box.number()
    box.skipSeparators()
    if w <= 0 or h <= 0 or box.offset != viewBox.count
    {
        fail Errors.InvalidFormatError{}
    }

    var result:        #returntype
    var path = DrawPathReader{source: commands}
    var start, points: u64
    path.skipSeparators()
    while path.offset < commands.count
    {
        var command = commands[path.offset]
        switch command
        {
        case 'M':
            if points - start == 1
            {
                fail Errors.InvalidFormatError{}
            }

            start       = points
            path.offset += 1

        case 'L':
            if points == start
            {
                fail Errors.InvalidFormatError{}
            }

            path.offset += 1

        case 'Z', 'z':
            if points - start < 3
            {
                fail Errors.InvalidFormatError{}
            }

            start       = points
            result      += "Z "
            path.offset += 1
            path.skipSeparators()
            continue

        default:
            if points == start or (not Latin1.isDigit(command) and command != '+' and command != '-' and command != '.')
            {
                fail Errors.InvalidFormatError{}
            }

            command = 'L'
        }

        let px = ((try path.number()) - x) / w
        let py = ((try path.number()) - y) / h
        points += 1

        // Bound both the work and the transformed coordinates. Rounding in Draw output can place
        // a point just beyond the integer view box, so an exact inside test would drop valid paths.
        if points > 4096 or
           not Math.isFinite(px) or
           not Math.isFinite(py) or
           Math.abs(px) > 16 or
           Math.abs(py) > 16
        {
            fail Errors.InvalidFormatError{}
        }

        result += command
        result += Format.toString(" %{f4} %{f4} ", px * width + padding, py * height + padding)
        path.skipSeparators()
    }

    if points < 2 or points - start == 1
    {
        fail Errors.InvalidFormatError{}
    }

    return result
}

// Receives already normalized six-digit colors from the ODF paint reader. The description is
// HTML-escaped as alt text. No document image, URL, tag, or SVG attribute is imported.
func drawPathImage(commands, viewBox: string, bounds: Math.Rectangle, fill, line, rule: string, lineWidth: f32, description: string)->{html: String, padding: f32}
{
    var result: #returntype
    if rule.count and rule != "nonzero" and rule != "evenodd"
    {
        return result
    }

    // Four half-widths leave room for a miter at an authored bounding edge.
    let padding = line.count ? 2 * lineWidth : 0.0_f32
    let data    = catch linearPathData(commands, viewBox, bounds.width, bounds.height, padding) { return result; }
    let width   = bounds.width + 2 * padding
    let height  = bounds.height + 2 * padding
    let strokes = line.count ? Format.toString("#%", line) : String.from("none")
    let fills   = fill.count ? Format.toString("#%", fill) : String.from("none")
    let svg     = Format.toString("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %{f4} %{f4}\"><path d=\"%\" fill=\"%\" fill-rule=\"%\" stroke=\"%\" stroke-width=\"%{f4}\"/></svg>",
                                  width,
                                  height,
                                  data,
                                  fills,
                                  rule.count ? rule : "nonzero",
                                  strokes,
                                  lineWidth)
    result.html = "<img style=\"max-width:100%;height:auto\" alt=\""
    Package.appendHtmlEscaped(ref result.html, description)
    result.html    += "\" src=\"data:image/svg+xml;base64,"
    result.html    += Base64.encode(cast([..] const u8, svg.toString()))
    result.html    += "\">"
    result.padding = padding
    return result
}
