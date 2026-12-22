#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Real slide coordinates, inherited title bounds and master decoration survive package loading.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/geometry.pptx"))
    Swag.require(deck.width == 1280 and deck.height == 720 and deck.slides.count == 2)
    let page = ref deck.slides[0]
    Swag.require(not page.simplified and page.background == "FAF7F0")
    Swag.require(page.title == "A quieter reading room")
    var titles   = 0_u32
    var pictures = 0_u32
    for shape in page.shapes
    {
        if shape.isTitle()
        {
            titles += 1
            Swag.require(shape.positioned and shape.bounds == Math.Rectangle{80, 100, 1120, 100})
            Swag.require(shape.fontSize == 3200 and shape.centered)
        }

        if shape.picture
        {
            pictures += 1
            Swag.require(shape.bounds == Math.Rectangle{770, 235, 380, 285})
        }
    }

    Swag.require(titles == 1 and pictures == 1)
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "NORTH / FIELD NOTES"))
    Swag.require(not Utf8.contains(reading, "Click to edit"))
    Swag.require(not Utf8.contains(reading, "font-size:") and not Utf8.contains(reading, "color:"))
    Swag.require(Utf8.contains(page.canvasHtml(deck.width, deck.height), "width:29.6875vw;height:39.5833vh"))
}

// PowerPoint-authored placeholder bounds and direct run styles work outside synthetic fixtures.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/poi-sample.pptx"))
    Swag.require(not deck.slides[0].simplified and not deck.slides[1].simplified)
    Swag.require(deck.slides[0].title == "Title of the first slide")
    var inheritedSubtitleColor = false
    for shape in deck.slides[0].shapes where shape.placeholderKind == "subTitle"
    {
        inheritedSubtitleColor = shape.textColor == "898989"
    }

    Swag.require(inheritedSubtitleColor)
    let canvas = deck.slides[0].canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "color:#92D050;") and Utf8.contains(canvas, "<i>"))
    Swag.require(not Utf8.contains(deck.slides[0].readingHtml(), "font-size:"))
}

// The licensed lecture deck retains its full sequence and representative slide text.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/cluster-analysis.pptx"))
    Swag.require(deck.slides.count == 95 and deck.hiddenSlides.count == 2)
    Swag.require(Utf8.contains(deck.hiddenSlides[0].title, "Problems with Selecting Initial Points"))
    Swag.require(Utf8.contains(deck.hiddenSlides[1].title, "Bisecting K-means"))
    Swag.require(Utf8.contains(deck.slides[8].title, "Notion of a Cluster"))
    Swag.require(Utf8.contains(deck.slides[8].readingHtml(), "How many clusters?"))
    var hasSerifCaption = false
    for shape in deck.slides[8].shapes where Utf8.contains(shape.plainText, "How many clusters?")
    {
        hasSerifCaption = Utf8.contains(shape.html, "font-family:'Times New Roman';") and
                          Utf8.contains(shape.html, "font-size:")
    }

    Swag.require(hasSerifCaption)
    var hasDiamond           = false
    var hasTriangle          = false
    var hasStar              = false
    var hasFourPointStar     = false
    var hasFlowchartTriangle = false
    for shape in deck.slides[9].shapes
    {
        hasDiamond           = hasDiamond or shape.diamond
        hasTriangle          = hasTriangle or shape.triangle
        hasStar              = hasStar or shape.star5
        hasFourPointStar     = hasFourPointStar or shape.star4
        hasFlowchartTriangle = hasFlowchartTriangle or shape.flowChartExtract
    }

    Swag.require(hasDiamond and hasTriangle and hasStar and hasFourPointStar and hasFlowchartTriangle)
    Swag.require(not deck.slides[9].simplified)

    let diagram = ref deck.slides[3]
    Swag.require(not diagram.simplified)
    var octagons = 0_u32
    var callouts = 0_u32
    var lines    = 0_u32
    for shape in diagram.shapes
    {
        octagons += shape.octagon ? 1 : 0
        callouts += shape.wedgeRectCallout ? 1 : 0
        lines    += shape.lineShape ? 1 : 0
    }

    Swag.require(octagons >= 20 and callouts == 2 and lines == 4)
    Swag.require(Utf8.contains(diagram.canvasHtml(deck.width, deck.height), "clip-path:polygon"))
    var hasBlankParagraphs = false
    for shape in diagram.shapes where Utf8.contains(shape.plainText, "Finding groups of objects")
    {
        hasBlankParagraphs = Utf8.contains(shape.html, "&nbsp;")
    }

    Swag.require(hasBlankParagraphs)
}

// Real slide annotation braces retain their preset geometry and theme stroke.
#test
{
    let deck       = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/chap2-data.pptx"))
    let dataMatrix = ref deck.slides[12]
    Swag.require(Utf8.contains(dataMatrix.title, "Data Matrix"))
    var braces           = 0_u32
    var horizontalBraces = 0_u32
    var autofitShapes    = 0_u32
    for shape in dataMatrix.shapes
    {
        let brace = shape.geometryKind == "rightBrace" and shape.vector and shape.geometry().paths.count == 2
        braces += brace ? 1 : 0
        horizontalBraces += brace and
                            (shape.rotation == 90 or
                             shape.rotation == 270 or
                             shape.rotation == -90 or
                             shape.rotation == -270) ? 1 : 0
        if shape.fontScaleSet and
           shape.fontScale == 92_500 and
           shape.lineSpacingReductionSet and
           shape.lineSpacingReduction == 20_000
        {
            autofitShapes += 1
        }
    }

    Swag.require(braces == 2 and horizontalBraces == 1 and autofitShapes == 1 and not dataMatrix.simplified)
    let canvas = dataMatrix.canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "font-size:2.6979vw") and Utf8.contains(canvas, "--swag-line-height:0.9600"))
    Swag.require(Utf8.contains(canvas, "src=\"data:image/svg+xml;base64,"))
}

// The licensed Euclidean-distance slide retains both native tables and reports its OLE plot.
#test
{
    let deck      = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/chap2-data.pptx"))
    let euclidean = ref deck.slides[49]
    Swag.require(Utf8.contains(euclidean.title, "Euclidean Distance"))
    var tables = 0_u32
    for shape in euclidean.shapes
    {
        tables += Utf8.contains(shape.html, "<table") ? 1 : 0
    }

    Swag.require(tables == 2 and euclidean.simplified and euclidean.omittedImages > 0)
}

// A licensed lecture slide keeps its green heading band and nested text content.
#test
{
    let deck       = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/cluster-analysis.pptx"))
    let exclusions = ref deck.slides[6]
    Swag.require(Utf8.contains(exclusions.title, "What is not Cluster Analysis"))
    Swag.require(not exclusions.simplified)
    let canvas = exclusions.canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "Supervised classification"))
    Swag.require(Utf8.contains(canvas, "Simple segmentation"))
    Swag.require(Utf8.contains(canvas, "Results of a query"))
}

// A licensed embedded diagram retains its authored DrawingML top and bottom crop.
#test
{
    let deck    = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/cluster-analysis.pptx"))
    let cropped = ref deck.slides[18]
    Swag.require(Utf8.contains(cropped.title, "Contiguous and Density-based Clusters") and not cropped.simplified)
    var pictures = 0_u32
    for shape in cropped.shapes where shape.picture
    {
        pictures += 1
        Swag.require(shape.cropTop == 25_288 and shape.cropBottom == 37_428)
        Swag.require(Utf8.contains(shape.html, "data:image/png;base64,"))
    }

    Swag.require(pictures == 1)
    let canvas = cropped.canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "overflow:hidden") and Utf8.contains(canvas, "max-width:none"))
}

// The licensed second lecture deck covers repeated tables and inert embedded OLE frames.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/chap2-data.pptx"))
    Swag.require(deck.slides.count == 66 and deck.hiddenSlides.count == 5)
    let graph = ref deck.slides[15]
    Swag.require(Utf8.contains(graph.title, "Graph Data"))
    Swag.require(Utf8.contains(graph.readingHtml(), "Generic graph and HTML Links"))
    Swag.require(Utf8.contains(graph.readingHtml(), "Object 3") and Utf8.contains(graph.readingHtml(), "Object 4"))
    Swag.require(graph.simplified and graph.omittedImages == 2)

    let distances = ref deck.slides[52]
    Swag.require(Utf8.contains(distances.title, "Minkowski"))
    var tables       = 0_u32
    var styledTables = 0_u32
    var imageTables  = 0_u32
    var sizedTables  = 0_u32
    for shape in distances.shapes where Utf8.contains(shape.html, "<table")
    {
        tables += 1
        if Utf8.contains(shape.html, "background-color:#156082") and
           Utf8.contains(shape.html, "color:#FFFFFF") and
           Utf8.contains(shape.html, "background-color:#E7E7E7")
        {
            styledTables += 1
        }

        if Utf8.contains(shape.html, "data:image/png;base64,")
        {
            imageTables += 1
        }

        if Utf8.contains(shape.html, "<colgroup><col style=\"width:")
        {
            sizedTables += 1
        }
    }

    Swag.require(tables == 4 and
                 styledTables == 4 and
                 imageTables == 3 and
                 sizedTables == 4 and
                 not distances.simplified)
}

// The licensed Noise slide keeps its cached charts visible beside the supported arrow preset.
#test
{
    let deck  = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/chap2-data.pptx"))
    let noise = ref deck.slides[23]
    Swag.require(Utf8.contains(noise.title, "Noise") and not noise.simplified)
    var arrows = 0_u32
    var blueSquareBullets = 0_u32
    for shape in noise.shapes where shape.rightArrow
    {
        arrows += 1
        Swag.require(shape.textColor == "FFFFFF")
        Swag.require(Utf8.contains(shape.html, "Noisy measurement"))
    }

    for shape in noise.shapes where Utf8.contains(shape.plainText, "Find less noisy data")
    {
        blueSquareBullets += 1
        Swag.require(Utf8.contains(shape.plainText, "▪ Find less noisy data"))
        Swag.require(Utf8.contains(shape.plainText, "▪ Sometimes we can de-noise"))
        Swag.require(not Utf8.contains(shape.html, "§"))
        Swag.require(Utf8.contains(shape.html, "<span style=\"color:#0C7B9C;\">▪</span>"))
    }

    var pictures = 0_u32
    for shape in noise.shapes where shape.picture
    {
        pictures += 1
        Swag.require(Utf8.contains(shape.html, "data:image/png;base64,"))
    }

    // The outlined arrow is drawn from its path, so its border follows the head.
    for ref shape in noise.shapes where shape.rightArrow
    {
        Swag.require(shape.vector and shape.geometry().paths[0].commands.count == 8)
    }

    Swag.require(arrows == 1 and blueSquareBullets == 1 and pictures == 2 and noise.omittedImages == 0)
}

// Navigation, outline selection and text mode keep the current slide and fit authored aspect.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/geometry.pptx"), false)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    Swag.require(view.slide == 0 and view.outline.headings.count == 2)
    let bounds = view.view!.clientRect()
    Swag.require(Math.abs(bounds.width / bounds.height - 1280.0 / 720) < 0.01)
    var next = KeyEvent{kind: .Pressed, key: .PageDown}
    Swag.require(view.hookOnChildEvent!(view.view, ref next) and view.slide == 1)
    view.turn(1)
    Swag.require(view.slide == 1 and view.slideLabel.text() == Viewer.pageReading(.Slide, 1, 2))
    view.showSlide(999)
    Swag.require(view.slide == 1)
    view.setTextMode(true)
    Swag.require(view.textMode and view.slide == 1 and view.view.documentStyle.followTheme)
    view.outline.list.selectLine(0)
    Swag.require(view.slide == 0 and view.textMode)
    view.setTextMode(false)
    Swag.require(not view.textMode and not view.view.documentStyle.followTheme)
    var modified = KeyEvent{kind: .Pressed, key: .PageDown, modifiers: .Alt}
    Swag.require(not view.hookOnChildEvent(view.view, ref modified) and view.slide == 0)
}

// Partial local transforms inherit only missing bounds; explicit no-fill wins over a parent.
#test
{
    var theme  = Pptx.SlideTheme.defaults()
    let parent = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:xfrm><a:off x="952500" y="190500"/><a:ext cx="1905000" cy="952500"/></a:xfrm><a:solidFill><a:schemeClr val="accent1"/></a:solidFill></p:spPr></p:sp>""", ref theme)
    var child  = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/></a:xfrm><a:noFill/></p:spPr></p:sp>""", ref theme)
    child.inherit(ref parent)
    Swag.require(child.positioned and child.bounds == Math.Rectangle{0, 0, 200, 100})
    Swag.require(child.fill.isEmpty() and parent.fill == "4F81BD")
    let transformed = expect Pptx.SlidePage.parse("""<p:sld><p:spTree><p:sp><p:spPr><a:xfrm rot="5400000" flipH="true"><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/></a:xfrm><a:prstGeom prst="rect"/></p:spPr></p:sp></p:spTree></p:sld>""", ref theme)
    Swag.require(not transformed.simplified and
                 transformed.shapes[0].rotation == 90 and
                 transformed.shapes[0].flipHorizontal)
    Swag.require(Utf8.contains(transformed.canvasHtml(960, 720), "rotate(90.0000deg) scaleX(-1)"))
    let oversizedRotation = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:xfrm rot="21600001"/></p:spPr></p:sp>""", ref theme)
    Swag.require(oversizedRotation.unsupported)
    let bottomAligned = expect Pptx.SlidePage.parse("""<p:sld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/></a:xfrm><a:prstGeom prst="rect"/></p:spPr><p:txBody><a:bodyPr anchor="b"/><a:lstStyle/><a:p><a:r><a:t>Bottom</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:sld>""", ref theme)
    Swag.require(bottomAligned.shapes[0].bottomed and not bottomAligned.shapes[0].centered)
    Swag.require(Utf8.contains(bottomAligned.canvasHtml(960, 720), "justify-content:flex-end;"))
}

// Text boxes that disallow wrapping keep one line per paragraph on the fitted canvas.
#test
{
    let theme = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:sp>
          <p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="476250"/></a:xfrm></p:spPr>
          <p:txBody><a:bodyPr wrap="none"/><a:p><a:r><a:t>A long line in a narrow box</a:t></a:r></a:p></p:txBody>
        </p:sp></p:spTree></p:sld>
        """, ref theme, ref images)
    Swag.require(Utf8.contains(page.canvasHtml(960, 720), "white-space:pre;overflow:hidden;"))
    Swag.require(Utf8.contains(page.readingHtml(), "A long line in a narrow box"))

    var local = expect Pptx.SlideShape.parse("""
        <p:sp><p:txBody><a:bodyPr wrap="square"/></p:txBody></p:sp>
        """, ref theme)
    local.inherit(ref page.shapes[0])
    Swag.require(not local.noWrap)
}

// DrawingML tint and shade interpolate in linear RGB; a translucent shape blends with the slide beneath it.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    Swag.require(theme.transformColor("000000", 50_000, true) == "BCBCBC")
    Swag.require(theme.transformColor("FFFFFF", 50_000, false) == "BCBCBC")
    Swag.require(theme.transformColor("FF0000", 100_000, true) == "FF0000" and theme.transformColor("FF0000", 0, true) == "FFFFFF")
    let tinted = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:solidFill><a:srgbClr val="204060"><a:tint val="50000"/></a:srgbClr></a:solidFill></p:spPr></p:sp>""", ref theme)
    Swag.require(tinted.fill == "BDC0C5")
    let alpha = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:solidFill><a:srgbClr val="204060"><a:alpha val="50000"/></a:srgbClr></a:solidFill></p:spPr></p:sp>""", ref theme)
    Swag.require(alpha.fill == "204060" and alpha.fillAlpha == 0.5)
    let mostlyOpaque = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:solidFill><a:srgbClr val="204060"><a:alpha val="80000"/></a:srgbClr></a:solidFill></p:spPr></p:sp>""", ref theme)
    Swag.require(mostlyOpaque.fill == "204060" and Math.abs(mostlyOpaque.fillAlpha - 0.8) < 0.0001)
    let page = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:sp><p:spPr>
          <a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm>
          <a:solidFill><a:srgbClr val="204060"><a:alpha val="11000"/></a:srgbClr></a:solidFill>
        </p:spPr></p:sp></p:spTree></p:sld>
        """, ref theme)
    Swag.require(Utf8.contains(page.canvasHtml(960, 720), "background-color:rgba(32,64,96,0.1100);"))
    var images: Package.ImageCatalog
    let shadedText = expect Pptx.SlideText.parse("""<p:sp><p:txBody><a:p><a:r><a:rPr><a:solidFill><a:schemeClr val="accent1"><a:shade val="50000"/></a:schemeClr></a:solidFill></a:rPr><a:t>Shade</a:t></a:r></a:p></p:txBody></p:sp>""", ref images, ref theme, 960)
    Swag.require(Utf8.contains(shadedText.html, "color:#385D8A;"))
}

// DrawingML bullet glyphs remain visible in both the slide text and its reading projection.
#test
{
    var theme  = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let bullet = expect Pptx.SlideText.parse("""<p:sp><p:txBody><a:p><a:pPr><a:buChar char="•"/></a:pPr><a:r><a:t>First point</a:t></a:r></a:p></p:txBody></p:sp>""", ref images, ref theme, 960)
    Swag.require(Utf8.contains(bullet.html, "• First point"))
    Swag.require(Utf8.startsWith(bullet.plainText, "• First point"))
}

// Automatic Arabic numbering preserves starts, sequence continuation, and common suffix styles.
#test
{
    var theme    = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let numbered = expect Pptx.SlideText.parse("""
        <p:sp><p:txBody>
          <a:p><a:pPr><a:buAutoNum type="arabicPeriod" startAt="3"/></a:pPr><a:r><a:t>First</a:t></a:r></a:p>
          <a:p><a:pPr><a:buAutoNum type="arabicPeriod"/></a:pPr><a:r><a:t>Second</a:t></a:r></a:p>
          <a:p><a:pPr><a:buAutoNum type="arabicParen"/></a:pPr><a:r><a:t>Third</a:t></a:r></a:p>
          <a:p><a:pPr><a:buAutoNum type="arabicParen" startAt="5"/></a:pPr><a:r><a:t>Fourth</a:t></a:r></a:p>
        </p:txBody></p:sp>
        """, ref images, ref theme, 960)
    Swag.require(not numbered.requiresSimplified)
    Swag.require(Utf8.startsWith(numbered.plainText, "3. First\n4. Second\n(1) Third\n(5) Fourth"))
    Swag.require(Utf8.contains(numbered.html, "3. First") and Utf8.contains(numbered.html, "4. Second"))

    let unsupported = expect Pptx.SlideText.parse("""<p:sp><p:txBody><a:p><a:pPr><a:buAutoNum type="romanUcPeriod"/></a:pPr><a:r><a:t>Item</a:t></a:r></a:p></p:txBody></p:sp>""", ref images, ref theme, 960)
    Swag.require(unsupported.requiresSimplified and Utf8.contains(unsupported.plainText, "• Item"))
}

// Basic ellipses retain their authored position and use the bounded rounded canvas treatment.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    let page  = expect Pptx.SlidePage.parse("""<p:sld><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/></a:xfrm><a:prstGeom prst="ellipse"/><a:solidFill><a:srgbClr val="204060"/></a:solidFill></p:spPr></p:sp></p:spTree></p:cSld></p:sld>""", ref theme)
    Swag.require(not page.simplified and page.shapes.count == 1)
    Swag.require(page.shapes[0].positioned and page.shapes[0].ellipse)
    Swag.require(Utf8.contains(page.canvasHtml(960, 720), "border-radius:"))
}

// Vertical reflections of triangular markers reach the painted polygon.
#test
{
    let theme  = Pptx.SlideTheme.defaults()
    let page   = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:sp><p:spPr>
          <a:xfrm flipV="1"><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm>
          <a:prstGeom prst="triangle"/><a:solidFill><a:srgbClr val="003300"/></a:solidFill>
        </p:spPr></p:sp></p:spTree></p:sld>
        """, ref theme)
    let canvas = page.canvasHtml(960, 720)
    Swag.require(Utf8.contains(canvas, "clip-path:polygon(50% 0,100% 100%,0 100%);"))
    Swag.require(Utf8.contains(canvas, "transform:scaleY(-1)"))
}

// Unsupported slide structures retain their reading text and are explicitly marked simplified.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/pictures.pptx"))
    Swag.require(deck.slides[0].simplified)
    var theme = Pptx.SlideTheme.defaults()
    let page  = expect Pptx.SlidePage.parse("<p:sld><p:spTree><p:grpSp><p:graphicFrame/></p:grpSp></p:spTree></p:sld>", ref theme)
    Swag.require(page.simplified)
}

// Cached bar-chart values render in the slide canvas and remain available to text readers.
#test
{
    let presentation = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/chart.pptx"))
    let page         = ref presentation.slides[0]
    Swag.require(page.shapes.count == 2, Format.toString("shape count %", page.shapes.count))
    Swag.require(page.shapes[1].positioned, "chart bounds missing")
    Swag.require(not page.shapes[1].unsupported, "chart marked unsupported")
    Swag.require(not page.simplified)
    Swag.require(page.title == "Regional sales")
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "Units sold"))
    Swag.require(Utf8.contains(reading, "Revenue"))
    Swag.require(Utf8.contains(reading, "North") and Utf8.contains(reading, "42"))
    Swag.require(Utf8.contains(reading, "West") and Utf8.contains(reading, "27"))
    let canvas = page.canvasHtml(presentation.width, presentation.height)
    Swag.require(Utf8.contains(canvas, "data:image/png;base64,"))
}

// A chart that mixes supported bars with an unsupported family marks its slide simplified.
#test
{
    let presentation = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/combo-chart.pptx"))
    Swag.require(presentation.slides[0].simplified)
}

// Secondary values use their own scale while both groups keep the same category slots.
#test
{
    let path         = scopeTestFixturePath("pptx/chart-secondary-axis.pptx")
    let presentation = expect Pptx.Presentation.load(path)
    let page         = ref presentation.slides[0]
    Swag.require(not page.simplified and page.usesFittedCanvas())
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "East: 4100") and Utf8.contains(reading, "East: 0.85"))

    let archive = expect Archive.Zip.load(path)
    let parts   = Package.PartReader{path, ref archive, "Invalid fixture", "Fixture too large"}
    let source  = expect parts.text("ppt/charts/chart1.xml")
    let theme   = Pptx.SlideTheme.defaults()
    let chart   = expect Pptx.SlideChart.parse(source, "rId1", ref theme)
    Swag.require(chart.supported and chart.model.hasSecondaryLine())
    Swag.require(chart.model.primaryAxisId == 10 and chart.model.secondaryAxisId == 20)
    var canvas = Pptx.ChartCanvas.create(1088, 576, 1280)
    Pptx.ChartPlot.paint(ref canvas, ref chart.model, ref theme)
    Swag.require(Utf8.contains(canvas.labels, ">4,000</div>") and Utf8.contains(canvas.labels, ">20%</div>"))
    Swag.require(Utf8.contains(canvas.labels, ">80%</div>"))

    let expected    = [0.25_f64, 0.42, 0.65, 0.85]
    var scan        = Package.Scanner.create(canvas.marks)
    var token:       Package.Token
    var plotTop     = 0.0_f64
    var plotHeight  = 0.0_f64
    var inClip      = false
    var inMarks     = false
    var markerCount = 0_u64
    var firstMarker: Math.Vector2
    var lastMarker:  Math.Vector2
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("clipPath")
        {
            inClip = true
        }
        else if inClip and token.kind == .Start and token.isElement("rect")
        {
            plotTop    = expect StrConv.toF64(unwrap token.attribute("y"))
            plotHeight = expect StrConv.toF64(unwrap token.attribute("height"))
        }
        else if token.kind == .End and token.isElement("clipPath")
        {
            inClip = false
        }
        else if token.kind == .Start and token.isElement("g")
        {
            inMarks = token.attribute("clip-path") == "url(#plot)"
        }
        else if inMarks and token.kind == .Start and token.isElement("circle")
        {
            Swag.require(plotHeight > 0 and markerCount < expected.count)
            let y        = expect StrConv.toF64(unwrap token.attribute("cy"))
            let fraction = (0.8 - expected[markerCount]) / 0.6
            Swag.require(Math.abs(y - (plotTop + fraction * plotHeight)) < 0.03)

            let x = expect StrConv.toF64(unwrap token.attribute("cx"))
            lastMarker = {cast(f32, x), cast(f32, y)}
            if not markerCount
            {
                firstMarker = lastMarker
            }

            markerCount += 1
        }
    }

    Swag.require(markerCount == expected.count)
    let bytes     = expect Base64.decode(expect canvas.bitmap(), 2 * 1024 * 1024)
    let image     = expect ImageCodecs.pngDecoder().decode(bytes.toSlice())
    let lineColor = Color.fromArgb(0xFFD86915)
    Swag.require(image.pixelColor(cast(s32, firstMarker.x * 1.5), cast(s32, firstMarker.y * 1.5)) == lineColor)
    Swag.require(image.pixelColor(cast(s32, lastMarker.x * 1.5), cast(s32, lastMarker.y * 1.5)) != lineColor)
}

// Cached vertical columns keep their categories and values in the bounded chart canvas.
#test
{
    let presentation = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/column-chart.pptx"))
    let page         = ref presentation.slides[0]
    let html         = page.canvasHtml(presentation.width, presentation.height)
    Swag.require(not page.simplified and page.title == "Regional sales")
    Swag.require(Utf8.contains(html, "data:image/png;base64,"))
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "North") and Utf8.contains(reading, "42"))
    Swag.require(Utf8.contains(reading, "West") and Utf8.contains(reading, "-50"))
}

// Static table graphic frames retain bounded rows, columns, and cell text.
#test
{
    let presentation = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/table.pptx"))
    let page         = ref presentation.slides[0]
    Swag.require(not page.simplified and page.shapes.count == 2)
    Swag.require(page.shapes[1].positioned and not page.shapes[1].unsupported)
    Swag.require(Utf8.contains(page.shapes[1].html, "<tr style=\"height:") and Utf8.contains(page.shapes[1].html, "<td"))
    Swag.require(Utf8.contains(page.shapes[1].plainText, "Quarter") and Utf8.contains(page.shapes[1].plainText, "142"))
    Swag.require(Utf8.contains(page.shapes[1].plainText, "Quarter\tPlan\tActual\nQ1\t120\t116"))
    Swag.require(Utf8.contains(page.shapes[1].plainText, "Outlook\t\tVerified"))
    Swag.require(Utf8.contains(page.shapes[1].plainText, "Annual total\tFirst half\tSecond half"))
    Swag.require(Utf8.contains(page.shapes[1].html, "colspan=\"2\""))
    Swag.require(Utf8.contains(page.shapes[1].html, "rowspan=\"2\""))
    Swag.require(Utf8.contains(page.shapes[1].html, "background-color:#DDEBF7"), "table header fill missing")
    let reading = page.readingHtml()
    Swag.require(Utf8.contains(reading, "Quarter") and Utf8.contains(reading, "Actual"))
    Swag.require(Utf8.contains(page.canvasHtml(presentation.width, presentation.height), "border-collapse:collapse"))
}

// Oversized table rows are rejected before they can grow the slide HTML without a bound.
#test
{
    var cells: String
    for 33
    {
        cells += "<a:tc/>"
    }

    let source = Format.toString("<p:sld><p:spTree><p:graphicFrame><p:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"100000\" cy=\"100000\"/></p:xfrm><a:graphic><a:graphicData><a:tbl><a:tr>%</a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame></p:spTree></p:sld>", cells)
    var theme  = Pptx.SlideTheme.defaults()
    var error: Swag.Error
    discard catch Pptx.SlidePage.parse(source, ref theme) into error
    Swag.require(error.value() is Errors.OverflowError)
}

// Horizontal DrawingML merges render as true spanning HTML cells.
#test
{
    let source = """<p:sld><p:spTree><p:graphicFrame><p:xfrm><a:off x="0" y="0"/><a:ext cx="100000" cy="100000"/></p:xfrm><a:graphic><a:graphicData><a:tbl><a:tblGrid><a:gridCol w="50000"/><a:gridCol w="50000"/></a:tblGrid><a:tr><a:tc><a:tcPr><a:gridSpan val="2"/></a:tcPr><a:txBody><a:p><a:r><a:t>Wide cell</a:t></a:r></a:p></a:txBody></a:tc></a:tr><a:tr><a:tc/><a:tc/></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame></p:spTree></p:sld>"""
    var theme  = Pptx.SlideTheme.defaults()
    let page   = expect Pptx.SlidePage.parse(source, ref theme)
    Swag.require(not page.simplified and page.shapes.count == 1)
    Swag.require(Utf8.contains(page.shapes[0].plainText, "Wide cell"))
    Swag.require(Utf8.contains(page.shapes[0].html, "colspan=\"2\""))
}

// Orphaned vertical merge markers preserve cell text and identify the slide as simplified.
#test
{
    let source = """<p:sld><p:spTree><p:graphicFrame><p:xfrm><a:off x="0" y="0"/><a:ext cx="100000" cy="100000"/></p:xfrm><a:graphic><a:graphicData><a:tbl><a:tr><a:tc><a:txBody><a:p><a:r><a:t>First</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc></a:tr><a:tr><a:tc><a:txBody><a:p><a:r><a:t>Keep text</a:t></a:r></a:p></a:txBody><a:tcPr><a:vMerge val="1"/></a:tcPr></a:tc></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame></p:spTree></p:sld>"""
    var theme  = Pptx.SlideTheme.defaults()
    let page   = expect Pptx.SlidePage.parse(source, ref theme)
    Swag.require(page.simplified and page.shapes.count == 1)
    Swag.require(Utf8.contains(page.shapes[0].plainText, "Keep text"))
    Swag.require(Utf8.contains(page.shapes[0].html, "Keep text"))
}

// Unsupported layout decorations preserve the fitted positions of the slide's own content.
#test
{
    const Positioned = """<p:sld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/></a:xfrm></p:spPr><p:txBody><a:p><a:r><a:t>Positioned heading</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:sld>"""
    const Flowing    = """<p:sld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Readable heading</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:sld>"""
    const Relations  = """<Relationships><Relationship Id="layout" Target="layout.xml" Type="urn:test/slideLayout"/></Relationships>"""
    const Layout     = """<p:sldLayout><p:spTree><p:sp><p:spPr><a:xfrm><a:off x="95250" y="95250"/><a:ext cx="190500" cy="95250"/></a:xfrm><a:custGeom/></p:spPr></p:sp></p:spTree></p:sldLayout>"""
    let names = ["ppt/positioned.xml", "ppt/flowing.xml", "ppt/_rels/positioned.xml.rels", "ppt/_rels/flowing.xml.rels", "ppt/layout.xml"]
    let parts = [Positioned, Flowing, Relations, Relations, Layout]
    var entries: Array!{ZipFixtureEntry}
    for source, index in parts
    {
        var entry: ZipFixtureEntry
        entry.name = names[index]
        entry.plain.add(source)
        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-pptx-layout-art-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let zip    = expect Archive.Zip.load(path)
    let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
    let fitted = expect Pptx.SlidePage.load(ref reader, names[0], 960)
    Swag.require(fitted.simplified and fitted.usesFittedCanvas())
    let html = fitted.canvasHtml(960, 540)
    Swag.require(Utf8.contains(html, "position:absolute") and Utf8.contains(html, "Positioned heading"))
    Swag.require(fitted.shapes.count == 2 and not fitted.shapes[0].positioned)

    let flow = expect Pptx.SlidePage.load(ref reader, names[1], 960)
    Swag.require(flow.simplified and not flow.usesFittedCanvas())
    Swag.require(Utf8.contains(flow.canvasHtml(960, 540), "Readable heading"))
}

// XML parts are bounded trees; unclosed tags, multiple roots, entities and excess depth fail.
#test
{
    var deep: String
    for 129
    {
        deep += "<a>"
    }

    for source in ["<a>", "<a></b>", "<a/><b/>", "<!DOCTYPE a [<!ENTITY x SYSTEM 'file:///tmp/x'>]><a/>", deep.toString()]
    {
        var entry: ZipFixtureEntry
        entry.name = "part.xml"
        entry.plain.add(source)
        entry.packed = entry.plain
        let path = tempFilePath("scope-pptx-xml-", ".zip")
        defer discard catch File.delete(path)
        var entries = [entry]
        discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
        let zip    = expect Archive.Zip.load(path)
        let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
        var error: Swag.Error
        discard catch reader.text("part.xml") into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}

// UTF-8 BOMs are accepted, while external relationships never become package destinations.
#test
{
    var entries: [2] ZipFixtureEntry
    entries[0].name = "ppt/slide.xml"
    entries[0].plain.add([0xEF_u8, 0xBB, 0xBF])
    entries[0].plain.add("<p:sld/>")
    entries[0].packed = entries[0].plain
    entries[1].name   = "ppt/_rels/slide.xml.rels"
    entries[1].plain.add("""<Relationships><Relationship Id="layout" Target="layouts/one.xml" Type="urn:test/slideLayout"/><Relationship Id="remote" Target="https://example.org/theme.xml" Type="urn:test/theme" TargetMode="External"/></Relationships>""")
    entries[1].packed = entries[1].plain
    let path = tempFilePath("scope-pptx-parts-", ".zip")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries[0 until entries.count]).toSlice())
    let zip    = expect Archive.Zip.load(path)
    let reader = Package.PartReader{path, ref zip, "Invalid XML", "XML too large"}
    Swag.require((expect reader.text("ppt/slide.xml")) == "<p:sld/>")
    let relations = expect reader.relationships("ppt/slide.xml")
    Swag.require(relations.count == 1 and relations[0].path == "ppt/layouts/one.xml")
    Swag.require(Package.relationshipPath(relations.toSlice(), "/theme").isEmpty())
}

// A picture records its crop, translucency, rotation, vector alternative and tiling from the blip fill.
#test
{
    var theme   = Pptx.SlideTheme.defaults()
    let picture = expect Pptx.SlideShape.parse("""<p:pic><p:blipFill><a:blip r:embed="rId2" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><a:alphaModFix amt="40000"/><a:extLst><a:ext uri="{96DAC541-7B7A-43D3-8B79-37D633B846F1}"><asvg:svgBlip r:embed="rId3" xmlns:asvg="http://schemas.microsoft.com/office/drawing/2016/SVG/main"/></a:ext></a:extLst></a:blip><a:srcRect l="-10000" t="20000" r="5000"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm rot="1800000"><a:off x="0" y="0"/><a:ext cx="1905000" cy="952500"/></a:xfrm></p:spPr></p:pic>""", ref theme)
    Swag.require(picture.blipId == "rId2" and picture.svgId == "rId3")
    Swag.require(Math.abs(picture.blipAlpha - 0.4) < 0.001)
    Swag.require(Math.abs(picture.blipCrop.x + 0.1) < 0.001 and
                 Math.abs(picture.blipCrop.y - 0.2) < 0.001 and
                 Math.abs(picture.blipCrop.z - 0.05) < 0.001)
    Swag.require(not picture.blipTile)

    let tiled = expect Pptx.SlideShape.parse("""<p:sp><p:spPr><a:blipFill xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><a:blip r:embed="rId4"/><a:tile tx="190500" ty="95250" sx="50000" sy="150000" flip="xy" algn="ctr"/></a:blipFill></p:spPr></p:sp>""", ref theme)
    Swag.require(tiled.blipId == "rId4" and tiled.blipTile)
    Swag.require(Math.abs(tiled.tileScale.x - 0.5) < 0.001 and Math.abs(tiled.tileScale.y - 1.5) < 0.001)
    Swag.require(tiled.tileFlip == "xy" and tiled.tileAlign == "ctr")
}

// A rectangular callout bakes its body and pointer into one bitmap that reaches past the box, and a sized text run
// sets the size its lines are measured by.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:sp><p:nvSpPr><p:cNvPr id="2" name="Callout"/></p:nvSpPr><p:spPr>
          <a:xfrm><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/></a:xfrm>
          <a:prstGeom prst="wedgeRectCallout"><a:avLst><a:gd name="adj1" fmla="val 56250"/><a:gd name="adj2" fmla="val 92856"/></a:avLst></a:prstGeom>
          <a:solidFill><a:srgbClr val="196B24"/></a:solidFill>
        </p:spPr><p:txBody><a:bodyPr/><a:lstStyle><a:lvl1pPr><a:defRPr sz="2400"/></a:lvl1pPr></a:lstStyle><a:p><a:r><a:rPr sz="2000"/><a:t>Pointer</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:sld>
        """, ref theme, ref images)
    Swag.require(page.shapes.count == 1)
    let callout = ref page.shapes[0]
    Swag.require(callout.wedgeRectCallout and not callout.calloutImage.isEmpty())
    Swag.require(callout.calloutBounds.x < 0.5 and callout.calloutBounds.y < 0.5)
    Swag.require(callout.calloutBounds.x + callout.calloutBounds.width > callout.bounds.width * 1.05)
    Swag.require(callout.calloutBounds.y + callout.calloutBounds.height > callout.bounds.height * 1.4)
    Swag.require(callout.fontSize == 2000)
}
