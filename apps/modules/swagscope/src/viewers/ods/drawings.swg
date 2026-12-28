#global internal
#global namespace Viewers.Ods

using Core, Pixel

private const DrawingLimit      = 1024_u32
private const DrawingChartLimit = 64_u32

// Where Calc anchors a drawing: in a cell, or on the sheet with a position that counts from its corner.
struct DrawingPlace
{
    cell:    Xlsx.Address
    onSheet: bool
}

func isDrawing(token: *const Package.Token)->bool
{
    return token.isElement("frame") or
           token.isElement("g") or
           token.isElement("custom-shape") or
           token.isElement("rect") or
           token.isElement("circle") or
           token.isElement("ellipse") or
           token.isElement("line") or
           token.isElement("connector") or
           token.isElement("polygon") or
           token.isElement("polyline") or
           token.isElement("path") or
           token.isElement("regular-polygon") or
           token.isElement("caption") or
           token.isElement("measure") or
           token.isElement("control")
}

// Advances past the element `first` opened and returns its content.
func drawingSource(scan: *Package.Scanner, first: *const Package.Token)->string
    where result from scan
{
    if first.empty
    {
        return ""
    }

    let start = scan.offset
    var depth = 1_u32
    var token: Package.Token
    for
    {
        let at = scan.offset
        if not scan.next(ref token)
        {
            return ""
        }

        if token.kind == .Start and not token.empty
        {
            depth += 1
        }
        else if token.kind == .End
        {
            depth -= 1
            if not depth
            {
                return scan.source[start until at]
            }
        }
    }
}

// Reads the pictures, charts, text boxes and shapes of a spreadsheet into the drawings of the shared
// sheet. The graphic styles are read when a first drawing needs them.
struct DrawingReader
{
    common:      string     // The style part of the package.
    content:     string     // The content part, whose automatic styles the first drawing needs.
    styles:      Odp.Styles
    stylesRead:  bool
    count:       u32
    charts:      u32
    imageBudget: u64 = 64 * 1024 * 1024
    limited:     bool     // A drawing was left out or simplified since the caller last cleared it.
}

private struct DrawingBox
{
    bounds:     Math.Rectangle
    rotation:   f32
    last:       Xlsx.Address
    lastOffset: Math.Vector2
    spanning:   bool     // The box ends at a cell and follows its size.
    valid:      bool
}

private func drawingBox(first: *const Package.Token, place: DrawingPlace)->DrawingBox
{
    var result: #returntype
    let x      = chartLength(first.attribute("x") orelse "0")
    let y      = chartLength(first.attribute("y") orelse "0")
    let width  = chartLength(first.attribute("width") orelse "")
    let height = chartLength(first.attribute("height") orelse "")
    if not x.valid or not y.valid
    {
        return result
    }

    result.bounds = {x.pixels, y.pixels, width.pixels, height.pixels}
    result.valid  = width.valid and height.valid and width.pixels > 0 and height.pixels > 0
    if let transform = first.attribute("transform")
    {
        // The slide reader places the same Draw transforms.
        var turned: Pptx.SlideShape
        turned.bounds = result.bounds
        if not Odp.placeTransform(transform, ref turned)
        {
            result.valid = false
        }

        result.bounds   = turned.bounds
        result.rotation = turned.rotation
        return result
    }

    if place.onSheet
    {
        return result
    }

    // An end cell replaces the saved extent: Calc resizes the frame with its cells.
    let endCell   = first.attribute("end-cell-address") orelse ""
    let endX      = chartLength(first.attribute("end-x") orelse "0")
    let endY      = chartLength(first.attribute("end-y") orelse "0")
    let separator = Utf8.lastIndexOf(endCell, '.'_rune)
    if separator != Swag.U64.Max and endX.valid and endY.valid
    {
        result.last       = catch Xlsx.referenceAddress(endCell[separator + 1 to]) { return result }
        result.lastOffset = {endX.pixels, endY.pixels}
        result.spanning   = result.last.row >= place.cell.row and result.last.column >= place.cell.column
        result.valid      = result.valid or result.spanning
    }

    return result
}

private func translucent(rgb: string, alpha: f32)->u32
{
    let color = Xlsx.shapeHexColor(rgb)
    if not color
    {
        return 0
    }

    return (color & 0xFFFFFF) | (cast(u32, Math.round(255 * Math.clamp(alpha, 0, 1))) << 24)
}

private impl DrawingReader
{
    mtd readStyles()
    {
        if .stylesRead
        {
            return
        }

        .stylesRead = true

        // The drawing styles of a sheet come before its body, which can be very large.
        let body = Utf8.indexOf(.content, "<office:body")
        catch .styles.read(.common) { .limited = true }
        catch .styles.read(body == Swag.U64.Max ? .content : .content[until body]) { .limited = true }

        .styles.typography.finish()
    }

    mtd const runStyle(shape: *Xlsx.WorksheetShape, run: *const Docx.RunFormat)->RichStyle
    {
        var result: #returntype = {bold: run.bold == .On, italic: run.italic == .On}
        if run.underline == .On
        {
            result.underline = run.underlineStyle == "double" ? .DoubleUnderline : .Underline
        }

        let color = Xlsx.shapeHexColor(run.color)
        if color
        {
            result.paletteIndex = shape.textPalette(color)
        }

        return result
    }

    // Reads the paragraphs of a shape with the character styles of their spans.
    mtd readText(shape: *Xlsx.WorksheetShape, body: string, base: Docx.RunFormat)
    {
        var scan      = Package.Scanner.create(body)
        var token: Package.Token
        var runs:  Array!{Docx.RunFormat}
        var skip      = 0_u32
        var depth     = 0_u32
        var paragraph = 0_u32
        while scan.next(ref token)
        {
            if token.kind == .Text
            {
                if paragraph and not skip and shape.text.text.count < 64 * 1024
                {
                    shape.text.append(token.text, .runStyle(shape, ref runs[runs.count - 1]))
                    shape.textRuns += 1
                }

                continue
            }

            if token.kind == .Start
            {
                depth += 1
                if skip
                {
                    // The title, description and event listeners of the shape are not its text.
                }
                else if not paragraph and (token.isElement("title") or token.isElement("desc"))
                {
                    skip = depth
                }
                else if not paragraph and (token.isElement("p") or token.isElement("h"))
                {
                    if shape.textRuns or not shape.text.isEmpty()
                    {
                        shape.text.append("\n")
                    }

                    var run  = base
                    let look = .styles.typography.lookup(token.attribute("style-name") orelse "", .Paragraph)
                    if token.attribute("style-name")
                    {
                        look.applyRun(ref run)
                        if shape.text.isEmpty()
                        {
                            applyAlignment(shape, look.paragraph.alignment)
                        }
                    }

                    if shape.text.isEmpty()
                    {
                        applyRun(shape, ref run)
                    }

                    paragraph = depth
                    runs.clear()
                    runs.add(run)
                }
                else if paragraph and token.isElement("span")
                {
                    var run = runs[runs.count - 1]
                    .styles.typography.lookup(token.attribute("style-name") orelse "", .Text).applyRun(ref run)
                    if shape.text.isEmpty()
                    {
                        applyRun(shape, ref run)
                    }

                    if not token.empty and runs.count < 64
                    {
                        runs.add(run)
                    }
                }
                else if paragraph and token.isElement("line-break")
                {
                    shape.text.append("\n")
                }
                else if paragraph and token.isElement("tab")
                {
                    shape.text.append("\t")
                }
                else if paragraph and token.isElement("s")
                {
                    let spaces = Math.min(256, catch StrConv.toU32(token.attribute("c") orelse "1") orelse 1)
                    for _ in spaces
                    {
                        shape.text.append(" ")
                    }
                }
            }

            if token.kind == .End or token.empty
            {
                if skip == depth
                {
                    skip = 0
                }

                if paragraph == depth
                {
                    paragraph = 0
                }
                else if paragraph and token.kind == .End and token.isElement("span") and runs.count > 1
                {
                    runs.removeBack()
                }

                depth -= 1
            }
        }
    }

    mtd readShape(first: *const Package.Token, body: string, box: *DrawingBox)->Xlsx.WorksheetShape
    {
        var result: #returntype
        let name  = first.attribute("style-name") orelse ""
        let paint = .styles.paint(name, "graphic")
        result.fill      = paint.fillEnabled == .Off ? 0 : translucent(paint.fill, paint.fillAlpha)
        result.line      = paint.lineEnabled == .Off ? 0 : translucent(paint.line, paint.lineAlpha)
        result.lineWidth = Math.clamp(paint.lineWidth, 1, 48)
        result.rotation  = box.rotation
        result.inset     = {paint.inset[0], paint.inset[1], paint.inset[2], paint.inset[3]}
        result.insetMask = 15
        result.vertical  = paint.centered == .On ? .Center : paint.bottomed == .On ? .Bottom : .Top
        .limited         = .limited or
                           paint.fillGradient or
                           paint.fillHatch or
                           paint.fillBitmap or
                           paint.lineDashed == .On
        if first.isElement("line") or first.isElement("connector")
        {
            .readSegment(ref result, first, ref paint, box)
            return result
        }

        if first.isElement("circle") or first.isElement("ellipse")
        {
            result.ellipse = true
            .limited       = .limited or (first.attribute("kind") orelse "full") != "full"
        }
        else if first.isElement("polygon")
        {
            result.corners = Xlsx.shapeCorners(Odp.polygonClipPath(first.attribute("draw:points") orelse "", first.attribute("svg:viewBox") orelse ""))
            .unfilledOutline(ref result, result.corners.isEmpty())
        }
        else if first.isElement("custom-shape")
        {
            .readGeometry(ref result, body)
        }
        else if not first.isElement("frame") and
                not first.isElement("rect") and
                not first.isElement("caption")
        {
            .unfilledOutline(ref result, true)
        }

        // Text that does not wrap is centered on the shape and may leave it.
        result.wrap       = first.isElement("frame") or paint.wrap == .On
        result.horizontal = result.wrap ? .Left : .Center
        var base: Docx.RunFormat
        base.size  = 24
        base.color = "000000"
        let graphic = .styles.typography.lookup(name, .Graphic)
        graphic.applyRun(ref base)
        applyAlignment(ref result, graphic.paragraph.alignment)
        if graphic.paragraph.alignment.isEmpty()
        {
            applyAlignment(ref result, paint.textAlign)
        }

        let authored = .styles.typography.lookup(first.attribute("text-style-name") orelse "", .Paragraph)
        if first.attribute("text-style-name")
        {
            authored.applyRun(ref base)
            applyAlignment(ref result, authored.paragraph.alignment)
        }

        .readText(ref result, body, base)
        result.present = result.fill != 0 or result.line != 0 or not result.text.isEmpty()
        return result
    }

    // An outline this reader cannot draw keeps the text it frames.
    mtd unfilledOutline(shape: *Xlsx.WorksheetShape, unknown: bool)
    {
        if unknown
        {
            shape.fill = 0
            shape.line = 0
            .limited   = true
        }
    }

    mtd readGeometry(shape: *Xlsx.WorksheetShape, body: string)
    {
        var scan = Package.Scanner.create(body)
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind != .Start or not token.isElement("enhanced-geometry")
            {
                continue
            }

            var kind    = token.attribute("type") orelse ""
            var flipped = token.attribute("mirror-vertical") == "true"
            let ooxml   = Utf8.startsWith(kind, "ooxml-")
            if ooxml
            {
                kind = kind[6 to]
            }
            else if kind == "trapezoid"
            {
                flipped = not flipped     // Calc's own trapezoid is wide at the top.
            }

            shape.textArea = Xlsx.shapePresetTextArea(kind)
            switch kind
            {
            case "rectangular-callout", "wedgeRectCallout",
                 "round-rectangular-callout", "wedgeRoundRectCallout":

                // The body of a callout is drawn without its pointer.
                shape.round = kind == "round-rectangular-callout" or kind == "wedgeRoundRectCallout"
                .limited    = true
                return

            case "rect", "rectangle", "flowchart-process", "flowChartProcess", "mso-spt202":
                return

            case "round-rectangle", "roundRect",
                 "flowchart-alternate-process", "flowChartAlternateProcess":
                shape.round = true
                return

            case "ellipse", "flowchart-connector", "flowChartConnector":
                shape.ellipse = true
                return
            }

            shape.corners = Xlsx.shapePresetCorners(kind)
            for ref corner in shape.corners
            {
                if flipped
                {
                    corner.y = 1 - corner.y
                }

                if token.attribute("mirror-horizontal") == "true"
                {
                    corner.x = 1 - corner.x
                }
            }

            break
        }

        .unfilledOutline(shape, shape.corners.isEmpty())
    }

    mtd readSegment(shape: *Xlsx.WorksheetShape, first: *const Package.Token, paint: *const Odp.Paint, box: *DrawingBox)
    {
        var points: [2] Math.Vector2
        for names, index in [["x1", "y1"], ["x2", "y2"]]
        {
            let x = chartLength(first.attribute(names[0]) orelse "")
            let y = chartLength(first.attribute(names[1]) orelse "")
            if not x.valid or not y.valid
            {
                box.valid = false
                return
            }

            points[index] = {x.pixels, y.pixels}
        }

        let left   = Math.min(points[0].x, points[1].x)
        let top    = Math.min(points[0].y, points[1].y)
        let width  = Math.abs(points[1].x - points[0].x)
        let height = Math.abs(points[1].y - points[0].y)
        box.bounds    = {left, top, width, height}
        box.spanning  = false
        box.valid     = width > 0 or height > 0
        shape.segment = true
        shape.fill    = 0
        for point, index in points
        {
            shape.ends[index] = {width > 0 ? (point.x - left) / width : 0, height > 0 ? (point.y - top) / height : 0}
        }

        for marker, index in [paint.markerStart.toString(), paint.markerEnd.toString()] where marker.count
        {
            shape.arrows[index] = Math.clamp(paint.markerWidth[index] > 0 ? paint.markerWidth[index] : 4 + 3 * shape.lineWidth, 2, 64)
        }

        // An elbow or curved connector is drawn straight between its ends.
        .limited      = .limited or (first.isElement("connector") and first.attribute("type") != "line")
        shape.present = shape.line != 0
    }

    mtd readPicture(first: *const Package.Token, body: string, box: *DrawingBox, parts: *const Package.PartReader)->Xlsx.WorksheetPicture
    {
        var result: #returntype
        if first.isElement("frame")
        {
            var scan  = Package.Scanner.create(body)
            var token: Package.Token
            var depth = 0_u32
            while scan.next(ref token)
            {
                if token.kind == .End
                {
                    depth -= 1
                    continue
                }

                if token.kind != .Start
                {
                    continue
                }

                if not depth and token.isElement("object")
                {
                    if .charts < DrawingChartLimit
                    {
                        .charts      += 1
                        result.chart = readChartObject(parts, token.attribute("href") orelse "")
                    }

                    .limited = true
                    return result
                }

                if not depth and token.isElement("image")
                {
                    result.image = .readImage(parts, token.attribute("href") orelse "")
                    if result.image.isValid()
                    {
                        return result
                    }

                    .limited = true
                }

                if not depth and token.isElement("text-box") and not token.empty
                {
                    result.shape = .readShape(first, drawingSource(ref scan, ref token), box)
                    return result
                }

                if not token.empty
                {
                    depth += 1
                }
            }

            return result
        }

        if first.isElement("control") or first.isElement("measure")
        {
            .limited = true
            return result
        }

        result.shape = .readShape(first, body, box)
        return result
    }

    // Image addresses may be escaped, but every decoded component still stays inside the ZIP.
    mtd readImage(parts: *const Package.PartReader, target: string)->Image
    {
        let bytes = catch Net.Url.decodeComponent(target) { return {} }
        let path  = cast(string, bytes.toSlice())
        if Utf8.contains(path, ":")
        {
            return {}
        }

        let resolved = Package.resolvePath("", path)
        if resolved.isEmpty()
        {
            return {}
        }

        return Xlsx.decodeWorksheetImage(parts, resolved, ref .imageBudget)
    }
}

private func applyAlignment(shape: *Xlsx.WorksheetShape, alignment: string)
{
    switch alignment
    {
    case "center":        shape.horizontal = .Center
    case "right", "end":  shape.horizontal = .Right
    case "left", "start": shape.horizontal = .Left
    }
}

// The first characters give the shape its font, and its other runs keep their weight and color.
private func applyRun(shape: *Xlsx.WorksheetShape, run: *const Docx.RunFormat)
{
    if run.size
    {
        shape.size = cast(f32, run.size) / 2
    }

    shape.fontName = run.family
    let color = Xlsx.shapeHexColor(run.color)
    if color
    {
        shape.color = color
    }
}

impl DrawingReader
{
    // Adds the drawing `first` opens, or every member of its group.
    mtd read(first: *const Package.Token, body: string, place: DrawingPlace, parts: *const Package.PartReader, pictures: *Array!{Xlsx.WorksheetPicture}, depth = 0_u32)
        where ends pictures
    {
        if .count >= DrawingLimit or depth > 8
        {
            .limited = true
            return
        }

        .count += 1
        if first.isElement("g")
        {
            var scan = Package.Scanner.create(body)
            var token: Package.Token
            while scan.next(ref token)
            {
                if token.kind == .Start
                {
                    let member = drawingSource(ref scan, ref token)
                    if isDrawing(ref token)
                    {
                        .read(ref token, member, place, parts, pictures, depth + 1)
                    }
                }
            }

            return
        }

        .readStyles()
        var box     = drawingBox(first, place)
        var picture = .readPicture(first, body, ref box, parts)
        if not box.valid or not picture.present()
        {
            .limited = true
            return
        }

        let position = Math.Vector2{box.bounds.x, box.bounds.y}
        let size     = Math.Vector2{box.bounds.width, box.bounds.height}
        if place.onSheet
        {
            picture.placeOnSheet(position, size)
        }
        else if box.spanning
        {
            picture.placeAcross(place.cell, position, box.last, box.lastOffset)
        }
        else
        {
            picture.placeInCell(place.cell, position, size)
        }

        pictures.add(#move picture)
    }
}
