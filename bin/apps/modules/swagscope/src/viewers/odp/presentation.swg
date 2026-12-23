#global internal
#global namespace Viewers.Odp

using Core, Gui, Pixel

private struct DrawPoint
{
    x: f64
    y: f64
}

private func isQuarterTurn(rotation: f32)->bool => Math.abs(Math.abs(rotation) - 90) < 0.0001

func polygonClipPath(pointsText, viewBoxText: string)->String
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

        .encodedBytes += bytes.count
        if shape.readingTextHtml.isEmpty()
        {
            shape.readingTextHtml = #move shape.html
        }

        shape.html   = html
        shape.bounds = {bounds.x + (bounds.width - bounds.height) / 2,
                        bounds.y + (bounds.height - bounds.width) / 2, bounds.height, bounds.width}
        shape.rotation = 0
        shape.picture  = true
        return true
    }

    // Resolve only automatic ink against the sampled image under the visible transparent frame.
    mtd const automaticTextColor(shape: *const Pptx.SlideShape)->string
    {
        let preview = ref .backdrop.jpegPreview
        if not preview.isValid() or not shape.positioned or shape.fill.count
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

    // Fills a frame with its table or its chart. Returns false when it holds anything else.
    mtd frameContent(source: string, shape: *Pptx.SlideShape, base: Docx.RunFormat)->bool fail
    {
        var scan  = Package.Scanner.create(source)
        var token:  Package.Token
        var target: String
        var table = false
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("table")
            {
                table = true
                break
            }

            if token.isElement("object")
            {
                target = token.attribute("href") orelse ""
                break
            }

            if token.isElement("text-box") or token.isElement("image")
            {
                break
            }
        }

        if table
        {
            let content = try DrawTable.read(source, .styles, .width, base, .slideNumber)
            shape.html            = content.html
            shape.readingTextHtml = content.reading
            shape.plainText       = content.plain
            shape.unsupported     = shape.unsupported or content.limited
            shape.fontSize        = base.size * 50
            shape.textColor       = base.color == "auto" ? String.from("000000") : base.color
        }
        else if target.count and .archive and not .textPreview
        {
            let parts = Package.PartReader{.fileName, .archive, texts().err_Invalid, texts().err_TooLarge}
            var chart = Ods.readChartObject(ref parts, target.toString())
            if chart.series.isEmpty()
            {
                return false
            }

            let picture = catch drawChart(ref chart, {shape.bounds.width, shape.bounds.height}) { return false; }
            if .encodedBytes + picture.bytes > 8 * 1024 * 1024
            {
                return false
            }

            .encodedBytes         += picture.bytes
            shape.picture         = true
            shape.html            = picture.html
            shape.readingTextHtml = picture.reading
            shape.plainText       = picture.plain
        }
        else
        {
            return false
        }

        // Neither shows the fill and the line that the style of its frame carries.
        shape.fill.clear()
        shape.line.clear()
        shape.fillGradient.clear()
        shape.fillLayers.clear()
        shape.inset    = {}
        shape.centered = false
        shape.bottomed = false
        .textBytes     += shape.html.count + shape.readingTextHtml.count
        if .textBytes > 32 * 1024 * 1024
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        return true
    }

    mtd shape(source: string, masterPageNumber: bool)->Pptx.SlideShape fail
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
        var frame:    OutlinePen
        let routed = root.isElement("connector") and
                     root.attribute("svg:d") != null and
                     root.attribute("type") != "line"
        if root.isElement("line") or root.isElement("connector")
        {
            let straightConnector = root.isElement("line") or root.attribute("type") == "line"
            let x1 = Odf.canvasPoints(root.attribute("x1") orelse "")
            let y1 = Odf.canvasPoints(root.attribute("y1") orelse "")
            let x2 = Odf.canvasPoints(root.attribute("x2") orelse "")
            let y2 = Odf.canvasPoints(root.attribute("y2") orelse "")
            if x1.valid and y1.valid and x2.valid and y2.valid
            {
                lineEnds[0] = {cast(f32, x1.value * 4 / 3), cast(f32, y1.value * 4 / 3)}
                lineEnds[1] = {cast(f32, x2.value * 4 / 3), cast(f32, y2.value * 4 / 3)}
                if let transform = root.attribute("draw:transform") orelse root.attribute("transform")
                {
                    // A line moves with its ends.
                    let turned = catch DrawTransform.read(transform) orelse DrawTransform{known: false}
                    if turned.known
                    {
                        lineEnds[0] = turned.apply(lineEnds[0])
                        lineEnds[1] = turned.apply(lineEnds[1])
                    }

                    result.unsupported = not turned.known
                }

                result.bounds = {Math.min(lineEnds[0].x, lineEnds[1].x),
                                 Math.min(lineEnds[0].y, lineEnds[1].y),
                                 Math.abs(lineEnds[1].x - lineEnds[0].x),
                                 Math.abs(lineEnds[1].y - lineEnds[0].y)}
                result.positioned       = straightConnector or routed
                result.connectorReverse = (lineEnds[1].x - lineEnds[0].x) * (lineEnds[1].y - lineEnds[0].y) < 0
                result.unsupported      = result.unsupported or not (straightConnector or routed)
            }
            else
            {
                result.unsupported = true
            }

            result.connector     = true
            result.connectorLine = straightConnector
        }

        let drawnPath = isPath or root.isElement("polyline") or root.isElement("custom-shape")
        if drawnPath and validBounds and width.value >= 0 and height.value >= 0
        {
            // A straight path has no extent along one axis.
            result.positioned = width.value > 0 or height.value > 0
        }

        if not result.connector
        {
            frame.size[0] = result.bounds.width
            frame.size[1] = result.bounds.height
            if let transform = root.attribute("draw:transform") orelse root.attribute("transform")
            {
                let turned = catch DrawTransform.read(transform) orelse DrawTransform{known: false}
                if not turned.known or not result.positioned or not turned.place(ref result, ref frame)
                {
                    result.positioned  = false
                    result.unsupported = true
                }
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

        // The text keeps the formatting of its frame, or that of its own level in an outline.
        var levels: Array!{TextLevel}
        var outlines = .styles.typography.outlineLevels(presentationStyle)
        for ref own in outlines
        {
            var level: TextLevel
            level.run.size  = 36
            level.run.color = "000000"
            graphic.applyRun(ref level.run)
            own.applyRun(ref level.run)
            textStyle.applyRun(ref level.run)
            level.paragraph = own.paragraph
            level.paragraph.overlay(ref textStyle.paragraph)
            levels.add(#move level)
        }

        if levels.isEmpty()
        {
            var level = TextLevel{base, graphic.paragraph}
            if presentationStyle.count
            {
                let properties = .styles.typography.lookup(presentationStyle, .Presentation)
                level.paragraph.overlay(ref properties.paragraph)
            }

            level.paragraph.overlay(ref textStyle.paragraph)
            levels.add(#move level)
        }

        result.fontSize  = base.size * 50
        result.textColor = base.color
        result.fill      = paint.fillEnabled == .Off ? String{} : paint.fill
        result.line      = paint.lineEnabled == .Off ? String{} : paint.line
        result.lineWidth = Math.max(paint.lineWidth, 1)     // A line without a width is a hairline.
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
        result.textAlign = paint.textAlign == "justify" ? String{} : paint.textAlign     // The text area spans the shape; the paragraphs align themselves.
        if root.isElement("frame") and (try .frameContent(source, ref result, base))
        {
            return result
        }

        let outline    = catch .outline(ref root, source, ref result, ref frame, ref paint, lineEnds) orelse Outline{}
        let outlined   = not outline.parts.isEmpty()
        var presetLine = false
        if outlined
        {
            // The outline below draws the whole object.
        }
        else if frame.skewed
        {
            result.unsupported = true
        }
        else if root.isElement("custom-shape")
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
        else if isPath or root.isElement("polyline")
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

        result.unsupported = result.unsupported or paint.limited
        let automatic = .automaticTextColor(ref result)
        if result.textColor == "auto"
        {
            result.textColor = automatic
        }

        let text = try readText(source, ref .styles.typography, base, .width, automaticColor: automatic, slideNumber: .slideNumber, decimalNumbering: .decimalNumbering, alignment: alignment.toString(), levels: levels.toSlice())
        result.html      = text.html
        result.plainText = text.plain
        if text.listed
        {
            // The slide draws its labels as text, and the reading text keeps the lists themselves.
            let reading = try readText(source, ref .styles.typography, base, .width, readerStyle: true, slideNumber: .slideNumber, decimalNumbering: .decimalNumbering)
            result.readingTextHtml = reading.html
        }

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

        if outlined
        {
            // The outline carries its own stroke.
        }
        else if not .textPreview and
                not result.unsupported and
                result.positioned and
                not result.line.isEmpty()
        {
            .decorateStroke(ref result, ref paint, lineEnds, plainText.isEmpty())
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
        var embedded      = false     // The frame holds an object, whose picture was saved beside it.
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

                if token.isElement("object") or token.isElement("object-ole")
                {
                    embedded = true
                }
                else if token.isElement("plugin") or token.isElement("table") or token.isElement("scene")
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

        if outlined and not .textPreview and result.positioned
        {
            .paintOutline(ref result, ref outline, ref paint, plainText.isEmpty(), description.toString())
        }
        else if outlined
        {
            result.unsupported = true
            if plainText.isEmpty()
            {
                result.html = texts().ui_ObjectOmitted
            }
        }

        if .textPreview and not paths.isEmpty()
        {
            result.omittedImages = 1
        }
        else if not outlined and not paths.isEmpty()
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
                result.html          = embedded ? texts().ui_ObjectOmitted : Pptx.texts().ui_ImageOmitted
                result.picture       = false
                result.omittedImages = embedded ? 0 : 1
                result.unsupported   = result.unsupported or embedded
            }
        }
        else if embedded
        {
            result.html        += texts().ui_ObjectOmitted
            result.unsupported = true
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

    // Adds the dash and the markers of a stroke. Returns false, with the shape marked, when the document names one that it
    // does not define.
    mtd completeStroke(shape: *Pptx.SlideShape, look: *StrokeLook, paint: *const Paint, marked: bool)->bool
    {
        if paint.lineDashed == .On
        {
            look.dash = .styles.dashPattern(paint.dashName.toString(), shape.lineWidth)
            if look.dash.isEmpty()
            {
                shape.unsupported = true
                return false
            }
        }

        for end in 2 where marked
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
                return false
            }

            look.ends[end].marker   = entry.value
            look.ends[end].width    = paint.markerWidth[end] >= 0 ? paint.markerWidth[end] : 3 * shape.lineWidth
            look.ends[end].centered = paint.markerCentered[end] == .On
            look.ends[end].present  = look.ends[end].marker.reach(look.ends[end].width) > 0
        }

        return true
    }

    // Reads the outline of an object that a CSS box cannot show, and fails for any other object.
    mtd outline(root: *const Package.Token, source: string, shape: *Pptx.SlideShape, frame: *const OutlinePen, paint: *const Paint, lineEnds: [2] Math.Vector2)->Outline fail
    {
        var result: #returntype
        var pen     = deref frame
        let size    = Math.Vector2{cast(f32, frame.size[0]), cast(f32, frame.size[1])}
        let stroked = not shape.line.isEmpty()
        if root.isElement("custom-shape")
        {
            var geometry = try EnhancedGeometry.read(source)
            geometry.hasFill   = not shape.fill.isEmpty()
            geometry.hasStroke = stroked
            switch geometry.kind.toString()
            {
            case "rectangle", "rect", "ooxml-rect", "flowchart-process", "ellipse":
                if not frame.skewed
                {
                    fail Errors.InvalidFormatError{}
                }

            default:
                break
            }

            return try geometry.outline(size, frame)
        }

        if root.isElement("path") or root.isElement("polyline") or root.isElement("polygon")
        {
            let points = root.attribute("draw:points") orelse root.attribute("points") orelse ""
            let boxed  = root.attribute("svg:viewBox") orelse root.attribute("viewBox") orelse ""
            if root.isElement("polygon") and
               not stroked and
               not frame.skewed and
               not shape.fill.isEmpty() and
               polygonClipPath(points, boxed).count
            {
                fail Errors.InvalidFormatError{}
            }

            let box = try drawViewBox(boxed)
            pen.fit(box.x, box.y, box.width, box.height, size)
            if root.isElement("path")
            {
                try pen.path(root.attribute("svg:d") orelse "")
            }
            else
            {
                try pen.polygon(points, root.isElement("polygon"))
            }

            let rule = root.attribute("svg:fill-rule") orelse paint.pathRule.toString()
            if rule.count and rule != "nonzero" and rule != "evenodd"
            {
                fail Errors.InvalidFormatError{}
            }

            result.evenOdd = rule != "nonzero"
        }
        else if root.isElement("regular-polygon")
        {
            let corners = catch StrConv.toU64(root.attribute("corners") orelse "") orelse 0
            let concave = root.attribute("concave") == "true" or root.attribute("concave") == "1"
            if corners < 3 or
               corners > 128 or
               (not stroked and not concave and not frame.skewed and not shape.fill.isEmpty())
            {
                fail Errors.InvalidFormatError{}
            }

            let sharp = root.attribute("sharpness") orelse "0%"
            let share = Utf8.endsWith(sharp, "%") ? catch StrConv.toF64(sharp[until sharp.count - 1]) orelse 0 : 0.0_f64
            let inner = 1 - Math.clamp(share, 0.0_f64, 100.0_f64) / 100
            let count = concave ? 2 * corners : corners
            for index in count
            {
                let radius = concave and index % 2 ? inner : 1.0_f64
                let angle  = -Math.ConstF64.Pi / 2 + Math.ConstF64.TwoPi * cast(f64, index) / cast(f64, count)
                let x      = frame.size[0] / 2 * (1 + radius * Math.cos(angle))
                let y      = frame.size[1] / 2 * (1 + radius * Math.sin(angle))
                if index
                {
                    try pen.lineTo(x, y)
                }
                else
                {
                    try pen.moveTo(x, y)
                }
            }

            pen.close()
        }
        else if root.isElement("ellipse") or root.isElement("circle")
        {
            let kind = root.attribute("kind") orelse "full"
            if kind == "full" and not frame.skewed
            {
                fail Errors.InvalidFormatError{}
            }

            // Draw measures both angles counter-clockwise from the right.
            var start = 0.0_f64
            var sweep = -Math.ConstF64.TwoPi
            if kind != "full"
            {
                const Degree = Math.ConstF64.Pi / 180
                start = -(try StrConv.toF64(root.attribute("start-angle") orelse "")) * Degree
                sweep = -(try StrConv.toF64(root.attribute("end-angle") orelse "")) * Degree - start
                if not Math.isFinite(start) or
                   not Math.isFinite(sweep) or
                   Math.abs(start) > 100 or
                   Math.abs(sweep) > 100
                {
                    fail Errors.InvalidFormatError{}
                }

                while sweep >= 0
                {
                    sweep -= Math.ConstF64.TwoPi
                }
            }

            let radiusX = frame.size[0] / 2
            let radiusY = frame.size[1] / 2
            try pen.ellipse(radiusX, radiusY, radiusX, radiusY, start, sweep, false)
            if kind == "section"
            {
                try pen.lineTo(radiusX, radiusY)
            }

            if kind != "arc"
            {
                pen.close()
            }
        }
        else if root.isElement("rect")
        {
            let corner = Odf.canvasPoints(root.attribute("corner-radius") orelse "0pt")
            let radius = corner.valid ? Math.clamp(corner.value * 4 / 3, 0.0_f64, Math.min(frame.size[0], frame.size[1]) / 2) : 0.0_f64
            if radius <= 0 and not frame.skewed
            {
                fail Errors.InvalidFormatError{}
            }

            let right = frame.size[0]
            let below = frame.size[1]
            const Quarter = Math.ConstF64.Pi / 2
            try pen.moveTo(radius, 0)
            try pen.lineTo(right - radius, 0)
            try pen.ellipse(right - radius, radius, radius, radius, -Quarter, Quarter, true)
            try pen.lineTo(right, below - radius)
            try pen.ellipse(right - radius, below - radius, radius, radius, 0, Quarter, true)
            try pen.lineTo(radius, below)
            try pen.ellipse(radius, below - radius, radius, radius, Quarter, Quarter, true)
            try pen.lineTo(0, radius)
            try pen.ellipse(radius, radius, radius, radius, 2 * Quarter, Quarter, true)
            pen.close()
        }
        else if root.isElement("connector") and shape.positioned and not shape.connectorLine
        {
            // Draw saves the route in hundredths of a millimeter from the corner of the page.
            const Unit = 96.0_f64 / 2540
            pen.scale    = [Unit, Unit]
            pen.shift[0] = -shape.bounds.x
            pen.shift[1] = -shape.bounds.y
            try pen.path(root.attribute("svg:d") orelse "")
            let first = pen.first.at
            let last  = pen.last.at
            for axis in 2
            {
                let place = axis == 0 ? Math.abs(first.x + shape.bounds.x - lineEnds[0].x) + Math.abs(last.x + shape.bounds.x - lineEnds[1].x) :
                            Math.abs(first.y + shape.bounds.y - lineEnds[0].y) + Math.abs(last.y + shape.bounds.y - lineEnds[1].y)
                if place > 4
                {
                    fail Errors.InvalidFormatError{}
                }
            }
        }
        else
        {
            fail Errors.InvalidFormatError{}
        }

        pen.finishPart(ref result)
        try pen.finish(ref result)
        return result
    }

    // Paints the outline of an object. One without text becomes a picture, and any other keeps its text above it.
    mtd paintOutline(shape: *Pptx.SlideShape, outline: *const Outline, paint: *const Paint, bare: bool, description: string)
    {
        var look = StrokeLook{color: shape.line, width: shape.lineWidth, alpha: shape.lineAlpha}
        look.round = paint.roundedJoin != .Off
        look.cap   = paint.lineCap == "butt" ? String{} : paint.lineCap
        if not look.color.isEmpty()
        {
            discard .completeStroke(shape, ref look, paint, outline.open)
        }

        let size = Math.Vector2{shape.bounds.width, shape.bounds.height}
        var fill = OutlinePaint{fill: shape.fill, fillAlpha: shape.fillAlpha}
        if paint.fillEnabled == .On and paint.fillGradient and not outline.open
        {
            fill.gradient = .styles.gradientSvg(paint.gradientName.toString(), size)
            if fill.gradient.isEmpty()
            {
                // The other forms of gradient show their middle color.
                fill.fill         = .styles.gradientColor(paint.gradientName.toString())
                shape.unsupported = true
            }
        }
        else if paint.fillEnabled == .On and paint.fillHatch and not outline.open
        {
            shape.unsupported = true
        }

        shape.fillGradient.clear()
        shape.fillLayers.clear()
        shape.fill.clear()
        shape.line.clear()
        shape.connector     = false
        shape.connectorLine = false
        let image = outline.image(ref look, ref fill, size, bare ? description.count ? description : Pptx.texts().ui_ImageDescription : "", layered: not bare)
        if image.html.isEmpty()
        {
            if bare
            {
                shape.html = shape.unsupported ? texts().ui_ObjectOmitted : ""
            }

            return
        }

        if bare
        {
            shape.picture     = true
            shape.html        = image.html
            shape.pathPadding = image.padding
            return
        }

        shape.fillLayers = image.html
        if outline.hasTextArea
        {
            shape.textBox    = outline.textArea
            shape.hasTextBox = true
        }
    }

    // Draws a dashed, marked or translucent stroke as an SVG, which a CSS border cannot be. A line becomes
    // a picture of its own, and a plain rectangle or an ellipse keeps its fill and text under an
    // overlay. Any other outline keeps a CSS border, which can only be translucent.
    mtd decorateStroke(shape: *Pptx.SlideShape, paint: *const Paint, lineEnds: [2] Math.Vector2, bare: bool)
    {
        var look = StrokeLook{color: shape.line, width: shape.lineWidth, alpha: shape.lineAlpha}
        look.round = paint.roundedJoin == .On and not shape.connectorLine
        look.cap   = paint.lineCap == "butt" ? String{} : paint.lineCap
        if not .completeStroke(shape, ref look, paint, shape.connectorLine)
        {
            return
        }

        // A CSS border lies inside the box, where a wide stroke would hide what a centered one shows.
        let wide = shape.lineWidth >= 3 and not shape.connector
        if not look.decorated() and not wide
        {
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
        var token: Package.Token
        var depth            = 0_u64
        var skip             = Swag.U64.Max
        var shapeAt          = Swag.U64.Max
        var shapeDepth       = Swag.U64.Max
        var masterPageNumber = false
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

                            // Impress and Draw ignore the transform and the bounds of a group: its children have absolute
                            // coordinates and a transform of their own.
                            if not layer.visible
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
                    let shape = try .shape(source[shapeAt until scan.offset], masterPageNumber)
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

                reader.preserveFittedCanvas(ref page, knownPageSize, positionedDrawing: true)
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
