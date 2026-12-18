#global private

using Core, Gui, Pixel, Viewers

func near(value, expected: f32, tolerance: f32 = 0.05)->bool => Math.abs(value - expected) <= tolerance

func countOf(text, needle: string)->u32
{
    var result = 0_u32
    var at     = 0_u64
    while at < text.count
    {
        let found = Utf8.indexOf(text[at to], needle)
        if found == Swag.U64.Max
        {
            break
        }

        result += 1
        at     += found + needle.count
    }

    return result
}

// Elbow connectors follow their preset polyline, mirrored by the flips and turned about the center.
// Impress 24.2 routes `bentConnector3` the same way; it reroutes the other presets itself.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/slide-transforms.pptx"))
    let page = ref deck.slides[0]
    Swag.require(deck.slides.count == 3 and not page.simplified and page.usesFittedCanvas())
    for shape in page.shapes
    {
        Swag.require(shape.connector and shape.positioned and not shape.unsupported)
    }

    // bentConnector3 with adj1 = 25000 on (60, 220, 200, 100).
    var path = page.shapes[3].connectorPath()
    Swag.require(path.count == 4)
    Swag.require(near(path[0].x, 60) and near(path[0].y, 220) and near(path[1].x, 110) and near(path[1].y, 220))
    Swag.require(near(path[2].x, 110) and near(path[2].y, 320) and near(path[3].x, 260) and near(path[3].y, 320))

    // flipV starts at the bottom left; flipH and flipV together start at the top right and end at the bottom left.
    path = page.shapes[4].connectorPath()
    Swag.require(near(path[0].x, 300) and near(path[0].y, 320) and near(path[3].x, 500) and near(path[3].y, 220))
    path = page.shapes[5].connectorPath()
    Swag.require(near(path[0].x, 740) and near(path[0].y, 320) and near(path[3].x, 540) and near(path[3].y, 220))

    // A quarter turn about the center (150, 590) takes the corner (100, 540) to (200, 540).
    path = page.shapes[11].connectorPath()
    Swag.require(near(path[0].x, 200) and near(path[0].y, 540) and near(path[3].x, 100) and near(path[3].y, 640))

    // Three quarters with a horizontal flip start at the top left and end at the bottom right.
    path = page.shapes[12].connectorPath()
    Swag.require(near(path[0].x, 300) and near(path[0].y, 540) and near(path[3].x, 400) and near(path[3].y, 640))

    // The four-segment preset places its second bend by adj2.
    path = page.shapes[8].connectorPath()
    Swag.require(path.count == 5 and near(path[2].y, 460) and near(path[1].x, 460))

    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(countOf(canvas, "background-color:#C2542D;clip-path:polygon(") == 29)     // Fourteen strokes and fifteen arrowheads.
}

// Impress keeps text unmirrored after a horizontal flip and turns it upside down after a vertical one.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/slide-transforms.pptx"))
    let page = ref deck.slides[1]
    Swag.require(not page.simplified and page.shapes.count == 7)
    Swag.require(page.shapes[2].flipVertical and page.shapes[3].flipHorizontal and page.shapes[3].flipVertical)
    let canvas = page.canvasHtml(deck.width, deck.height)

    // Flip H, Flip V, and the two rotated shapes mirror their text back; the half turn needs no correction.
    Swag.require(countOf(canvas, "<div style=\"transform:scaleX(-1)\"><p") == 4)
    Swag.require(Utf8.contains(canvas, "<i>Italic run</i>") or Utf8.contains(canvas, "font-style:italic"))
}

// A group draws its children at their authored text and stroke size, as Impress 24.2 does.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/slide-transforms.pptx"))
    let page = ref deck.slides[2]
    Swag.require(not page.simplified and page.usesFittedCanvas() and page.shapes.count == 12)

    // The first group doubles its geometry and the second halves it, yet both keep 14 pt text and 3 px strokes.
    Swag.require(page.shapes[0].bounds == Math.Rectangle{60, 60, 200, 100} and page.shapes[2].bounds == Math.Rectangle{560, 60, 100, 50})
    for index in 4
    {
        Swag.require(near(page.shapes[index].lineWidth, 3, 0.01))
    }

    Swag.require(Utf8.contains(page.shapes[0].html, "font-size:1.4583vw") and Utf8.contains(page.shapes[2].html, "font-size:1.4583vw"))
}

// A mirrored group reflects the center and orientation of each child.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/slide-transforms.pptx"))
    let page = ref deck.slides[2]

    // Flip H: the first child moves to the right half of the group, the second to the left.
    Swag.require(near(page.shapes[4].bounds.x, 210) and near(page.shapes[5].bounds.x, 60))
    Swag.require(page.shapes[4].flipHorizontal and not page.shapes[4].flipVertical)

    // Flip V: the first child moves to the lower half and is flipped.
    Swag.require(near(page.shapes[6].bounds.y, 390) and near(page.shapes[7].bounds.y, 340))
    Swag.require(page.shapes[6].flipVertical and not page.shapes[6].flipHorizontal)
    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(countOf(canvas, "<div style=\"transform:scaleX(-1)\"><p") == 4)

    // The elbow and the straight connector inside a doubled group are drawn at their scaled geometry.
    Swag.require(page.shapes[10].pathStroke and
                 near(page.shapes[10].bounds.width, 200) and
                 near(page.shapes[10].bounds.height, 120))
    Swag.require(page.shapes[11].connector and
                 near(page.shapes[11].bounds.x, 600) and
                 near(page.shapes[11].bounds.width, 240))
}

// A straight connector turned by its group is drawn from its polyline instead of simplifying the slide.
#test
{
    var theme = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:grpSp><p:grpSpPr>
          <a:xfrm rot="5400000" flipV="1"><a:off x="0" y="0"/><a:ext cx="1905000" cy="952500"/><a:chOff x="0" y="0"/><a:chExt cx="1905000" cy="952500"/></a:xfrm>
        </p:grpSpPr><p:cxnSp><p:nvCxnSpPr><p:cNvPr id="1" name="Line"/></p:nvCxnSpPr><p:spPr>
          <a:xfrm><a:off x="0" y="0"/><a:ext cx="1905000" cy="0"/></a:xfrm>
          <a:prstGeom prst="straightConnector1"><a:avLst/></a:prstGeom>
          <a:ln w="19050"><a:solidFill><a:srgbClr val="336699"/></a:solidFill></a:ln>
        </p:spPr></p:cxnSp></p:grpSp></p:spTree></p:sld>
        """, ref theme, ref images)
    Swag.require(not page.simplified and page.shapes.count == 1 and page.shapes[0].pathStroke)
    let path = page.shapes[0].connectorPath()
    Swag.require(path.count == 2)

    // The group's center is (100, 50); the child's mirrored center (100, 100) turns a quarter to (50, 50).
    let canvas = page.canvasHtml(960, 720)
    Swag.require(Utf8.contains(canvas, "clip-path:polygon(") and Utf8.contains(canvas, "#336699"))
}

// The fitted renderer paints rotated fills outside their untransformed rectangles.
#test
{
    let deck  = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/slide-transforms.pptx"))
    let page  = ref deck.slides[1]
    let html  = page.canvasHtml(deck.width, deck.height)
    let view  = Math.Point{deck.width, deck.height}
    let image = expect HtmlView.renderFixedImage(html, view, {0, 0, view.x, view.y}, 1)
    Swag.require(image.pixelColor(400, 185) == Color.fromRgb(42, 157, 163))
    Swag.require(image.pixelColor(700, 185) == Color.fromRgb(216, 162, 31))
    Swag.require(image.pixelColor(365, 308) == Color.fromRgb(255, 255, 255))
    Swag.require(image.pixelColor(78, 80) == Color.fromRgb(47, 111, 176))
    Swag.require(Utf8.contains(page.readingHtml(), "Rot 30 flip V"))

    var source  = Pptx.PrintPages.capture(ref deck)
    let pages: Gui.Print.IPageSource = ref source
    let printed = expect pages.renderPage(1, 4.0 / 3, {300, 138.75, 9, 9})
    Swag.require(printed.pixelColor(4, 4) == image.pixelColor(404, 189))
}

// Unequal group scales act on the right axes of a quarter-turned child before the outer turn.
#test
{
    let theme = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:grpSp><p:grpSpPr>
          <a:xfrm rot="5400000"><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/>
          <a:chOff x="0" y="0"/><a:chExt cx="952500" cy="952500"/></a:xfrm>
        </p:grpSpPr><p:sp><p:spPr>
          <a:xfrm rot="5400000"><a:off x="0" y="0"/><a:ext cx="381000" cy="190500"/></a:xfrm>
          <a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="336699"/></a:solidFill>
        </p:spPr><p:txBody><a:p><a:r><a:t>Group label</a:t></a:r></a:p></p:txBody></p:sp>
        </p:grpSp></p:spTree></p:sld>
        """, ref theme, ref images)
    Swag.require(not page.simplified and page.shapes.count == 1)
    let shape = ref page.shapes[0]
    Swag.require(near(shape.rotation, 180) and near(shape.bounds.x, 220) and near(shape.bounds.y, 70))
    Swag.require(near(shape.bounds.width, 40) and near(shape.bounds.height, 40))
    Swag.require(Utf8.contains(page.readingHtml(), "Group label"))
}
