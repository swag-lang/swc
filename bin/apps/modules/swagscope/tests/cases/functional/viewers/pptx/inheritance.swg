#global private

using Core, Viewers

func near(value, expected: f32, tolerance: f32 = 0.05)->bool => Math.abs(value - expected) <= tolerance

// Title and body text take their color, weight and bullet color from the master's text styles,
// then from the layout's list style, as Impress resolves them.
#test
{
    let deck     = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let titleCut = ref deck.slides[0].shapes[1]
    Swag.require(deck.slides.count == 5 and not deck.slides[0].simplified and not deck.slides[1].simplified)
    Swag.require(titleCut.isTitle() and titleCut.textBold and titleCut.textColor == "923F22")
    Swag.require(deck.slides[0].shapes[2].textColor == "2F6FB0" and not deck.slides[0].shapes[2].textBold)
    let master = ref deck.slides[1].shapes[1]
    Swag.require(master.textBold and master.textColor == "1F3A5F")

    // The master dims body text with `lumMod` and `lumOff`; Impress 24.2 draws it as 545454.
    Swag.require(deck.slides[1].shapes[2].textColor == "535353")
    let canvas = deck.slides[1].canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "font-weight:700;"))
    Swag.require(Utf8.contains(canvas, "color:#1F3A5F;"))
}

// Theme fills with luminance, tint and shade transforms stay within rounding of Impress 24.2.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let page = ref deck.slides[2]
    Swag.require(not page.simplified and page.usesFittedCanvas())

    // Reference pixels from a LibreOffice 24.2 PDF export of the same slide.
    let expected = ["A4C5E7", "612A16", "CEDAD1", "2D6942"]
    for index in 4
    {
        let actual = catch StrConv.toU32(Format.toString("0x%", page.shapes[index + 1].fill)) orelse 0
        let wanted = catch StrConv.toU32(Format.toString("0x%", expected[index])) orelse 0
        for shift in [0_u32, 8, 16]
        {
            let delta = cast(s32, (actual >> shift) & 255) - cast(s32, (wanted >> shift) & 255)
            Swag.require(delta >= -3 and delta <= 3)
        }
    }
}

// Gradient fills, dashed outlines and horizontal flips draw instead of simplifying the slide.
#test
{
    let deck   = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let page   = ref deck.slides[2]
    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(page.shapes[5].fillGradient == "linear-gradient(180.00deg,#2F6FB0 0.00%,#D8A21F 100.00%)")
    Swag.require(Utf8.contains(canvas, "background:linear-gradient(180.00deg,#2F6FB0 0.00%,#D8A21F 100.00%);"))
    Swag.require(page.shapes[8].lineStyle == "dashed" and Utf8.contains(canvas, "vw dashed #1F3A5F;"))
    Swag.require(near(page.shapes[6].rotation, 30))
    Swag.require(Utf8.contains(canvas, "<div style=\"transform:scaleX(-1)\"><p"))
}

// Groups scale each axis independently and rotate their children about the group's center.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let page = ref deck.slides[3]
    Swag.require(not page.simplified and page.usesFittedCanvas())
    let first = page.shapes[1].bounds
    Swag.require(near(first.x, 64, 0.1) and
                 near(first.y, 64, 0.1) and
                 near(first.width, 209.97, 0.1) and
                 near(first.height, 52.49, 0.1))
    let second = page.shapes[2].bounds
    Swag.require(near(second.x, 273.97, 0.1) and near(second.y, 116.49, 0.1))
    Swag.require(near(page.shapes[5].rotation, 45) and near(page.shapes[6].rotation, 45))
    Swag.require(near(page.shapes[5].bounds.x, 146.45, 0.1) and near(page.shapes[5].bounds.y, 291.46, 0.1))
    Swag.require(near(page.shapes[6].bounds.x, 235.53, 0.1) and near(page.shapes[6].bounds.y, 380.54, 0.1))
}

// Straight and elbow connectors with flips and arrowheads draw instead of simplifying the slide.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let page = ref deck.slides[4]
    Swag.require(not page.simplified)
    Swag.require(page.shapes[1].connector and
                 page.shapes[1].positioned and
                 not page.shapes[1].unsupported and
                 page.shapes[1].lineTail)
    Swag.require(page.shapes[2].connector and page.shapes[2].connectorReverse and not page.shapes[2].unsupported)
    Swag.require(page.shapes[3].bentConnector == 3 and
                 page.shapes[3].positioned and
                 not page.shapes[3].unsupported)
    Swag.require(page.shapes[4].connector and not page.shapes[4].unsupported)
}

// A non-uniform group scale would skew a rotated child, so that group stays simplified.
#test
{
    var theme   = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let upright = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:grpSp><p:grpSpPr>
          <a:xfrm><a:off x="0" y="0"/><a:ext cx="1905000" cy="952500"/><a:chOff x="0" y="0"/><a:chExt cx="952500" cy="952500"/></a:xfrm>
        </p:grpSpPr><p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="476250" cy="476250"/></a:xfrm><a:prstGeom prst="rect"/></p:spPr><p:txBody><a:p><a:r><a:t>Stretched</a:t></a:r></a:p></p:txBody></p:sp></p:grpSp></p:spTree></p:sld>
        """, ref theme, ref images)
    let skewed  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:grpSp><p:grpSpPr>
          <a:xfrm><a:off x="0" y="0"/><a:ext cx="1905000" cy="952500"/><a:chOff x="0" y="0"/><a:chExt cx="952500" cy="952500"/></a:xfrm>
        </p:grpSpPr><p:sp><p:spPr><a:xfrm rot="2700000"><a:off x="0" y="0"/><a:ext cx="476250" cy="476250"/></a:xfrm><a:prstGeom prst="rect"/></p:spPr><p:txBody><a:p><a:r><a:t>Skewed</a:t></a:r></a:p></p:txBody></p:sp></p:grpSp></p:spTree></p:sld>
        """, ref theme, ref images)
    Swag.require(not upright.simplified and upright.shapes[0].bounds == Math.Rectangle{0, 0, 100, 50})
    Swag.require(skewed.simplified and Utf8.contains(skewed.readingHtml(), "Skewed"))
}

// Unsupported artwork inside a group does not suppress the geometry of its other members.
#test
{
    let theme = Pptx.SlideTheme.defaults()
    var images: Package.ImageCatalog
    let page  = expect Pptx.SlidePage.parse("""
        <p:sld><p:spTree><p:grpSp><p:grpSpPr>
          <a:xfrm flipH="1"><a:off x="952500" y="952500"/><a:ext cx="1905000" cy="952500"/>
           <a:chOff x="0" y="0"/><a:chExt cx="1905000" cy="952500"/></a:xfrm>
        </p:grpSpPr>
        <p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm>
          <a:prstGeom prst="unknownFuturePreset"/>
        </p:spPr></p:sp>
        <p:sp><p:spPr><a:xfrm><a:off x="1428750" y="0"/><a:ext cx="476250" cy="952500"/></a:xfrm>
          <a:prstGeom prst="rect"/>
        </p:spPr><p:txBody><a:p><a:r><a:t>Placed label</a:t></a:r></a:p></p:txBody></p:sp>
        </p:grpSp></p:spTree></p:sld>
        """, ref theme, ref images)
    Swag.require(page.simplified and page.usesFittedCanvas() and page.shapes[0].unsupported)
    Swag.require(page.shapes[1].bounds == Math.Rectangle{100, 100, 50, 100})
    let canvas = page.canvasHtml(960, 720)
    Swag.require(Utf8.contains(canvas, "position:absolute") and Utf8.contains(canvas, "Placed label"))
}

// The title layout's italic list style reaches the subtitle placeholder.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let page = ref deck.slides[0]
    Swag.require(page.shapes[2].textItalic and not page.shapes[1].textItalic)
    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "font-style:italic;"))
}

// A table naming the built-in Medium Style 2 Accent 1 without defining it takes the accent header,
// the 40% and 20% bands and the white edges that Impress 24.2 draws.
#test
{
    let deck   = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/master-inheritance.pptx"))
    let canvas = deck.slides[4].canvasHtml(deck.width, deck.height)
    Swag.require(Utf8.contains(canvas, "solid #FFFFFF;"))
    Swag.require(Utf8.contains(canvas, "background-color:#2F6FB0;color:#FFFFFF;font-weight:bold;"))
    Swag.require(Utf8.contains(canvas, "background-color:#CDD5E4;color:#1B1B1B;"))
    Swag.require(Utf8.contains(canvas, "background-color:#E8EBF2;color:#1B1B1B;"))
}
