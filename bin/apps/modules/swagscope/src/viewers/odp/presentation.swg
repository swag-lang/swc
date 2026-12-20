#global internal
#global namespace Viewers.Odp

using Core, Gui, Pixel

private struct DrawPoint
{
    x: f64
    y: f64
}

// Impress 24.2 ignores a `draw:transform` on `draw:g`, and Draw writes children with absolute
// coordinates and a transform of their own, so a group only decides whether its children can be placed.
private struct GroupTransform
{
    depth:     u64
    supported: bool
}

private func groupTranslation(transform: string)->{x: f32, y: f32, valid: bool}
{
    if not Utf8.startsWith(transform, "translate")
    {
        return {0, 0, false}
    }

    let arguments = Latin1.trim(transform[9 to])
    if not Utf8.startsWith(arguments, "(") or not Utf8.endsWith(arguments, ")")
    {
        return {0, 0, false}
    }

    let coordinates = Tokenize.split(Latin1.trim(arguments[1 until arguments.count - 1]), ' '_rune)
    if coordinates.count != 2
    {
        return {0, 0, false}
    }

    let x = Odf.canvasPoints(coordinates[0])
    let y = Odf.canvasPoints(coordinates[1])
    if not x.valid or not y.valid
    {
        return {0, 0, false}
    }

    return {cast(f32, x.value * 4 / 3), cast(f32, y.value * 4 / 3), true}
}

// Draw writes `rotate(angle) translate(x y)`: the shape turns counter-clockwise about the page origin
// and then moves by the translation, so a shape without `x` and `y` turns about its own top-left
// corner. The canvas turns clockwise about the box's center.
private func placeTransform(transform: string, shape: *Pptx.SlideShape)->bool
{
    if transform.count > 256
    {
        return false
    }

    var rest  = Latin1.trim(transform)
    var angle = 0.0_f64
    if Utf8.startsWith(rest, "rotate")
    {
        let arguments = Latin1.trim(rest[6 to])
        let close     = Utf8.indexOf(arguments, ')'_rune)
        if not Utf8.startsWith(arguments, "(") or close == Swag.U64.Max
        {
            return false
        }

        angle = catch StrConv.toF64(Latin1.trim(arguments[1 until close])) { return false; }
        if not Math.isFinite(angle) or Math.abs(angle) > 4 * Math.ConstF64.TwoPi
        {
            return false
        }

        rest = Latin1.trim(arguments[close + 1 to])
    }

    var move: {x: f32, y: f32, valid: bool} = {0, 0, true}
    if rest.count
    {
        move = groupTranslation(rest)
        if not move.valid
        {
            return false
        }
    }

    // Authored `x` and `y` place the box before the turn, so the turn also swings that offset.
    let halfWidth  = shape.bounds.width / 2
    let halfHeight = shape.bounds.height / 2
    let centerX    = shape.bounds.x + halfWidth
    let centerY    = shape.bounds.y + halfHeight
    let sine       = cast(f32, Math.sin(angle))
    let cosine     = cast(f32, Math.cos(angle))
    shape.bounds.x = move.x + centerX * cosine + centerY * sine - halfWidth
    shape.bounds.y = move.y - centerX * sine + centerY * cosine - halfHeight
    shape.rotation = cast(f32, -angle * 180 / Math.ConstF64.Pi)
    if Math.abs(shape.rotation) < 0.0001
    {
        shape.rotation = 0
    }

    return true
}

private func isQuarterTurn(rotation: f32)->bool => Math.abs(Math.abs(rotation) - 90) < 0.0001

private func polygonClipPath(pointsText, viewBoxText: string)->String
{
    if pointsText.count == 0 or pointsText.count > 8192
    {
        return {}
    }

    let points  = Tokenize.split(pointsText, ' '_rune)
    let viewBox = Tokenize.split(viewBoxText, ' '_rune)
    if points.count < 3 or points.count > 128 or viewBox.count != 4
    {
        return {}
    }

    let left   = catch StrConv.toF64(viewBox[0]) { return {}; }
    let top    = catch StrConv.toF64(viewBox[1]) { return {}; }
    let width  = catch StrConv.toF64(viewBox[2]) { return {}; }
    let height = catch StrConv.toF64(viewBox[3]) { return {}; }
    if not Math.isFinite(left) or
       not Math.isFinite(top) or
       not Math.isFinite(width) or
       not Math.isFinite(height) or
       not Math.isFinite(left + width) or
       not Math.isFinite(top + height) or
       width <= 0 or
       height <= 0
    {
        return {}
    }

    var result:       String
    var parsedPoints: Array!{DrawPoint}
    for pair, index in points
    {
        let coordinates = Tokenize.split(pair, ','_rune)
        if coordinates.count != 2
        {
            return {}
        }

        let x = catch StrConv.toF64(coordinates[0]) { return {}; }
        let y = catch StrConv.toF64(coordinates[1]) { return {}; }
        if not Math.isFinite(x) or
           not Math.isFinite(y) or
           x < left or
           x > left + width or
           y < top or
           y > top + height
        {
            return {}
        }

        var parsed: DrawPoint = {x, y}
        parsedPoints.add(parsed)

        if index > 0
        {
            result += ","
        }

        result += Format.toString("%{f2}%% %{f2}%%", (x - left) / width * 100, (y - top) / height * 100)
    }

    for first in parsedPoints.count
    {
        let nextFirst = (first + 1) % parsedPoints.count
        for second in first + 1 until parsedPoints.count
        {
            let nextSecond = (second + 1) % parsedPoints.count
            if second == nextFirst or first == 0 and nextSecond == 0
            {
                continue
            }

            let a   = parsedPoints[first]
            let b   = parsedPoints[nextFirst]
            let c   = parsedPoints[second]
            let d   = parsedPoints[nextSecond]
            let abC = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            let abD = (b.x - a.x) * (d.y - a.y) - (b.y - a.y) * (d.x - a.x)
            let cdA = (d.x - c.x) * (a.y - c.y) - (d.y - c.y) * (a.x - c.x)
            let cdB = (d.x - c.x) * (b.y - c.y) - (d.y - c.y) * (b.x - c.x)
            if (abC > 0 and abD < 0 or abC < 0 and abD > 0) and
               (cdA > 0 and cdB < 0 or cdA < 0 and cdB > 0)
            {
                return {}
            }
        }
    }

    return result
}

private struct Reader
{
    fileName:          string = ""
    archive:           maybe *const Archive.Zip
    late styles:       *const Styles
    width:             f32    = 960
    height:            f32    = 720
    encodedBytes:      u64
    rotatedTextPixels: u64
    textBytes:         u64
    textPreview:       bool
    slideNumber:       u64
    decimalNumbering:  bool   = true
    backdrop:          Package.ImageBackdrop
    backdropBounds:    Math.Rectangle
}

private impl Reader
{
    mtd renderQuarterTurnText(shape: *Pptx.SlideShape, plainText: string)->bool
    {
        let bounds = shape.bounds
        let pixels = cast(u64, Math.ceil(bounds.width * 2)) * cast(u64, Math.ceil(bounds.height * 2))
        if .textPreview or
           shape.picture or
           shape.fill.count or
           shape.line.count or
           not plainText.count or
           .rotatedTextPixels + pixels > 2_000_000
        {
            return false
        }

        .rotatedTextPixels += pixels
        let inset  = shape.inset
        let align  = shape.textAlign.isEmpty() ? "left" : shape.textAlign.toString()
        let font   = cast(f32, shape.fontSize) / 100 * 96 / 72
        var markup = Format.toString("<html><head><style>html,body{margin:0}p{margin:0;line-height:1.15}</style></head><body><div style=\"box-sizing:border-box;width:%{f4}px;height:%{f4}px;font-size:%{f4}px;color:#%;text-align:%;padding:%{f4}px %{f4}px %{f4}px %{f4}px;",
                                     bounds.width,
                                     bounds.height,
                                     font,
                                     shape.textColor,
                                     align,
                                     inset.y,
                                     inset.z,
                                     inset.w,
                                     inset.x)
        if shape.centered or shape.bottomed
        {
            markup += shape.centered ? "display:flex;flex-direction:column;justify-content:center;" : "display:flex;flex-direction:column;justify-content:flex-end;"
        }

        markup += "\">"
        markup += shape.html
        markup += "</div></body></html>"
        var image = catch HtmlView.renderFixedImage(markup, {.width, .height}, {0, 0, bounds.width, bounds.height}, 2, paper: Color{}) { return false; }
        if not image.isValid()
        {
            return false
        }

        image.rotate(shape.rotation > 0 ? .Clockwise90 : .Clockwise270)
        let bytes = catch Png.encodeToBytes(image) { return false; }
        if .encodedBytes + bytes.count > 8 * 1024 * 1024
        {
            return false
        }

        let html = Package.embeddedImageHtml(bytes.toSlice(), "image/png", 0, 0, plainText)
        if html.isEmpty()
        {
            return false
        }

        .encodedBytes         += bytes.count
        shape.readingTextHtml = #move shape.html
        shape.html            = html
        shape.bounds          = {bounds.x + (bounds.width - bounds.height) / 2,
                                 bounds.y + (bounds.height - bounds.width) / 2, bounds.height, bounds.width}
        shape.rotation = 0
        shape.picture  = true
        return true
    }

    // Resolve only automatic ink against the sampled image under the visible transparent frame.
    mtd const automaticTextColor(shape: *const Pptx.SlideShape, group: GroupTransform)->string
    {
        let preview = ref .backdrop.jpegPreview
        if not preview.isValid() or not shape.positioned or not group.supported or shape.fill.count
        {
            return "000000"
        }

        var area = shape.bounds
        area.intersect({0, 0, .width, .height})
        let bounds = .backdropBounds
        if area.isEmpty() or not bounds.contains(area)
        {
            return "000000"
        }

        var luminance = 0.0_f32
        for vertical in 4
        {
            let y   = area.y + area.height * (cast(f32, vertical) + 0.5) / 4
            let row = Math.clamp(cast(s32, (y - bounds.y) / bounds.height * cast(f32, preview.height)), 0, preview.height - 1)
            for horizontal in 4
            {
                let x      = area.x + area.width * (cast(f32, horizontal) + 0.5) / 4
                let column = Math.clamp(cast(s32, (x - bounds.x) / bounds.width * cast(f32, preview.width)), 0, preview.width - 1)
                luminance += preview.pixelColor(column, row).relativeLuminance()
            }
        }

        // This is where the WCAG contrast ratios for white and black meet.
        return luminance / 16 < 0.179 ? "FFFFFF" : "000000"
    }

    mtd shape(source: string, group: GroupTransform, masterPageNumber: bool)->Pptx.SlideShape fail
    {
        var result: Pptx.SlideShape
        var scan = Package.Scanner.create(source)
        var root:   Package.Token
        if not scan.next(ref root) or root.kind != .Start
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let isPath = root.isElement("path")
        result.hidden = (not masterPageNumber and root.attribute("placeholder") == "true") or root.attribute("visibility") == "hidden"
        result.placeholderKind = root.attribute("class") orelse ""
        let x           = Odf.canvasPoints(root.attribute("x") orelse "0pt")
        let y           = Odf.canvasPoints(root.attribute("y") orelse "0pt")
        let width       = Odf.canvasPoints(root.attribute("width") orelse "")
        let height      = Odf.canvasPoints(root.attribute("height") orelse "")
        let validBounds = x.valid and y.valid and width.valid and height.valid
        result.positioned = validBounds and width.value > 0 and height.value > 0
        result.bounds     = {cast(f32, x.value * 4 / 3), cast(f32, y.value * 4 / 3), cast(f32, width.value * 4 / 3), cast(f32, height.value * 4 / 3)}
        var lineEnds: [2] Math.Vector2
        if root.isElement("line") or root.isElement("connector")
        {
            let straightConnector = root.isElement("line") or root.attribute("type") == "line"
            let x1 = Odf.canvasPoints(root.attribute("x1") orelse "")
            let y1 = Odf.canvasPoints(root.attribute("y1") orelse "")
            let x2 = Odf.canvasPoints(root.attribute("x2") orelse "")
            let y2 = Odf.canvasPoints(root.attribute("y2") orelse "")
            if x1.valid and y1.valid and x2.valid and y2.valid
            {
                result.bounds = {cast(f32, Math.min(x1.value, x2.value) * 4 / 3),
                                 cast(f32, Math.min(y1.value, y2.value) * 4 / 3),
                                 cast(f32, Math.abs(x2.value - x1.value) * 4 / 3),
                                 cast(f32, Math.abs(y2.value - y1.value) * 4 / 3)}
                result.positioned       = straightConnector
                result.connectorReverse = (x2.value - x1.value) * (y2.value - y1.value) < 0
                lineEnds[0]             = {cast(f32, x1.value * 4 / 3), cast(f32, y1.value * 4 / 3)}
                lineEnds[1]             = {cast(f32, x2.value * 4 / 3), cast(f32, y2.value * 4 / 3)}
                result.unsupported      = result.unsupported or not straightConnector
            }
            else
            {
                result.unsupported = true
            }

            result.connector     = true
            result.connectorLine = straightConnector
        }

        if let transform = root.attribute("draw:transform") orelse root.attribute("transform")
        {
            if not result.positioned or
               root.isElement("line") or
               root.isElement("connector") or
               not placeTransform(transform, ref result)
            {
                result.positioned  = false
                result.unsupported = true
            }
        }

        var drawStyle         = root.attribute("draw:style-name") orelse ""
        var presentationStyle = root.attribute("presentation:style-name") orelse ""
        if not drawStyle.count and not presentationStyle.count
        {
            let local = root.attribute("style-name") orelse ""
            if root.attribute("class") != null
            {
                presentationStyle = local
            }
            else
            {
                drawStyle = local
            }
        }

        var paint = .styles.paint(drawStyle, "graphic")
        var base: Docx.RunFormat
        base.size  = 36
        base.color = "000000"
        let graphic = .styles.typography.lookup(drawStyle, .Graphic)
        graphic.applyRun(ref base)
        var alignment: String = graphic.paragraph.alignment
        if presentationStyle.count
        {
            let other = .styles.paint(presentationStyle, "presentation")
            paint.overlay(ref other)
            let properties = .styles.typography.lookup(presentationStyle, .Presentation)
            properties.applyRun(ref base)
            if properties.paragraph.alignment.count
            {
                alignment = properties.paragraph.alignment
            }
        }

        let textStyle = .styles.typography.lookup(root.attribute("text-style-name") orelse "", .Paragraph)
        textStyle.applyRun(ref base)
        if textStyle.paragraph.alignment.count
        {
            alignment = textStyle.paragraph.alignment
        }

        result.fontSize  = base.size * 50
        result.textColor = base.color
        result.fill      = paint.fillEnabled == .Off ? String{} : paint.fill
        result.line      = paint.lineEnabled == .Off ? String{} : paint.line
        result.lineWidth = paint.lineWidth
        result.fillAlpha = paint.fillAlpha
        result.lineAlpha = paint.lineAlpha
        if paint.fillEnabled == .On and (paint.fillGradient or paint.fillHatch)
        {
            // Only a solid fill carries its opacity.
            result.unsupported = result.unsupported or paint.fillAlpha < 1

            let solid = paint.hatchSolid ? paint.fill.toString() : ""
            result.fillGradient = paint.fillGradient ?
                                  .styles.gradientCss(paint.gradientName.toString()) :
                                  .styles.hatchCss(paint.hatchName.toString(), solid, .width)
            result.fillLayers = paint.fillGradient ?
                                .styles.gradientLayers(paint.gradientName.toString(), result.bounds.width, result.bounds.height) :
                                .styles.hatchLayers(paint.hatchName.toString(), solid, result.bounds.width, result.bounds.height)
            if paint.fillHatch and not result.fillLayers.isEmpty()
            {
                // HtmlView would read the repeating gradient's inner stops as a gradient of its own.
                result.fillGradient.clear()
                if not paint.hatchSolid
                {
                    result.fill.clear()
                }
            }

            result.unsupported = result.unsupported or (result.fillGradient.isEmpty() and result.fillLayers.isEmpty())
        }

        result.inset     = {paint.inset[0], paint.inset[1], paint.inset[2], paint.inset[3]}
        result.centered  = paint.centered == .On
        result.bottomed  = paint.bottomed == .On
        result.textAlign = paint.textAlign
        var presetLine = false
        if root.isElement("custom-shape")
        {
            var kind:  String
            var token: Package.Token
            while scan.next(ref token)
            {
                if token.kind == .Start and token.isElement("enhanced-geometry")
                {
                    kind       = token.attribute("type") orelse ""
                    presetLine = kind == "mso-spt32" and
                                 token.attribute("viewBox") == "0 0 21600 21600" and
                                 token.attribute("enhanced-path") == "M 0 0 L 21600 21600 N" and
                                 (token.attribute("mirror-horizontal") orelse "false") == "false" and
                                 (token.attribute("mirror-vertical") orelse "false") == "false"
                }
            }

            if presetLine and not result.unsupported
            {
                // Straight presets can have a zero extent along one axis.
                result.positioned = validBounds and
                                    width.value >= 0 and
                                    height.value >= 0 and
                                    (width.value > 0 or height.value > 0)
            }

            result.round            = kind == "round-rectangle" or kind == "round-rect"
            result.roundFull        = kind == "flowchart-terminator"
            result.ellipse          = kind == "ellipse"
            result.diamond          = kind == "diamond" or kind == "flowchart-decision"
            result.triangle         = kind == "triangle" or kind == "isosceles-triangle"
            result.star5            = kind == "star5"
            result.star4            = kind == "star4"
            result.octagon          = kind == "octagon"
            result.flowChartExtract = kind == "flowchart-extract"
            var polygonCorners: u32
            var polygonStar  = false
            var polygonAngle = -Math.ConstF64.Pi / 2.0_f64
            if kind == "pentagon"
            {
                polygonCorners = 5
            }
            else if kind == "hexagon"
            {
                polygonCorners = 6
                polygonAngle   = -Math.ConstF64.Pi / 6.0_f64
            }
            else if kind == "star6"
            {
                polygonCorners = 12
                polygonStar    = true
            }
            else if kind == "star8"
            {
                polygonCorners = 16
                polygonStar    = true
            }
            else if kind == "parallelogram"
            {
                result.clipPolygon = "25% 0,100% 0,75% 100%,0 100%"
            }
            else if kind == "trapezoid"
            {
                result.clipPolygon = "25% 0,75% 0,100% 100%,0 100%"
            }
            else if kind == "cross"
            {
                result.clipPolygon = "33% 0,67% 0,67% 33%,100% 33%,100% 67%,67% 67%,67% 100%,33% 100%,33% 67%,0 67%,0 33%,33% 33%"
            }
            else if kind == "right-triangle"
            {
                result.clipPolygon = "0 0,0 100%,100% 100%"
            }
            else if kind == "left-right-arrow"
            {
                result.clipPolygon = "0 50%,20% 0,20% 25%,80% 25%,80% 0,100% 50%,80% 100%,80% 75%,20% 75%,20% 100%"
            }
            else if kind == "right-arrow"
            {
                result.clipPolygon = "0 25%,75% 25%,75% 0,100% 50%,75% 100%,75% 75%,0 75%"
            }
            else if kind == "left-arrow"
            {
                result.clipPolygon = "100% 25%,25% 25%,25% 0,0 50%,25% 100%,25% 75%,100% 75%"
            }
            else if kind == "up-arrow"
            {
                result.clipPolygon = "25% 100%,25% 25%,0 25%,50% 0,100% 25%,75% 25%,75% 100%"
            }
            else if kind == "down-arrow"
            {
                result.clipPolygon = "25% 0,75% 0,75% 75%,100% 75%,50% 100%,0 75%,25% 75%"
            }
            else if kind == "flowchart-off-page-connector"
            {
                result.clipPolygon = "0 0,100% 0,100% 79.4%,50% 100%,0 79.4%"
            }

            if polygonCorners
            {
                for index in polygonCorners
                {
                    if index > 0
                    {
                        result.clipPolygon += ","
                    }

                    var radius = 50.0_f64
                    if polygonStar and index % 2
                    {
                        radius = 19.0_f64
                    }

                    let angle = polygonAngle + Math.ConstF64.TwoPi * cast(f64, index) / cast(f64, polygonCorners)
                    let x     = 50.0_f64 + radius * Math.cos(angle)
                    let y     = 50.0_f64 + radius * Math.sin(angle)
                    result.clipPolygon += Format.toString("%{f2}%% %{f2}%%", x, y)
                }
            }

            if kind != "rectangle" and
               kind != "rect" and
               kind != "ooxml-rect" and
               kind != "flowchart-process" and
               not presetLine and
               not result.round and
               not result.roundFull and
               not result.ellipse and
               not result.diamond and
               not result.triangle and
               not result.star5 and
               not result.star4 and
               not result.octagon and
               not result.flowChartExtract and
               not result.clipPolygon.count
            {
                result.unsupported = true
            }
            else if paint.lineEnabled != .Off and
                    (result.diamond or
                     result.triangle or
                     result.star5 or
                     result.star4 or
                     result.octagon or
                     result.flowChartExtract or
                     result.clipPolygon.count)
            {
                result.unsupported = true
            }
        }
        else if root.isElement("ellipse") or root.isElement("circle")
        {
            result.ellipse = true
            if root.isElement("ellipse") and
               root.attribute("kind") != null and
               root.attribute("kind") != "full"
            {
                result.unsupported = true
            }
        }
        else if root.isElement("regular-polygon")
        {
            let corners = catch StrConv.toU64(root.attribute("corners") orelse "") orelse 0
            let concave = root.attribute("concave") orelse "false"
            if corners < 3 or corners > 32 or concave != "false" and concave != "0" or paint.lineEnabled != .Off or result.fill.isEmpty()
            {
                result.unsupported = true
            }
            else
            {
                for index in corners
                {
                    if index > 0
                    {
                        result.clipPolygon += ","
                    }

                    let angle = -Math.ConstF64.Pi / 2.0_f64 + Math.ConstF64.TwoPi * cast(f64, index) / cast(f64, corners)
                    let x     = 50.0_f64 + 50.0_f64 * Math.cos(angle)
                    let y     = 50.0_f64 + 50.0_f64 * Math.sin(angle)
                    result.clipPolygon += Format.toString("%{f2}%% %{f2}%%", x, y)
                }
            }
        }
        else if root.isElement("polygon")
        {
            let points = polygonClipPath(root.attribute("draw:points") orelse "", root.attribute("svg:viewBox") orelse "")
            if points.count == 0 or paint.lineEnabled != .Off or result.fill.count == 0
            {
                result.unsupported = true
            }
            else
            {
                result.clipPolygon = points
            }
        }
        else if root.isElement("polyline")
        {
            // Keep the omission notice and suppress rectangular paint for this unsupported path.
            result.fill.clear()
            result.line.clear()
            result.unsupported = true
        }
        else if not root.isElement("frame") and
                not root.isElement("rect") and
                not root.isElement("circle") and
                not root.isElement("regular-polygon") and
                not root.isElement("line") and
                not root.isElement("connector") and
                not root.isElement("polygon") and
                not isPath
        {
            result.unsupported = true
        }

        // A single straight segment has no vertex where a rounded join could change the stroke.
        result.unsupported = result.unsupported or paint.limited or (paint.roundedJoin == .On and not presetLine)
        let automatic = .automaticTextColor(ref result, group)
        if result.textColor == "auto"
        {
            result.textColor = automatic
        }

        let text = try readText(source, ref .styles.typography, base, .width, automaticColor: automatic, slideNumber: .slideNumber, decimalNumbering: .decimalNumbering, alignment: alignment.toString())
        result.html        = text.html
        result.plainText   = text.plain
        result.unsupported = result.unsupported or text.limited
        result.hidden      = result.hidden or (masterPageNumber and not text.hasPageNumber)
        var plainText = result.plainText
        plainText.trim()
        result.unsupported = result.unsupported or (presetLine and not plainText.isEmpty())
        if result.unsupported and plainText.isEmpty()
        {
            result.html = texts().ui_ObjectOmitted
        }

        if not root.isElement("frame") and
           not root.isElement("rect") and
           not root.isElement("ellipse") and
           not root.isElement("circle") and
           not root.isElement("line") and
           not root.isElement("connector") and
           not root.isElement("polygon") and
           not root.isElement("regular-polygon") and
           not root.isElement("custom-shape") and
           not isPath and
           result.html.isEmpty()
        {
            result.html = texts().ui_ObjectOmitted
        }

        if not .textPreview and
           not result.unsupported and
           result.positioned and
           not result.line.isEmpty()
        {
            .decorateStroke(ref result, ref paint, lineEnds, plainText.isEmpty(), presetLine or isPath)
        }
        else if paint.lineDashed == .On and not result.line.isEmpty()
        {
            result.unsupported = true
        }

        var paths:       Array!{String}
        var mediaTypes:  Array!{String}
        var inlineData:  Array!{String}
        var binaryImage = Swag.U64.Max
        var binaryData:  String
        var description: String
        scan = Package.Scanner.create(source)
        var token: Package.Token
        var inDescription = false
        while scan.next(ref token)
        {
            if token.kind == .Start
            {
                if token.isElement("image")
                {
                    if let value = token.attribute("image-opacity")
                    {
                        if value != "100%"
                        {
                            result.unsupported = true
                        }
                    }

                    if let value = token.attribute("color-mode")
                    {
                        if value != "standard"
                        {
                            result.unsupported = true
                        }
                    }

                    if let value = token.attribute("gamma")
                    {
                        if value != "100%"
                        {
                            result.unsupported = true
                        }
                    }

                    for name in ["luminance", "contrast", "red", "green", "blue"]
                    {
                        if let value = token.attribute(name)
                        {
                            if value != "0%"
                            {
                                result.unsupported = true
                            }
                        }
                    }

                    paths.add(String.from(token.attribute("href") orelse ""))
                    mediaTypes.add(String.from(token.attribute("mime-type") orelse ""))
                    inlineData.add(String{})
                    if paths.count > 8
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }
                }

                if token.isElement("title") or token.isElement("desc")
                {
                    if description.count
                    {
                        description += " "
                    }

                    inDescription = true
                }
                else if token.isElement("binary-data")
                {
                    binaryImage = paths.isEmpty() ? Swag.U64.Max : paths.count - 1
                    binaryData.clear()
                }

                if token.isElement("object") or
                   token.isElement("object-ole") or
                   token.isElement("plugin") or
                   token.isElement("table") or
                   token.isElement("scene")
                {
                    result.html        += texts().ui_ObjectOmitted
                    result.unsupported = true
                }
            }
            else if token.kind == .Text and inDescription
            {
                description += token.text
            }
            else if token.kind == .Text and binaryImage != Swag.U64.Max
            {
                for byte in token.text
                {
                    if byte == ' '_u8 or byte == '\n'_u8 or byte == '\r'_u8 or byte == '\t'_u8
                    {
                        continue
                    }

                    binaryData.append(byte)
                    if binaryData.count > 4 * 1024 * 1024
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }
                }
            }

            if token.kind == .End and token.isElement("binary-data")
            {
                if binaryImage != Swag.U64.Max
                {
                    inlineData[binaryImage] = binaryData
                }

                binaryImage = Swag.U64.Max
                binaryData.clear()
            }
            else if token.kind == .End and (token.isElement("title") or token.isElement("desc"))
            {
                inDescription = false
            }

            if description.count > 1024
            {
                fail Errors.OverflowError{texts().err_TooLarge}
            }
        }

        if (isPath or (presetLine and result.line.count)) and not result.unsupported
        {
            if not .textPreview and result.positioned and plainText.isEmpty()
            {
                let imageDescription = description.isEmpty() ? Pptx.texts().ui_ImageDescription : description.toString()
                let rule             = root.attribute("svg:fill-rule") orelse paint.pathRule.toString()
                let commands         = presetLine ? "M 0 0 L 1 1" : root.attribute("svg:d") orelse ""
                let viewBox          = presetLine ? "0 0 1 1" : root.attribute("svg:viewBox") orelse ""
                let image            = drawPathImage(commands,
                                                     viewBox,
                                                     result.bounds,
                                                     presetLine ? "" : result.fill.toString(),
                                                     result.line.toString(),
                                                     rule,
                                                     result.lineWidth,
                                                     imageDescription)
                if image.html.count
                {
                    result.picture     = true
                    result.html        = image.html
                    result.pathPadding = image.padding
                    if presetLine
                    {
                        result.html.replace("style=\"max-width", "style=\"display:block;max-width")
                    }

                    result.fill.clear()
                    result.line.clear()
                }
            }

            if not result.picture
            {
                result.unsupported = true
                if plainText.isEmpty()
                {
                    result.html = texts().ui_ObjectOmitted
                }
            }
        }

        if .textPreview and not paths.isEmpty()
        {
            result.omittedImages = 1
        }
        else if not isPath and not paths.isEmpty()
        {
            result.picture = true
            result.html.clear()
            let imageDescription = description.isEmpty() ? Pptx.texts().ui_ImageDescription : description
            for path, index in paths
            {
                var image: String
                if let archive = .archive
                {
                    if not path.isEmpty()
                    {
                        image = Odf.imageHtml(.fileName, archive, path.toString(), 0, 0, imageDescription, ref .encodedBytes)
                    }
                }

                if image.isEmpty() and not inlineData[index].isEmpty()
                {
                    let bytes = catch Base64.decode(inlineData[index], 2 * 1024 * 1024) { continue }
                    if .encodedBytes + bytes.count <= 8 * 1024 * 1024
                    {
                        image = Package.embeddedImageHtml(bytes.toSlice(), mediaTypes[index], 0, 0, imageDescription)
                        if not image.isEmpty()
                        {
                            .encodedBytes += bytes.count
                        }
                    }
                }

                if image.isEmpty()
                {
                    continue
                }

                result.html = image
                break
            }

            if result.html.isEmpty()
            {
                result.html          = Pptx.texts().ui_ImageOmitted
                result.picture       = false
                result.omittedImages = 1
            }
        }

        // Quarter-turn text frames become a rotated image so vertical labels keep their layout.
        if root.isElement("frame") and isQuarterTurn(result.rotation)
        {
            discard .renderQuarterTurnText(ref result, plainText)
        }

        result.omissionOnly = result.unsupported and result.html == texts().ui_ObjectOmitted
        .textBytes += result.html.count + result.readingTextHtml.count
        if .textBytes > 32 * 1024 * 1024
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        return result
    }

    // Draws a dashed, marked or translucent stroke as an SVG, which a CSS border cannot be. A line becomes
    // a picture of its own, and a plain rectangle or an ellipse keeps its fill and text under an
    // overlay. Any other outline keeps a CSS border, which can only be translucent.
    mtd decorateStroke(shape: *Pptx.SlideShape, paint: *const Paint, lineEnds: [2] Math.Vector2, bare, openPath: bool)
    {
        var look = StrokeLook{color: shape.line, width: shape.lineWidth, alpha: shape.lineAlpha}
        if paint.lineDashed == .On
        {
            look.dash = .styles.dashPattern(paint.dashName.toString(), shape.lineWidth)
            if look.dash.isEmpty()
            {
                shape.unsupported = true
                return
            }
        }

        if shape.connectorLine
        {
            for end in 2
            {
                let name = end == 0 ? paint.markerStart : paint.markerEnd
                if name.isEmpty() or name == "none"
                {
                    continue
                }

                let entry = .styles.markers.tryFind(name)
                if not entry
                {
                    shape.unsupported = true
                    return
                }

                look.ends[end].marker   = entry.value
                look.ends[end].width    = paint.markerWidth[end] >= 0 ? paint.markerWidth[end] : 3 * shape.lineWidth
                look.ends[end].centered = paint.markerCentered[end] == .On
                look.ends[end].present  = look.ends[end].marker.reach(look.ends[end].width) > 0
            }
        }

        if not look.decorated()
        {
            return
        }

        if openPath
        {
            // A straight preset or a path draws its stroke in its own image.
            shape.unsupported = true
            return
        }

        let bounds = shape.bounds
        if shape.connectorLine
        {
            if not bare
            {
                shape.unsupported = true
                return
            }

            let origin  = Math.Vector2{bounds.x, bounds.y}
            let padding = look.padding()
            let image   = look.image(.Line,
                                     {bounds.width, bounds.height},
                                     {lineEnds[0].x - origin.x, lineEnds[0].y - origin.y},
                                     {lineEnds[1].x - origin.x, lineEnds[1].y - origin.y},
                                     "max-width:100%;height:auto",
                                     Pptx.texts().ui_ImageDescription)
            shape.picture     = true
            shape.html        = image
            shape.pathPadding = padding
            shape.line.clear()
            shape.fill.clear()
            return
        }

        let plain = not (shape.round or
                         shape.roundFull or
                         shape.diamond or
                         shape.triangle or
                         shape.star5 or
                         shape.star4 or
                         shape.octagon or
                         shape.flowChartExtract or
                         shape.clipPolygon.count)
        if (not plain and not shape.ellipse) or
           shape.connector or
           shape.picture or
           bounds.width <= 0 or
           bounds.height <= 0
        {
            // A rounded or polygonal outline keeps its CSS border, which can still be translucent.
            shape.unsupported = shape.unsupported or look.dash.count != 0
            return
        }

        let padding = look.padding()
        let style   = Format.toString("position:absolute;left:%{f4}%%;top:%{f4}%%;width:%{f4}%%;height:%{f4}%%;max-width:none",
                                      -padding / bounds.width * 100,
                                      -padding / bounds.height * 100,
                                      (bounds.width + 2 * padding) / bounds.width * 100,
                                      (bounds.height + 2 * padding) / bounds.height * 100)
        shape.strokeHtml = look.image(shape.ellipse ? .Ellipse : .Rectangle,
                                      {bounds.width, bounds.height},
                                      {},
                                      {},
                                      style.toString(),
                                      "")
        shape.line.clear()
    }

    mtd applyBackground(page: *Pptx.SlidePage, paint: *const Paint) fail
    {
        .backdrop       = {}
        .backdropBounds = {}
        if paint.showBackground == .Off or paint.fillEnabled == .Off
        {
            return
        }

        if paint.fill.count and not paint.fillHatch
        {
            page.background = paint.fill
        }

        if paint.fillGradient or paint.fillHatch
        {
            // Impress draws a page's hatch lines on the plain page, without the hatch's backdrop color.
            let css    = paint.fillGradient ? .styles.gradientCss(paint.gradientName.toString()) : String{}
            let layers = paint.fillGradient ?
                         .styles.gradientLayers(paint.gradientName.toString(), .width, .height) :
                         .styles.hatchLayers(paint.hatchName.toString(), "", .width, .height)
            if css.isEmpty() and layers.isEmpty()
            {
                page.simplified = true
                return
            }

            page.backgroundHtml = Format.toString("<div style=\"position:absolute;left:0;top:0;width:100vw;height:100vh;%pointer-events:none\">%</div>",
                                                  css.isEmpty() ? "" : Format.toString("background:%;", css),
                                                  layers)
            .textBytes += page.backgroundHtml.count
            return
        }

        if not paint.fillBitmap
        {
            return
        }

        if .textPreview
        {
            page.omittedImages += 1
            return
        }

        let path = .styles.bitmaps.tryFind(String.from(paint.bitmap.value(.Name)))
        var image: String
        if path and .archive
        {
            image = Odf.imageHtml(.fileName, .archive, path.value, 0, 0, "", ref .encodedBytes, backdrop: ref .backdrop)
        }

        let bounds = paint.bitmap.bounds({.width, .height}, .backdrop.intrinsicSize)
        if image.isEmpty() or bounds.isEmpty()
        {
            page.simplified    = true
            page.omittedImages += 1
            return
        }

        .backdropBounds = bounds
        let width  = bounds.width / .width * 100
        let height = bounds.height / .height * 100
        image.replace("max-width:100%;height:auto", Format.toString("width:%{f4}vw;height:%{f4}vh;max-width:none", width, height))
        page.backgroundHtml = Format.toString("<div style=\"position:absolute;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vh;pointer-events:none\">%</div>",
                                              bounds.x / .width * 100,
                                              bounds.y / .height * 100,
                                              width,
                                              height,
                                              image)
        .textBytes += page.backgroundHtml.count
        if .textBytes > 32 * 1024 * 1024
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }
    }

    // A simplified drawing with saved bounds can still stay on its authored canvas.
    mtd preserveFittedCanvas(page: *Pptx.SlidePage, knownPageSize: bool, positionedDrawing = false)
    {
        if not knownPageSize or (page.backgroundHtml.isEmpty() and not positionedDrawing)
        {
            return
        }

        var hasDrawing = not page.backgroundHtml.isEmpty()
        for ref shape in page.shapes
        {
            if not shape.positioned and (shape.html.count or shape.plainText.count)
            {
                return
            }

            hasDrawing = hasDrawing or (shape.positioned and not shape.omissionOnly)
        }

        page.fittedWithOmissions = hasDrawing
    }

    mtd page(source: string, masterMode = false, backdrop: maybe *const Paint = null, showPageNumber = false)->Pptx.SlidePage fail
    {
        var result: Pptx.SlidePage
        result.background = "FFFFFF"
        if let paint = backdrop
        {
            try .applyBackground(ref result, paint)
        }

        var scan             = Package.Scanner.create(source)
        var token:  Package.Token
        var depth            = 0_u64
        var skip             = Swag.U64.Max
        var shapeAt          = Swag.U64.Max
        var shapeDepth       = Swag.U64.Max
        var masterPageNumber = false
        var groups: Array!{GroupTransform}
        var notesAt          = Swag.U64.Max
        while true
        {
            let at = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if token.kind == .Start
            {
                depth += 1
                if skip == Swag.U64.Max
                {
                    if token.isElement("notes") and not masterMode and not .textPreview
                    {
                        notesAt = at
                    }

                    if token.isElement("notes") or
                       token.isElement("annotation") or
                       token.isElement("animations") or
                       token.isElement("scripts") or
                       token.isElement("event-listeners")
                    {
                        skip = depth
                    }
                    else if shapeAt == Swag.U64.Max
                    {
                        if token.isElement("g")
                        {
                            let layer = .styles.layer(token.attribute("layer") orelse "")
                            if layer.visible
                            {
                                let parent = groups.isEmpty() ? GroupTransform{} : groups[groups.count - 1]
                                let hasLocalGeometry = token.attribute("svg:viewBox") != null or
                                                       token.attribute("svg:x") != null or
                                                       token.attribute("svg:y") != null or
                                                       token.attribute("svg:width") != null or
                                                       token.attribute("svg:height") != null
                                var group: GroupTransform
                                group.depth     = depth
                                group.supported = not hasLocalGeometry and (groups.isEmpty() or parent.supported)
                                if not group.supported
                                {
                                    result.simplified = true
                                }

                                groups.add(group)
                            }
                            else
                            {
                                skip = depth
                            }
                        }
                        else if token.isElement("frame") or
                                token.isElement("rect") or
                                token.isElement("custom-shape") or
                                token.isElement("ellipse") or
                                token.isElement("circle") or
                                token.isElement("path") or
                                token.isElement("polygon") or
                                token.isElement("regular-polygon") or
                                token.isElement("polyline") or
                                token.isElement("scene") or
                                token.isElement("caption") or
                                token.isElement("measure") or
                                token.isElement("line") or
                                token.isElement("connector")
                        {
                            let kind = token.attribute("class")
                            masterPageNumber = masterMode and showPageNumber and kind == "page-number"
                            if masterMode and
                               not masterPageNumber and
                               (token.attribute("placeholder") == "true" or kind != null)
                            {
                                skip = depth
                            }
                            else
                            {
                                let layer = .styles.layer(token.attribute("layer") orelse "")
                                result.simplified = result.simplified or layer.limited
                                if not layer.visible
                                {
                                    skip = depth
                                }
                                else
                                {
                                    shapeAt    = at
                                    shapeDepth = depth
                                }
                            }
                        }
                    }
                }
            }

            if token.kind == .End or token.empty
            {
                if skip == depth
                {
                    if notesAt != Swag.U64.Max
                    {
                        result.notesHtml += try readSpeakerNotes(source[notesAt until scan.offset], ref .styles.typography)
                        .textBytes       += result.notesHtml.count
                        if .textBytes > 32 * 1024 * 1024
                        {
                            fail Errors.OverflowError{texts().err_TooLarge}
                        }

                        notesAt = Swag.U64.Max
                    }

                    skip = Swag.U64.Max
                }
                else if skip == Swag.U64.Max and shapeDepth == depth
                {
                    let group = groups.isEmpty() ? GroupTransform{supported: true} : groups[groups.count - 1]
                    let shape = try .shape(source[shapeAt until scan.offset], group, masterPageNumber)
                    if not groups.isEmpty()
                    {
                        if not group.supported or not shape.positioned
                        {
                            shape.positioned  = false
                            shape.unsupported = true
                        }
                    }

                    if not shape.hidden
                    {
                        result.shapes.add(shape)
                        result.simplified    = result.simplified or shape.unsupported or not shape.positioned
                        result.omittedImages += shape.omittedImages
                        if result.shapes.count > 2048
                        {
                            fail Errors.OverflowError{texts().err_TooLarge}
                        }
                    }

                    shapeAt    = Swag.U64.Max
                    shapeDepth = Swag.U64.Max
                }

                if not groups.isEmpty() and groups[groups.count - 1].depth == depth
                {
                    groups.removeAt(groups.count - 1)
                }

                depth -= 1
            }
        }

        if scan.damaged
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return result
    }
}

// Draw pages adapt to the same fitted canvas and text-reading controls as Impress and PowerPoint.
func loadGraphics(fileName, invalid, tooLarge, encrypted: string, textPreview = false, firstPage = false)->Pptx.Presentation fail
{
    if Swag.isCancelled() or ((textPreview or firstPage) and (try File.info(fileName)).size > Pptx.ThumbnailPackageLimit)
    {
        return {}
    }

    let archive     = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.graphics", invalid, tooLarge, encrypted)
    let parts       = Package.PartReader{fileName, ref archive, invalid, tooLarge}
    let content     = try parts.text("content.xml", limit: textPreview or firstPage ? Pptx.ThumbnailXmlLimit : 16 * 1024 * 1024_u64)
    let styleSource = try parts.text("styles.xml", required: false, limit: textPreview or firstPage ? Pptx.ThumbnailXmlLimit : 8 * 1024 * 1024_u64)
    return try loadGraphicsSource(fileName, content, styleSource, ref archive, invalid, tooLarge, textPreview, firstPage)
}

private func loadGraphicsSource(fileName, content, styleSource: string, archive: maybe *const Archive.Zip, invalid, tooLarge: string, textPreview: bool, firstPage = false)->Pptx.Presentation fail
{
    var styles: Styles
    if styleSource.count
    {
        try styles.read(styleSource)
    }

    try styles.read(content)
    styles.typography.finish()

    var reader: Reader
    reader.fileName    = fileName
    reader.archive     = archive
    reader.styles      = ref styles
    reader.textPreview = textPreview
    var result:     Pptx.Presentation
    var scan                = Package.Scanner.create(content)
    var token:      Package.Token
    var depth               = 0_u64
    var drawing             = Swag.U64.Max
    var pageAt              = Swag.U64.Max
    var pageDepth           = Swag.U64.Max
    var metadataStart       = Swag.U64.Max
    var pageStyle:  String
    var masterName: String
    var pageTitle:  String
    var pageGeometryLimited = false
    while true
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let at = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.kind == .Start
        {
            depth += 1
            if token.isElement("drawing")
            {
                drawing = depth
            }
            else if not textPreview and
                    not archive and
                    depth == 2 and
                    token.isElement("meta") and
                    not token.empty
            {
                metadataStart = scan.offset
            }
            else if drawing != Swag.U64.Max and depth == drawing + 1 and token.isElement("page")
            {
                pageAt     = at
                pageDepth  = depth
                pageStyle  = token.attribute("style-name") orelse ""
                masterName = token.attribute("master-page-name") orelse ""
                pageTitle  = token.attribute("name") orelse ""
                pageGeometryLimited = false
                if let master = styles.masters.tryFind(masterName)
                {
                    if let layout = styles.layouts.tryFind(master.value.layout)
                    {
                        if result.slides.isEmpty()
                        {
                            reader.width  = layout.value.size.x
                            reader.height = layout.value.size.y
                            result.width  = reader.width
                            result.height = reader.height
                        }
                        else if Math.abs(layout.value.size.x - reader.width) > 0.01 or Math.abs(layout.value.size.y - reader.height) > 0.01
                        {
                            pageGeometryLimited = true
                        }
                    }
                }
            }
        }

        if token.kind == .End or token.empty
        {
            if depth == pageDepth
            {
                var background: Paint
                let paint  = styles.paint(pageStyle, "drawing-page")
                let master = styles.masters.tryFind(masterName)
                if master
                {
                    background = styles.paint(master.value.style, "drawing-page")
                }

                background.overlay(ref paint)
                var page = try reader.page(content[pageAt until scan.offset], backdrop: ref background)
                if master
                {
                    if paint.showMaster != .Off
                    {
                        let inherited = try reader.page(master.value.source, true)
                        page.shapes.insertAt(0, inherited.shapes.toSlice())
                        page.simplified    = page.simplified or inherited.simplified
                        page.omittedImages += inherited.omittedImages
                    }

                    page.simplified = page.simplified or master.value.limited
                }

                let knownPageSize = not pageGeometryLimited and (not masterName.count or (master and styles.layouts.tryFind(master.value.layout)))
                reader.preserveFittedCanvas(ref page, knownPageSize, positionedDrawing: master and styles.layouts.tryFind(master.value.layout))
                page.simplified = page.simplified or
                                  pageGeometryLimited or
                                  paint.limited or
                                  paint.roundedJoin == .On or
                                  (masterName.count > 0 and not master)

                page.title = pageTitle.isEmpty() ? Format.toString(Pptx.texts().ui_Page, result.slides.count + 1) : pageTitle
                for shape in page.shapes where not shape.plainText.isEmpty()
                {
                    if shape.isTitle()
                    {
                        page.title = shape.plainText
                        page.title.trim()
                        break
                    }
                }

                if page.shapes.count > 2048 or page.title.count > 4096
                {
                    fail Errors.OverflowError{tooLarge}
                }

                result.omittedImages += page.omittedImages
                result.slides.add(page)
                if textPreview or firstPage
                {
                    return result
                }

                if result.slides.count > 200
                {
                    fail Errors.OverflowError{tooLarge}
                }

                pageAt    = Swag.U64.Max
                pageDepth = Swag.U64.Max
            }

            if depth == 2 and metadataStart != Swag.U64.Max and token.isElement("meta")
            {
                result.properties = Package.DocumentProperties.readOpenDocument(content[metadataStart until at])
                metadataStart     = Swag.U64.Max
            }

            if drawing == depth
            {
                drawing = Swag.U64.Max
            }

            depth -= 1
        }
    }

    if scan.damaged or result.slides.isEmpty()
    {
        fail Errors.InvalidFormatError{invalid}
    }

    if let package = archive
    {
        result.properties = Package.DocumentProperties.read(fileName, package)
    }

    return result
}

// Flat OpenDocument Graphics stores its page tree and styles in one bounded XML document.
func loadFlatGraphics(fileName, invalid, tooLarge: string, textPreview = false, firstPage = false)->Pptx.Presentation fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    const FlatLimit = 16 * 1024 * 1024_u64
    var content: String
    if textPreview
    {
        var stream = try File.openRead(fileName)
        let size   = try stream.size()
        if size > Pptx.ThumbnailXmlLimit
        {
            return {}
        }

        content = try stream.readUtf8Chunk(Pptx.ThumbnailXmlLimit + 4)
        if content.count != size or (try stream.size()) != size
        {
            fail Errors.InvalidFormatError{invalid}
        }

        if content.count >= 3 and
           content[0] == 0xEF_u8 and
           content[1] == 0xBB_u8 and
           content[2] == 0xBF_u8
        {
            content = String.from(content.toString()[3 to])
        }
    }
    else
    {
        let info = try File.info(fileName)
        if info.size > FlatLimit
        {
            fail Errors.OverflowError{tooLarge}
        }

        content = try File.readAllText(fileName)
    }

    // The preview stops building pages early, so check the whole flat document first.
    if textPreview or firstPage
    {
        try Package.validatePartXml(content, invalid, tooLarge)
    }

    var scan      = Package.Scanner.create(content)
    var root: Package.Token
    var foundRoot = false
    while scan.next(ref root)
    {
        if root.kind == .Start
        {
            foundRoot = true
            break
        }
    }

    if not foundRoot or not root.isElement("document")
    {
        fail Errors.InvalidFormatError{invalid}
    }

    let mime = root.attribute("office:mimetype") orelse root.attribute("mimetype") orelse ""
    if mime != "application/vnd.oasis.opendocument.graphics" and
       mime != "application/vnd.oasis.opendocument.graphics-flat-xml"
    {
        fail Errors.InvalidFormatError{invalid}
    }

    return try loadGraphicsSource(fileName, content, String{}, null, invalid, tooLarge, textPreview, firstPage)
}

// Impress pages adapt to the same fitted slide and text-reading controls as PowerPoint.
func load(fileName: string)->Pptx.Presentation fail
{
    return try loadPresentation(fileName, textPreview: false)
}

func loadPresentation(fileName: string, textPreview: bool, firstPage = false)->Pptx.Presentation fail
{
    if Swag.isCancelled() or ((textPreview or firstPage) and (try File.info(fileName)).size > Pptx.ThumbnailPackageLimit)
    {
        return {}
    }

    let archive = try Odf.openPackage(fileName, "application/vnd.oasis.opendocument.presentation", texts().err_Invalid, texts().err_TooLarge, texts().err_Encrypted)
    let parts   = Package.PartReader{fileName, ref archive, texts().err_Invalid, texts().err_TooLarge}

    // ODP stores all slide markup in this one member. The preview scans only a bounded member
    // and stops building the presentation after its first page.
    let content = try parts.text("content.xml", limit: textPreview or firstPage ? Pptx.ThumbnailXmlLimit : 16 * 1024 * 1024_u64)
    var styles: Styles
    try styles.read(try parts.text("styles.xml", required: false, limit: textPreview or firstPage ? Pptx.ThumbnailXmlLimit : 8 * 1024 * 1024_u64))
    try styles.read(content)
    styles.typography.finish()
    var reader: Reader
    reader.fileName    = fileName
    reader.archive     = ref archive
    reader.styles      = ref styles
    reader.textPreview = textPreview
    var result:     Pptx.Presentation
    var scan         = Package.Scanner.create(content)
    var token:      Package.Token
    var depth        = 0_u64
    var presentation = Swag.U64.Max
    var pageAt       = Swag.U64.Max
    var pageDepth    = Swag.U64.Max
    var title:      String
    var hidden       = false
    var masterName: String
    var pageStyle:  String
    while true
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let at = scan.offset
        if not scan.next(ref token)
        {
            break
        }

        if token.kind == .Start
        {
            depth += 1
            if token.isElement("presentation")
            {
                presentation = depth
            }
            else if presentation != Swag.U64.Max and depth == presentation + 1 and token.isElement("page")
            {
                pageAt     = at
                pageDepth  = depth
                title      = token.attribute("name") orelse ""
                hidden     = token.attribute("visibility") == "hidden"
                masterName = token.attribute("master-page-name") orelse ""
                pageStyle  = token.attribute("style-name") orelse ""
                reader.decimalNumbering = true
                if let master = styles.masters.tryFind(masterName)
                {
                    if let layout = styles.layouts.tryFind(master.value.layout)
                    {
                        reader.decimalNumbering = layout.value.decimalNumbering
                        if result.slides.isEmpty()
                        {
                            reader.width  = layout.value.size.x
                            reader.height = layout.value.size.y
                            result.width  = reader.width
                            result.height = reader.height
                        }
                    }
                }
            }
        }

        if token.kind == .End or token.empty
        {
            if depth == pageDepth
            {
                var background: Paint
                var knownPageSize = not masterName.count
                let paint         = styles.paint(pageStyle, "drawing-page")
                let master        = styles.masters.tryFind(masterName)
                if master
                {
                    background = styles.paint(master.value.style, "drawing-page")
                }

                background.overlay(ref paint)
                reader.slideNumber = result.slides.count + 1
                var page = try reader.page(content[pageAt until scan.offset], backdrop: ref background)
                if master
                {
                    if paint.showMaster != .Off
                    {
                        let inherited = try reader.page(master.value.source, true, showPageNumber: background.showPageNumber == .On)
                        page.shapes.insertAt(0, inherited.shapes.toSlice())
                        page.simplified    = page.simplified or inherited.simplified
                        page.omittedImages += inherited.omittedImages
                    }

                    if let layout = styles.layouts.tryFind(master.value.layout)
                    {
                        knownPageSize   = Math.abs(layout.value.size.x - reader.width) <= 0.1 and Math.abs(layout.value.size.y - reader.height) <= 0.1
                        page.simplified = page.simplified or not knownPageSize
                    }
                }

                reader.preserveFittedCanvas(ref page, knownPageSize)
                page.simplified = page.simplified or paint.limited or paint.roundedJoin == .On
                if not masterName.isEmpty()
                {
                    let master = styles.masters.tryFind(masterName)
                    if not master
                    {
                        page.simplified = true
                    }
                    else if not styles.layouts.tryFind(master.value.layout)
                    {
                        page.simplified = true
                    }
                }

                page.title = title
                for shape in page.shapes where not shape.plainText.isEmpty() and shape.placeholderKind != "page-number"
                {
                    if shape.isTitle() or page.title.isEmpty()
                    {
                        page.title = shape.plainText
                        page.title.trim()
                        break
                    }
                }

                if hidden
                {
                    page.title = Format.toString(texts().ui_Hidden, page.title)
                }

                if page.shapes.count > 2048 or page.title.count > 4096
                {
                    fail Errors.OverflowError{texts().err_TooLarge}
                }

                result.omittedImages += page.omittedImages
                result.slides.add(page)
                if textPreview or firstPage
                {
                    return result
                }

                if result.slides.count > 200
                {
                    fail Errors.OverflowError{texts().err_TooLarge}
                }

                pageAt    = Swag.U64.Max
                pageDepth = Swag.U64.Max
            }

            if presentation == depth
            {
                presentation = Swag.U64.Max
            }

            depth -= 1
        }
    }

    if scan.damaged or result.slides.isEmpty()
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    result.properties = Package.DocumentProperties.read(fileName, ref archive)
    return result
}
