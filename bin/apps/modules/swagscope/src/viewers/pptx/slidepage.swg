#global internal
#global namespace Viewers.Pptx

using Core

// One slide and its safely decoded objects, before viewport fitting.
struct SlidePage
{
    shapes:                      Array!{SlideShape}
    notesHtml:                   String
    title:                       String
    background:                  String
    backgroundHtml:              String
    themeBackgroundHtml:         SharedBytes
    hidden:                      bool
    simplified:                  bool
    fittedWithOmissions:         bool
    omittedImages:               u64
    bodyParagraphStyles:         SlideParagraphStyles
    showMasterShapes:            bool = true
    private inheritedShapeCount: u64
    private groupOmissions:      bool
    private unplacedGroup:       bool
    private hasBackground:       bool
    private backgroundRefIndex:  u64
    private backgroundRef:       String
}

impl SlidePage
{
    func parse(source: string, theme: *const SlideTheme, images: maybe *Package.ImageCatalog = null, pageWidth = 960.0, charts: [..] const SlideChart = [], tableStyles: string = "")->SlidePage fail
    {
        var result:    #returntype
        var scan                      = Package.Scanner.create(source)
        var token:     Package.Token
        var shapeStart                = Swag.U64.Max
        var groupStart                = Swag.U64.Max
        var shapeName: String
        var groupName: String
        var groupDepth                = 0_u32
        var inBackground              = false
        var backgroundRefStart        = Swag.U64.Max
        var inBodyStyle               = false
        var inBodyParagraphProperties = false
        var inBulletColor             = false
        var bodyParagraphStyleLevel   = 0_u32
        var insideAlternateContent    = false
        var skippingAlternateChoice   = false
        var alternateChoiceDepth      = 0_u32
        while true
        {
            let at = scan.offset
            if not scan.next(ref token)
            {
                break
            }

            if skippingAlternateChoice
            {
                if token.kind == .Start and not token.empty
                {
                    alternateChoiceDepth += 1
                }
                else if token.kind == .End
                {
                    alternateChoiceDepth -= 1
                    if not alternateChoiceDepth
                    {
                        skippingAlternateChoice = false
                    }
                }

                continue
            }

            if token.kind == .Start and token.isElement("AlternateContent")
            {
                insideAlternateContent = not token.empty
            }

            if insideAlternateContent and
               token.kind == .Start and
               token.isElement("Choice") and
               not token.empty
            {
                // This viewer does not implement optional extension namespaces; use their Fallback branch.
                skippingAlternateChoice = true
                alternateChoiceDepth    = 1
                continue
            }

            if token.kind == .End and token.isElement("AlternateContent")
            {
                insideAlternateContent = false
            }

            if token.kind == .Start
            {
                if token.isElement("bodyStyle")
                {
                    inBodyStyle = not token.empty
                }
                else if inBodyStyle and (token.isElement("lvl1pPr") or token.isElement("lvl2pPr"))
                {
                    inBodyParagraphProperties = not token.empty
                    bodyParagraphStyleLevel   = token.isElement("lvl1pPr") ? 0 : 1
                    let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                    if let marginLeft = token.attribute("marL")
                    {
                        style.marginLeft    = catch StrConv.toU64(marginLeft) orelse 0
                        style.hasMarginLeft = true
                    }

                    if let indent = token.attribute("indent")
                    {
                        style.indent    = catch StrConv.toS64(indent) orelse 0
                        style.hasIndent = true
                    }
                }
                else if inBodyParagraphProperties and token.isElement("buChar")
                {
                    let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                    style.hasBulletSetting = true
                    style.bullet = String.from(token.attribute("char") orelse "")
                }
                else if inBodyParagraphProperties and token.isElement("buNone")
                {
                    let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                    style.hasBulletSetting = true
                    style.bullet.clear()
                }
                else if inBodyParagraphProperties and token.isElement("buFont")
                {
                    let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                    style.bulletFont    = String.from(token.attribute("typeface") orelse "")
                    style.hasBulletFont = true
                }
                else if inBodyParagraphProperties and token.isElement("buSzPct")
                {
                    let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                    style.bulletSizePercent    = catch StrConv.toU32(token.attribute("val") orelse "") orelse 0
                    style.hasBulletSizePercent = true
                }
                else if inBodyParagraphProperties and token.isElement("buClr")
                {
                    inBulletColor = not token.empty
                }
                else if inBulletColor and (token.isElement("srgbClr") or token.isElement("schemeClr"))
                {
                    let value = token.attribute("val") orelse ""
                    let color = token.isElement("schemeClr") ? theme.color(value) : String.from(value)
                    if Package.isRgbHex(color)
                    {
                        let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                        style.bulletColor    = color
                        style.hasBulletColor = true
                    }
                }
                else if inBodyParagraphProperties and token.isElement("defRPr")
                {
                    if let size = token.attribute("sz")
                    {
                        let style = result.bodyParagraphStyles.forLevel(bodyParagraphStyleLevel)
                        style.fontSize    = catch StrConv.toU32(size) orelse 0
                        style.hasFontSize = style.fontSize > 0
                    }
                }

                if token.isElement("sld") or token.isElement("sldLayout")
                {
                    result.showMasterShapes = token.attribute("showMasterSp") != "0" and token.attribute("showMasterSp") != "false"
                    result.hidden = token.isElement("sld") and (token.attribute("show") == "0" or token.attribute("show") == "false")
                }

                if token.isElement("grpSp")
                {
                    if groupStart == Swag.U64.Max
                    {
                        groupStart = at
                        groupName  = token.name
                    }

                    groupDepth += 1
                }

                if groupStart == Swag.U64.Max and
                   shapeStart == Swag.U64.Max and
                   (token.isElement("sp") or
                    token.isElement("pic") or
                    token.isElement("cxnSp") or
                    token.isElement("graphicFrame"))
                {
                    shapeStart = at
                    shapeName  = token.name
                }

                if token.isElement("bgPr")
                {
                    result.hasBackground = true
                    inBackground         = not token.empty
                }
                else if token.isElement("bgRef")
                {
                    result.hasBackground      = true
                    result.backgroundRefIndex = catch StrConv.toU64(token.attribute("idx") orelse "") orelse 0
                    if not token.empty
                    {
                        backgroundRefStart = at
                    }
                }
                else if inBackground and (token.isElement("srgbClr") or token.isElement("schemeClr"))
                {
                    let value = token.attribute("val") orelse ""
                    let color = token.isElement("schemeClr") ? theme.color(value) : String.from(value)
                    if Package.isRgbHex(color)
                    {
                        result.background = color
                    }
                }
            }

            if token.kind == .End and token.isElement("bgPr")
            {
                inBackground = false
            }
            else if token.kind == .End and token.isElement("bgRef") and backgroundRefStart != Swag.U64.Max
            {
                if scan.offset - backgroundRefStart <= 4096
                {
                    result.backgroundRef = source[backgroundRefStart until scan.offset]
                }

                backgroundRefStart = Swag.U64.Max
            }
            else if token.kind == .End and (token.isElement("lvl1pPr") or token.isElement("lvl2pPr"))
            {
                inBodyParagraphProperties = false
            }
            else if token.kind == .End and token.isElement("buClr")
            {
                inBulletColor = false
            }
            else if token.kind == .End and token.isElement("bodyStyle")
            {
                inBodyStyle = false
            }

            if groupStart != Swag.U64.Max and
               token.name == groupName and
               (token.kind == .End or token.empty)
            {
                groupDepth -= 1
                if groupDepth == 0
                {
                    let group = try SlideGroup.parse(source[groupStart until scan.offset], theme, images, pageWidth)
                    result.simplified     = result.simplified or not group.supported
                    result.groupOmissions = result.groupOmissions or (group.placementSupported and not group.supported)
                    result.unplacedGroup  = result.unplacedGroup or not group.placementSupported
                    for shape in group.shapes
                    {
                        result.omittedImages += shape.omittedImages
                    }

                    for ref groupShape in group.shapes
                    {
                        if images
                        {
                            groupShape.bakePicture(images)
                        }

                        groupShape.bakeCallout()
                    }

                    result.shapes.add(group.shapes.toSlice())
                    if result.shapes.count > 2048
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }

                    groupStart = Swag.U64.Max
                    groupName.clear()
                }
            }

            if shapeStart != Swag.U64.Max and
               token.name == shapeName and
               (token.kind == .End or token.empty)
            {
                let shapeSource = source[shapeStart until scan.offset]
                var shape       = try SlideShape.parse(shapeSource, theme, images, pageWidth)
                if token.isElement("graphicFrame")
                {
                    if let chart = findSlideChart(charts, shapeSource)
                    {
                        let frameWidth  = shape.positioned ? cast(f64, shape.bounds.width) : 640.0
                        let frameHeight = shape.positioned ? cast(f64, shape.bounds.height) : 360.0
                        let markup      = try chart.render(frameWidth, frameHeight, cast(f64, pageWidth), theme)
                        shape.html            = markup.html.toString()
                        shape.readingTextHtml = markup.reading.toString()
                        shape.plainText       = markup.plainText.toString()
                    }
                    else
                    {
                        let table = try SlideTable.parse(shapeSource, theme, pageWidth, tableStyles, images)
                        if not table.html.isEmpty()
                        {
                            shape.html            = table.html.toString()
                            shape.readingTextHtml = table.readingHtml.toString()
                            shape.plainText       = table.plainText.toString()
                            result.simplified     = result.simplified or table.requiresSimplified
                            result.omittedImages  += table.omittedImages
                        }
                        else
                        {
                            result.simplified = true
                        }
                    }
                }

                if not shape.hidden
                {
                    result.simplified = result.simplified or
                                        (shape.unsupported and (shape.positioned or not shape.html.isEmpty()))
                    result.omittedImages += shape.omittedImages
                    if images
                    {
                        shape.bakePicture(images)
                    }

                    shape.bakeCallout()

                    result.shapes.add(shape)
                    if result.shapes.count > 2048
                    {
                        fail Errors.OverflowError{texts().err_TooLarge}
                    }
                }

                shapeStart = Swag.U64.Max
                shapeName.clear()
            }
        }

        if scan.damaged or shapeStart != Swag.U64.Max or groupStart != Swag.U64.Max
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        result.updateFittedWithOmissions()
        return result
    }

    // Resolves inherited placeholder bounds without copying a layout's sample text into the slide.
    func load(parts: *const Package.PartReader, path: string, pageWidth: f32, backgroundCache: maybe *ThemeBackgroundCache = null)->SlidePage fail
    {
        let relations  = try parts.relationships(path)
        let layoutPath = Package.relationshipPath(relations.toSlice(), "/slideLayout")
        var layoutSource: String
        var masterSource: String
        var masterPath:   String
        var themePath:    String
        var themeSource:  String
        var theme      = SlideTheme.defaults()
        if not layoutPath.isEmpty()
        {
            layoutSource = try parts.text(layoutPath, required: false)
            let layoutRelations = try parts.relationships(layoutPath)
            masterPath = Package.relationshipPath(layoutRelations.toSlice(), "/slideMaster")
            if not masterPath.isEmpty()
            {
                masterSource = try parts.text(masterPath, required: false)
                theme.read(masterSource)
                let masterRelations = try parts.relationships(masterPath)
                themePath = Package.relationshipPath(masterRelations.toSlice(), "/theme")
                if not themePath.isEmpty()
                {
                    themeSource = try parts.text(themePath, required: false)
                    theme.read(themeSource)
                }
            }
        }

        func imageCatalog(parts: *const Package.PartReader, path: string)->Package.ImageCatalog fail
        {
            let directory = Package.parentPath(path)
            let relations = Format.toString("%/_rels/%.rels", directory, Path.fileName(path) orelse "")
            return try Package.ImageCatalog.load(parts.fileName,
                                                 parts.archive,
                                                 directory,
                                                 relations,
                                                 parts.invalidMessage,
                                                 parts.tooLargeMessage)
        }

        var masterImages        = try imageCatalog(parts, masterPath)
        var layoutImages        = try imageCatalog(parts, layoutPath)
        var master              = try SlidePage.parse(masterSource, ref theme, ref masterImages, pageWidth)
        var layout              = try SlidePage.parse(layoutSource, ref theme, ref layoutImages, pageWidth)
        var bodyParagraphStyles = master.bodyParagraphStyles
        for ref shape in layout.shapes
        {
            if let parent = shape.placeholderIn(master.shapes.toSlice())
            {
                shape.inherit(parent)
            }

            if shape.placeholderKind == "obj" and shape.placeholderIndex == 1
            {
                bodyParagraphStyles.merge(ref shape.paragraphStyles)
            }
        }

        let source      = try parts.text(path)
        let tableStyles = try parts.text("ppt/tableStyles.xml", required: false)
        theme.read(layoutSource)
        theme.read(source)
        let charts    = try chartsForSlide(source, parts, path, ref theme)
        var images    = try imageCatalog(parts, path)
        var result    = try SlidePage.parse(source, ref theme, ref images, pageWidth, charts.toSlice(), tableStyles)
        let notesPath = Package.relationshipPath(relations.toSlice(), "/notesSlide")
        if not notesPath.isEmpty()
        {
            result.notesHtml = try readSpeakerNotes(try parts.text(notesPath), ref theme)
        }

        if not result.hasBackground
        {
            let inherited = layout.hasBackground ? ref layout : ref master
            result.background         = inherited.background
            result.backgroundRefIndex = inherited.backgroundRefIndex
            result.backgroundRef      = inherited.backgroundRef
        }

        var backgroundOmitted = false
        if result.backgroundRefIndex and result.backgroundRefIndex != 1000
        {
            var localCache: ThemeBackgroundCache
            let cache = backgroundCache orelse ref localCache
            let input = theme.transformedColor(result.backgroundRef, linearTintShade: true)
            let fill  = cache.resolve(parts, themePath, themeSource, result.backgroundRefIndex, input, ref theme)
            result.background = fill.color
            result.themeBackgroundHtml = fill.picture
            backgroundOmitted = fill.color.isEmpty() and not fill.picture.toSlice().count
        }

        if result.background.isEmpty()
        {
            result.background = theme.color("bg1")
        }

        for ref shape in result.shapes
        {
            if let parent = shape.placeholderIn(layout.shapes.toSlice())
            {
                shape.inherit(parent)
            }

            if let parent = shape.placeholderIn(master.shapes.toSlice())
            {
                shape.inherit(parent)
            }

            if not shape.fontSize
            {
                shape.fontSize = shape.isTitle() ? theme.titleSize : theme.bodySize
            }

            shape.applyMasterTextStyle(ref theme)
            if shape.textColor.isEmpty()
            {
                shape.textColor = theme.color("tx1")
            }

            // The shape's own list style wins over what its layout and master give the body placeholder.
            var shapeStyles: SlideParagraphStyles
            if shape.placeholderKind == "obj" and shape.placeholderIndex == 1
            {
                shapeStyles = bodyParagraphStyles
            }

            shapeStyles.merge(ref shape.paragraphStyles)
            shape.applyParagraphStyles(ref shapeStyles, pageWidth, ref theme)

            if (not shape.positioned and not shape.html.isEmpty()) or
               (shape.unsupported and (shape.positioned or not shape.html.isEmpty()))
            {
                result.simplified = true
            }
        }

        let showMasterShapes = result.showMasterShapes and layout.showMasterShapes
        let slideSimplified  = result.simplified
        result.simplified = result.simplified or
                            backgroundOmitted or
                            layout.simplified or
                            (master.simplified and showMasterShapes)

        // Static master/layout shapes form the back of the slide; placeholder sample text does not.
        var inherited: Array!{SlideShape}
        for shape in master.shapes where not shape.placeholder and showMasterShapes
        {
            inherited.add(shape)
        }

        for shape in layout.shapes where not shape.placeholder
        {
            inherited.add(shape)
        }

        for ref shape in inherited
        {
            result.omittedImages += shape.omittedImages
            if not shape.fontSize
            {
                shape.fontSize = theme.otherSize
            }

            if shape.textColor.isEmpty()
            {
                shape.textColor = theme.color("tx1")
            }

            shape.applyParagraphStyles(null, pageWidth, ref theme)

            if (not shape.positioned and not shape.html.isEmpty()) or
               (shape.unsupported and (shape.positioned or not shape.html.isEmpty()))
            {
                result.simplified = true
            }

            if shape.unsupported and shape.html.isEmpty()
            {
                shape.positioned = false
            }
        }

        if result.groupOmissions
        {
            result.updateFittedWithOmissions()
        }
        else
        {
            result.fittedWithOmissions = result.simplified and not slideSimplified
        }

        result.inheritedShapeCount = inherited.count
        result.shapes.insertAt(0, inherited.toSlice())
        if result.shapes.count > 2048
        {
            fail Errors.OverflowError{texts().err_TooLarge}
        }

        for shape in result.shapes where not shape.plainText.isEmpty()
        {
            if result.title.isEmpty() or shape.isTitle()
            {
                result.title = shape.plainText
                result.title.trim()
                let end = Utf8.indexOf(result.title, '\n'_rune)
                if end != Swag.U64.Max
                {
                    result.title = result.title.toString()[0 until end]
                }
            }

            if shape.isTitle()
            {
                break
            }
        }

        return result
    }

    mtd const readingHtml()->String
    {
        var result: #returntype

        for shape, index in .shapes
        {
            // Empty paragraphs in inherited artwork should not precede the slide's content in reading view.
            if index < .inheritedShapeCount and
               not shape.picture and
               not Latin1.trim(shape.plainText).count
            {
                continue
            }

            // Author colors and canvas-relative font sizes belong to the slide, not the text view.
            let source = shape.readingTextHtml.isEmpty() ? shape.html.toString() : shape.readingTextHtml.toString()
            var at     = 0_u64
            while at < source.count
            {
                let span = Utf8.indexOf(source[at to], "<span style=")
                if span == Swag.U64.Max
                {
                    result += source[at to]
                    break
                }

                result += source[at until at + span]
                at     += span
                let end = Utf8.indexOf(source[at to], '>'_rune)
                if end == Swag.U64.Max
                {
                    break
                }

                at += end + 1
            }
        }

        result.replace("</span>", "")

        // Paragraph spacing is part of the canvas; the text view spaces its own paragraphs.
        for name in ["padding-top:", "padding-bottom:", "line-height:"]
        {
            var at = 0_u64
            while at < result.count
            {
                let source = result.toString()
                let found  = Utf8.indexOf(source[at to], name)
                if found == Swag.U64.Max
                {
                    break
                }

                let end = Utf8.indexOf(source[at + found to], ';'_rune)
                if end == Swag.U64.Max
                {
                    break
                }

                var next: String
                next   += source[0 until at + found]
                next   += source[at + found + end + 1 to]
                result = next
                at     += found
            }
        }

        return result
    }

    // Keep fitted geometry when the unreadable artwork does not prevent positioning readable content.
    private mtd updateFittedWithOmissions()
    {
        .fittedWithOmissions = false
        if not .groupOmissions or .unplacedGroup
        {
            return
        }

        for shape in .shapes where not shape.positioned and
                                   (shape.picture or Latin1.trim(shape.plainText).count)
        {
            return
        }

        .fittedWithOmissions = true
    }

    // Missing artwork does not displace supported slide content.
    mtd const usesFittedCanvas()->bool => not .simplified or .fittedWithOmissions

    // Percent geometry and viewport-relative type scale together as the canvas is fitted.
    mtd const canvasHtml(width, height: f32)->String
    {
        if not .usesFittedCanvas()
        {
            var result: String = "<html><body>"
            result += .readingHtml()
            result += "</body></html>"
            return result
        }

        var result: String = "<html><head><style>"
        result += "html,body{margin:0;padding:0;width:100vw;height:100vh;overflow:hidden}"
        result += Format.toString("p{margin:0;line-height:var(--swag-line-height,%{f4})}", SlideLineHeight)
        result += "</style></head>"
        result += Format.toString("<body style=\"background-color:#%;color:#000000\">", .background)
        result += .backgroundHtml.toString()
        result += cast(string, .themeBackgroundHtml.toSlice())
        for shape in .shapes where shape.positioned
        {
            if shape.pathStroke
            {
                result += shape.connectorHtml(width, height)
                continue
            }

            var bounds = shape.bounds
            if shape.pathPadding
            {
                bounds.x      -= shape.pathPadding
                bounds.y      -= shape.pathPadding
                bounds.width  += 2 * shape.pathPadding
                bounds.height += 2 * shape.pathPadding
            }

            let horizontalBrace = shape.rightBrace and
                                  (shape.rotation == 90 or
                                   shape.rotation == 270 or
                                   shape.rotation == -90 or
                                   shape.rotation == -270)
            let rotation    = horizontalBrace ? 0.0_f32 : shape.rotation
            let polygonFlip = (shape.triangle or shape.flowChartExtract) and
                              shape.flipVertical and
                              not rotation and
                              not Latin1.trim(shape.plainText).count
            let flipVertical = shape.flipVertical and not polygonFlip
            if horizontalBrace
            {
                bounds = Math.Rectangle{shape.bounds.x + (shape.bounds.width - shape.bounds.height) * 0.5,
                                        shape.bounds.y + (shape.bounds.height - shape.bounds.width) * 0.5,
                                        shape.bounds.height,
                                        shape.bounds.width}
            }

            result += Format.toString("<div style=\"position:absolute;box-sizing:border-box;left:%{f4}%%;top:%{f4}%%;width:%{f4}%%;height:%{f4}%%;",
                                      bounds.x / width * 100,
                                      bounds.y / height * 100,
                                      bounds.width / width * 100,
                                      bounds.height / height * 100)
            let fontPixels = cast(f32, Math.clamp(shape.fontSize, 100_u32, 40000)) * cast(f32, shape.fontScale) / 100_000 / 100 * 96 / 72
            result += Format.toString("font-size:%{f4}vw;color:#%;", fontPixels / width * 100, shape.textColor)
            if shape.textBold
            {
                result += "font-weight:700;"
            }

            if shape.textItalic
            {
                result += "font-style:italic;"
            }

            if shape.lineSpacingReductionSet and shape.lineSpacingReduction
            {
                let lineHeight = SlideLineHeight * (1.0_f32 - cast(f32, shape.lineSpacingReduction) / 100_000)
                result += Format.toString("--swag-line-height:%{f4};", lineHeight)
            }

            if shape.textAlign.count
            {
                let alignment = shape.textAlign == "start" ? "left" : shape.textAlign == "end" ? "right" : shape.textAlign
                result += Format.toString("text-align:%;", alignment)
            }

            if not shape.picture and
               not shape.connector and
               not shape.lineShape and
               not shape.plainText.isEmpty()
            {
                let inset = shape.inset
                result += Format.toString("padding:%{f4}vw %{f4}vw %{f4}vw %{f4}vw;",
                                          inset.y / width * 100,
                                          inset.z / width * 100,
                                          inset.w / width * 100,
                                          inset.x / width * 100)
                if shape.noWrap
                {
                    result += "white-space:pre;overflow:hidden;"
                }
            }

            if not shape.fill.isEmpty() and not (shape.wedgeRectCallout and not shape.calloutImage.isEmpty())
            {
                result += Format.toString("background-color:%;", alphaColor(shape.fill.toString(), shape.fillAlpha))
            }

            if not shape.fillGradient.isEmpty() and not (shape.wedgeRectCallout and not shape.calloutImage.isEmpty())
            {
                result += Format.toString("background:%;", shape.fillGradient)
            }

            if shape.connector or shape.lineShape
            {
                if not shape.line.isEmpty()
                {
                    if shape.bounds.width > 0 and shape.bounds.height > 0
                    {
                        let diagonal = Math.sqrt(shape.bounds.width * shape.bounds.width + shape.bounds.height * shape.bounds.height)
                        let halfLine = shape.lineWidth * 0.5
                        let xInset   = shape.bounds.height / diagonal * halfLine / shape.bounds.width * 100
                        let yInset   = shape.bounds.width / diagonal * halfLine / shape.bounds.height * 100
                        if shape.connectorReverse
                        {
                            result += Format.toString("background-color:%;clip-path:polygon(%{f2}%% %{f2}%%,%{f2}%% %{f2}%%,%{f2}%% %{f2}%%,%{f2}%% %{f2}%%);",
                                                      alphaColor(shape.line.toString(), shape.lineAlpha),
                                                      xInset,
                                                      100 + yInset,
                                                      100 + xInset,
                                                      yInset,
                                                      100 - xInset,
                                                      -yInset,
                                                      -xInset,
                                                      100 - yInset)
                        }
                        else
                        {
                            result += Format.toString("background-color:%;clip-path:polygon(%{f2}%% %{f2}%%,%{f2}%% %{f2}%%,%{f2}%% %{f2}%%,%{f2}%% %{f2}%%);",
                                                      alphaColor(shape.line.toString(), shape.lineAlpha),
                                                      -xInset,
                                                      yInset,
                                                      100 - xInset,
                                                      100 + yInset,
                                                      100 + xInset,
                                                      100 - yInset,
                                                      xInset,
                                                      -yInset)
                        }
                    }
                    else if shape.bounds.height == 0
                    {
                        result += Format.toString("border-top:%{f4}vw % %;", shape.lineWidth / width * 100, shape.lineStyle, alphaColor(shape.line.toString(), shape.lineAlpha))
                    }
                    else
                    {
                        result += Format.toString("border-left:%{f4}vw % %;", shape.lineWidth / width * 100, shape.lineStyle, alphaColor(shape.line.toString(), shape.lineAlpha))
                    }
                }
            }
            else if not shape.line.isEmpty() and
                    not (shape.wedgeRectCallout and not shape.calloutImage.isEmpty()) and
                    not shape.rightBrace
            {
                result += Format.toString("border:%{f4}vw % %;", shape.lineWidth / width * 100, shape.lineStyle, alphaColor(shape.line.toString(), shape.lineAlpha))
            }

            if shape.ellipse
            {
                result += "border-radius:50%;"
                result += "clip-path:polygon(50.00% 0.00%,56.53% 0.43%,62.94% 1.70%,69.13% 3.81%,75.00% 6.70%,80.44% 10.33%,85.36% 14.64%,89.67% 19.56%,93.30% 25.00%,96.19% 30.87%,98.30% 37.06%,99.57% 43.47%,100.00% 50.00%,99.57% 56.53%,98.30% 62.94%,96.19% 69.13%,93.30% 75.00%,89.67% 80.44%,85.36% 85.36%,80.44% 89.67%,75.00% 93.30%,69.13% 96.19%,62.94% 98.30%,56.53% 99.57%,50.00% 100.00%,43.47% 99.57%,37.06% 98.30%,30.87% 96.19%,25.00% 93.30%,19.56% 89.67%,14.64% 85.36%,10.33% 80.44%,6.70% 75.00%,3.81% 69.13%,1.70% 62.94%,0.43% 56.53%,0.00% 50.00%,0.43% 43.47%,1.70% 37.06%,3.81% 30.87%,6.70% 25.00%,10.33% 19.56%,14.64% 14.64%,19.56% 10.33%,25.00% 6.70%,30.87% 3.81%,37.06% 1.70%,43.47% 0.43%);"
            }
            else if shape.roundFull
            {
                result += Format.toString("border-radius:%{f4}vw;", bounds.height / width * 16.67)
            }
            else if shape.round
            {
                result += Format.toString("border-radius:%{f4}vw;", Math.min(bounds.width, bounds.height) / width * 16.67)
            }

            if shape.diamond
            {
                result += "clip-path:polygon(50% 0,100% 50%,50% 100%,0 50%);"
            }
            else if shape.triangle or shape.flowChartExtract
            {
                result += shape.flowChartExtract != polygonFlip ?
                          "clip-path:polygon(0 0,100% 0,50% 100%);" :
                          "clip-path:polygon(50% 0,100% 100%,0 100%);"
            }
            else if shape.rightArrow
            {
                result += "clip-path:polygon(0 20%,68% 20%,68% 0,100% 50%,68% 100%,68% 80%,0 80%);"
            }
            else if shape.star5
            {
                result += "clip-path:polygon(50% 0,61% 35%,98% 35%,68% 57%,79% 91%,50% 70%,21% 91%,32% 57%,2% 35%,39% 35%);"
            }
            else if shape.star4
            {
                result += "clip-path:polygon(50% 0,62% 38%,100% 50%,62% 62%,50% 100%,38% 62%,0 50%,38% 38%);"
            }
            else if shape.octagon
            {
                result += "clip-path:polygon(29.3% 0,70.7% 0,100% 29.3%,100% 70.7%,70.7% 100%,29.3% 100%,0 70.7%,0 29.3%);"
            }
            else if shape.rightBrace and not shape.line.isEmpty()
            {
                result += Format.toString("background-color:#%;", shape.line)
                if horizontalBrace
                {
                    result += "clip-path:polygon(0 100%,4% 86%,17% 77%,32% 69%,43% 56%,47% 17%,53% 17%,57% 56%,68% 69%,83% 77%,96% 86%,100% 100%,92% 90%,80% 84%,65% 76%,55% 65%,51% 43%,49% 43%,45% 65%,35% 76%,20% 84%,8% 90%);"
                }
                else
                {
                    result += "clip-path:polygon(100% 0,86% 4%,77% 17%,69% 32%,56% 43%,17% 47%,17% 53%,56% 57%,69% 68%,77% 83%,86% 96%,100% 100%,90% 92%,84% 80%,76% 65%,65% 55%,43% 51%,43% 49%,65% 45%,76% 35%,84% 20%,90% 8%);"
                }
            }
            else if shape.clipPolygon.count
            {
                result += Format.toString("clip-path:polygon(%);", shape.clipPolygon)
            }

            if not shape.connector and (rotation or shape.flipHorizontal or flipVertical)
            {
                result += "transform:"
                if rotation
                {
                    result += Format.toString("rotate(%{f2}deg) ", rotation)
                }

                if shape.flipHorizontal
                {
                    result += "scaleX(-1) "
                }

                if flipVertical
                {
                    result += "scaleY(-1) "
                }

                result += ";transform-origin:center;"
            }

            if shape.centered
            {
                result += "display:flex;flex-direction:column;justify-content:center;"
            }
            else if shape.bottomed
            {
                result += "display:flex;flex-direction:column;justify-content:flex-end;"
            }

            if not shape.connector and (rotation or shape.flipHorizontal or flipVertical)
            {
                var transform: String
                if rotation
                {
                    transform = Format.toString("rotate(%{f4}deg)", rotation)
                }

                if shape.flipHorizontal
                {
                    if not transform.isEmpty()
                    {
                        transform += " "
                    }

                    transform += "scaleX(-1)"
                }

                if flipVertical
                {
                    if not transform.isEmpty()
                    {
                        transform += " "
                    }

                    transform += "scaleY(-1)"
                }

                result += Format.toString("transform-origin:50%% 50%%;transform:%;", transform)
            }

            result += "\">"
            result += shape.fillLayers
            if not shape.fillImage.isEmpty()
            {
                result += Format.toString("<img alt=\"\" style=\"position:absolute;left:0;top:0;width:%{f4}vw;height:%{f4}vh;max-width:none\" src=\"data:image/png;base64,%\">",
                                          bounds.width / width * 100,
                                          bounds.height / height * 100,
                                          shape.fillImage)
            }

            result += shape.strokeHtml
            if (shape.connector or shape.lineShape) and not shape.line.isEmpty()
            {
                let angle = Math.toDegrees(Math.atan2(shape.bounds.height, shape.bounds.width))
                if shape.connectorReverse
                {
                    if shape.lineHead
                    {
                        result += Format.toString("<span style=\"position:absolute;right:0;top:0;width:0.6vw;height:0.6vw;background:#%;clip-path:polygon(100%% 50%%,0 0,0 100%%);transform:translate(50%%,-50%%) rotate(%{f2}deg)\"></span>",
                                                  shape.line,
                                                  360 - angle)
                    }

                    if shape.lineTail
                    {
                        result += Format.toString("<span style=\"position:absolute;left:0;bottom:0;width:0.6vw;height:0.6vw;background:#%;clip-path:polygon(100%% 50%%,0 0,0 100%%);transform:translate(-50%%,50%%) rotate(%{f2}deg)\"></span>",
                                                  shape.line,
                                                  180 - angle)
                    }
                }
                else
                {
                    if shape.lineHead
                    {
                        result += Format.toString("<span style=\"position:absolute;left:0;top:0;width:0.6vw;height:0.6vw;background:#%;clip-path:polygon(100%% 50%%,0 0,0 100%%);transform:translate(-50%%,-50%%) rotate(%{f2}deg)\"></span>",
                                                  shape.line,
                                                  180 + angle)
                    }

                    if shape.lineTail
                    {
                        result += Format.toString("<span style=\"position:absolute;right:0;bottom:0;width:0.6vw;height:0.6vw;background:#%;clip-path:polygon(100%% 50%%,0 0,0 100%%);transform:translate(50%%,50%%) rotate(%{f2}deg)\"></span>",
                                                  shape.line,
                                                  angle)
                    }
                }
            }

            if shape.wedgeRectCallout and not shape.calloutImage.isEmpty()
            {
                // The body and its pointer lie in one bitmap, which may reach beyond the box.
                result += Format.toString("<img alt=\"\" style=\"position:absolute;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vh;max-width:none\" src=\"data:image/png;base64,%\">",
                                          shape.calloutBounds.x / width * 100,
                                          shape.calloutBounds.y / height * 100,
                                          shape.calloutBounds.width / width * 100,
                                          shape.calloutBounds.height / height * 100,
                                          shape.calloutImage)
            }

            if shape.picture
            {
                var image = shape.html

                image.replace("<p>", "")
                image.replace("</p>", "")
                if shape.cropLeft or shape.cropTop or shape.cropRight or shape.cropBottom
                {
                    let visibleWidth  = 100_000 - shape.cropLeft - shape.cropRight
                    let visibleHeight = 100_000 - shape.cropTop - shape.cropBottom
                    let frameWidth    = bounds.width / width * 100
                    let frameHeight   = bounds.height / height * 100
                    let imageLeft     = -cast(f32, shape.cropLeft) / visibleWidth * frameWidth
                    let imageTop      = -cast(f32, shape.cropTop) / visibleHeight * frameHeight
                    let imageWidth    = frameWidth * 100_000 / visibleWidth
                    let imageHeight   = frameHeight * 100_000 / visibleHeight
                    image.replace("style=\"max-width:100%;height:auto\"",
                                  Format.toString("style=\"position:absolute;left:%{f4}vw;top:%{f4}vh;width:%{f4}vw;height:%{f4}vh;max-width:none\"",
                                                  imageLeft,
                                                  imageTop,
                                                  imageWidth,
                                                  imageHeight))
                    result += Format.toString("<div style=\"position:absolute;left:0;top:0;width:%{f4}vw;height:%{f4}vh;overflow:hidden\">%</div>",
                                              frameWidth,
                                              frameHeight,
                                              image)
                }
                else
                {
                    // Explicit viewport lengths avoid percentage image heights resolving against width.
                    image.replace("max-width:100%;height:auto",
                                  Format.toString("width:%{f4}vw;height:%{f4}vh;max-width:none", bounds.width / width * 100, bounds.height / height * 100))
                    result += image
                }
            }
            else if not shape.omissionOnly
            {
                var html = shape.html
                if not shape.fillLayers.isEmpty() or not shape.strokeHtml.isEmpty()
                {
                    // Positioned layers paint above plain text, so the text rises above them.
                    html = Format.toString("<div style=\"position:relative;z-index:1\">%</div>", html)
                }

                if shape.flipHorizontal != shape.flipVertical and
                   not shape.connector and
                   not shape.plainText.isEmpty()
                {
                    // One flip mirrors the outline only. Impress keeps the text unmirrored after a horizontal
                    // flip and turns it upside down after a vertical one, so the text is mirrored back
                    // horizontally in both cases; both flips together are already that half turn.
                    result += Format.toString("<div style=\"transform:scaleX(-1)\">%</div>", html)
                }
                else
                {
                    result += html
                }
            }

            result += "</div>"
        }

        result += "</body></html>"
        return result
    }
}
